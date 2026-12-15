import Foundation
import Combine

private typealias Flag = CLIContract.Flag

/// A tweak a Download put in the tweaks folder: the facts Canister and Repos
/// keep. `DownloadedTweakLine` words them, the same in both panes.
struct DownloadedTweak: Equatable {
    /// The package's name as the result listed it; nil or empty when it
    /// listed none.
    let name: String?
    /// The file Graft saved it as, from `canister-fetch-end`.
    let filename: String
    let sizeBytes: Int

    /// The tweak as Graft names it elsewhere (`TweakRecord.displayName`): the
    /// package's name, and the file's only when the package has none.
    var displayName: String {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return filename
        }
        return name
    }
}

/// What Canister and Repos say about the last Download: one under way (or,
/// in Repos, a repo just added), in the store's own words, which the
/// toolbar shows in place of its count; or one that landed, as facts the
/// pane words under its toolbar.
enum FetchNote: Equatable {
    case status(String)
    case downloaded(DownloadedTweak)
}

@MainActor
final class CanisterStore: ObservableObject {
    @Published private(set) var results: [CanisterPackage] = []
    @Published private(set) var hasSearched: Bool = false
    @Published private(set) var isSearching: Bool = false
    @Published private(set) var isFetching: Bool = false
    /// The next Download or search clears a landed one.
    @Published private(set) var fetchResult: FetchNote?
    @Published var lastError: String?

    let runner: CLIRunner

    init(runner: CLIRunner) {
        self.runner = runner
    }

    func search(query: String, argsOverride: [String]? = nil) async throws -> [CanisterPackage] {
        if case .downloaded = fetchResult { fetchResult = nil }
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            results = []
            hasSearched = false
            return []
        }
        isSearching = true
        defer { isSearching = false }
        let args = argsOverride ?? [Flag.json, Flag.search, trimmed]
        let collected = try await runner.runCollecting(args, failing: "Search") { event in
            if case let .canisterResult(pkg) = event { return pkg }
            return nil
        }
        self.results = collected
        self.hasSearched = true
        return collected
    }

    /// `--fetch`'s arguments: with `repository`, the search result's own
    /// Canister repository, the only one the fetch takes it from (2.3.1 A1).
    static func fetchArguments(_ target: String, repository: String?) -> [String] {
        [Flag.json, Flag.fetch, target]
            + (repository.map { $0.isEmpty ? [] : [Flag.fetchRepository, $0] } ?? [])
    }

    /// `name` is the package's name as the result listed it, for the line
    /// after the Download lands.
    func fetch(
        _ target: String, repository: String? = nil, name: String? = nil, argsOverride: [String]? = nil
    ) async throws {
        isFetching = true
        fetchResult = .status("Downloading \(target)…")
        let args = argsOverride ?? Self.fetchArguments(target, repository: repository)
        let events: [BuildEvent]
        do {
            events = try await runner.runEvents(args, failing: "Download")
        } catch {
            // Every failure path clears both flags: a launch that never
            // started and a non-zero exit leave the same "not fetching, no
            // result" state behind.
            isFetching = false
            fetchResult = nil
            throw error
        }
        isFetching = false
        for event in events {
            guard case let .canisterFetchEnd(outcome) = event else { continue }
            switch outcome {
            case .success(let filename, let sizeBytes, _):
                fetchResult = .downloaded(DownloadedTweak(name: name, filename: filename, sizeBytes: sizeBytes))
            case .failure(let error):
                fetchResult = nil
                throw CLIError.reported(error)
            }
        }
    }
}
