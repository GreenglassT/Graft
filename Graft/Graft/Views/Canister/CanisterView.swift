import AppKit
import CoreText
import SwiftUI

struct CanisterView: View {
    @ObservedObject var store: CanisterStore
    /// The filenames in the tweaks library, for the "Downloaded" mark.
    var downloadedFilenames: Set<String> = []
    @State private var query: String = ""
    @State private var selected: CanisterPackage.ID?
    @State private var searchTask: Task<Void, Never>?
    static let downloadLabel = "Download"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchBar
                .padding(.horizontal, Metrics.paneGutter).padding(.vertical, 10)
            Divider().background(Palette.line)
            if let message = store.lastError {
                ErrorBanner(
                    message: message,
                    title: "Couldn't finish that",
                    fit: .fullBleed(gutter: Metrics.paneGutter),
                    onDismiss: { store.lastError = nil }
                )
            }
            if case let .downloaded(tweak)? = store.fetchResult {
                DownloadedTweakLine(tweak: tweak)
            }
            content
        }
        .background(Palette.bg)
        .navigationTitle("Canister")
    }

    private var searchBar: some View {
        HStack {
            SearchField(placeholder: "Search canister.me", text: $query, onSubmit: triggerSearch)
            Button("Search", action: triggerSearch)
                .keyboardShortcut(.return, modifiers: [])
                .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || store.isSearching)
            if store.isSearching {
                ProgressView().controlSize(.small)
            }
            Spacer()
            statusText
        }
    }

    @ViewBuilder
    private var statusText: some View {
        if case let .status(status)? = store.fetchResult {
            Text(status).font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
        } else if !store.results.isEmpty {
            Text(pluralized(store.results.count, "result"))
                .font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.results.isEmpty {
            Text(emptyText)
                .font(AppFont.body)
                .foregroundStyle(Palette.textDim)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // Read for its width: Repo is as wide as its widest chip where
            // the pane has room (`repoWidth`).
            GeometryReader { pane in
                Table(store.results, selection: $selected) {
                    TableColumn("Package") { pkg in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pkg.name).font(AppFont.bodyMedium).foregroundStyle(Palette.text)
                            Text(pkg.packageId).font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                        }
                    }
                    TableColumn("Version") { pkg in
                        Text(pkg.version).font(AppFont.mono).foregroundStyle(Palette.textMuted)
                    }
                    .width(Self.versionWidth)
                    // Whole where Repo has room for it; cut at its end where
                    // it hasn't, and whole in its tooltip either way.
                    TableColumn("Repo") { pkg in
                        TagChip(label: pkg.repositoryId)
                            .lineLimit(1)
                            .help(pkg.repositoryId)
                    }
                    .width(Self.repoWidth(for: store.results.map(\.repositoryId), paneWidth: pane.size.width))
                    // Named, though the buttons below already say "Download": an
                    // empty header is a sort button with no name, and VoiceOver
                    // announces the column by it on every row.
                    TableColumn(Self.downloadLabel) { pkg in
                        if let file = DownloadedMark.filename(
                            packageId: pkg.packageId, version: pkg.version, in: downloadedFilenames
                        ) {
                            DownloadedMark(filename: file)
                        } else {
                            Button(Self.downloadLabel) {
                                Task { await runDownload(pkg) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .width(Self.downloadWidth)
                }
                .tableStyle(.inset(alternatesRowBackgrounds: false))
                .scrollContentBackground(.hidden)
                .background(Palette.bg)
            }
        }
    }

    // MARK: - Widths

    static let versionWidth: CGFloat = 80
    static let downloadWidth: CGFloat = 90
    /// Repo's least: its width in the default window.
    static let repoLeast: CGFloat = 90

    /// What Package keeps before Repo grows past `repoLeast`: its width in
    /// the default window, a 640-point pane beside the sidebar's usual 260,
    /// so the table there is as it was.
    static let packageKeeps: CGFloat = Metrics.windowMinWidth - 260 - Metrics.insetTableChrome(columns: 4)
        - versionWidth - repoLeast - downloadWidth

    /// Repo's width in a pane `paneWidth` wide, for results from `ids`: the
    /// widest chip whole (`repoChipWidth`), as far as the pane has room for
    /// it beside Package's `packageKeeps`, and at least `repoLeast`.
    static func repoWidth(for ids: [String], paneWidth: CGFloat) -> CGFloat {
        let widest = ids.map(repoChipWidth).max() ?? repoLeast
        let room = paneWidth - Metrics.insetTableChrome(columns: 4) - versionWidth - downloadWidth - packageKeeps
        return max(repoLeast, min(widest, room))
    }

    /// A repository's chip, whole: its words at the chip's font,
    /// `AppFont.label` (11-point semibold, small capitals), the chip's 6
    /// points a side, and a point to spare each side, rounded up.
    static func repoChipWidth(_ id: String) -> CGFloat {
        let base = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let smallCapitals = base.fontDescriptor.addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kLowerCaseType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kLowerCaseSmallCapsSelector,
        ]]])
        let font = NSFont(descriptor: smallCapitals, size: 11) ?? base
        return ((id as NSString).size(withAttributes: [.font: font]).width + 12 + 2).rounded(.up)
    }

    private var emptyText: String {
        if store.hasSearched && !store.isSearching {
            return "No results."
        }
        return "Type a query and press Search."
    }

    private func triggerSearch() {
        searchTask?.cancel()
        searchTask = Task { await runSearch() }
    }

    private func runSearch() async {
        do {
            _ = try await store.search(query: query)
        } catch is CancellationError {
            // Superseded by a newer search; drop silently.
        } catch {
            store.lastError = error.localizedDescription
        }
    }

    /// From the result's own repository: the build shown, never another
    /// repository's higher version of the same id.
    private func runDownload(_ pkg: CanisterPackage) async {
        do {
            try await store.fetch(pkg.packageId, repository: pkg.repositoryId, name: pkg.name)
        } catch {
            store.lastError = error.localizedDescription
        }
    }
}

/// The label a Canister or Repos row shows in place of its Download button
/// when the tweaks library already holds that package's file. Graft names a
/// fetched file `<package id>_<version>[_<arch>].deb`, so a row matches a
/// library file with exactly that start, followed by `_` or the extension: a
/// longer id or version that shares the start (`com.a.b_1.0` against
/// `com.a.bc_1.0`, or `_1.0` against `_1.0.1`) doesn't match. The id and
/// version are written as the CLI writes them into a name (`libraryPart`).
struct DownloadedMark: View {
    let filename: String

    static let label = "Downloaded"

    /// "In your tweaks: example-tweak_1.0.0_iphoneos-arm64.deb. Delete it
    /// there to download it again."
    static func help(_ filename: String) -> String {
        "In your tweaks: \(filename). Delete it there to download it again."
    }

    /// A name's part as the CLI writes it into a library filename: anything
    /// but letters, digits and `.+~-` becomes `_` (an epoch's `1:2.0` is
    /// `1_2.0`).
    static func libraryPart(_ part: String) -> String {
        String(part.unicodeScalars.map { scalar -> Character in
            switch scalar {
            case "A"..."Z", "a"..."z", "0"..."9", ".", "+", "~", "-": return Character(scalar)
            default: return "_"
            }
        })
    }

    /// Whether a section's pane shows the mark, so the library is read when
    /// it opens.
    static func readsLibrary(_ section: SidebarSection) -> Bool {
        section == .canister || section == .repos
    }

    /// The library file for this package and version, the first by name when
    /// the library holds several architectures of it; nil when none.
    static func filename(packageId: String, version: String, in files: Set<String>) -> String? {
        // The CLI drops leading dots from the whole name.
        var stem = "\(libraryPart(packageId))_\(libraryPart(version))"
        while stem.hasPrefix(".") { stem.removeFirst() }
        return files.sorted().first { file in
            file == stem + ".deb" || file.hasPrefix(stem + "_")
        }
    }

    var body: some View {
        Text(Self.label)
            .font(AppFont.monoSmall)
            .foregroundStyle(Palette.textDim)
            .lineLimit(1)
            .help(Self.help(filename))
    }
}

/// Runs `reload` each time a Canister or Repos Download lands, so the library
/// the "Downloaded" mark reads holds the new file.
struct ReloadsLibraryOnDownload: ViewModifier {
    @ObservedObject var canister: CanisterStore
    @ObservedObject var repos: RepoStore
    let reload: () -> Void

    static func landed(_ note: FetchNote?) -> Bool {
        if case .downloaded? = note { return true }
        return false
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: canister.fetchResult) { note in
                if Self.landed(note) { reload() }
            }
            .onChange(of: repos.fetchResult) { note in
                if Self.landed(note) { reload() }
            }
    }
}

/// What Canister and Repos say after a Download lands: which tweak, by the
/// name Graft shows for it elsewhere, and where to attach it. ReposView draws
/// it too, so the two panes say it the same way.
///
/// It sits under the pane's toolbar, the full width of the pane, where the
/// Tweaks page shows a tweak update that landed. In the toolbar it would
/// share Repos' packages toolbar, a few hundred points wide in the narrowest
/// window, with the filter field and two buttons. It has the success line's
/// look, a finished setup's or export's: the green checkmark, then the words
/// at body size in the text color.
///
/// Outside any scroll view, so its lines are bounded: two at most, cut in
/// the middle where a long name needs more, so the sentence keeps its last
/// words, where to attach it. Its tooltip holds the whole sentence, then the
/// file's name and size.
struct DownloadedTweakLine: View {
    let tweak: DownloadedTweak

    /// "Downloaded example-tweak. Attach it from an app's page."
    static func text(_ tweak: DownloadedTweak) -> String {
        "Downloaded \(tweak.displayName). Attach it from an app's page."
    }

    /// "example-tweak_1.0.0_iphoneos-arm64.deb, 19 KB", in the size format
    /// every other file in the app is shown in.
    static func fileDetails(_ tweak: DownloadedTweak) -> String {
        "\(tweak.filename), \(fileSize(tweak.sizeBytes))"
    }

    /// The line's tooltip: the sentence, then the file.
    static func help(_ tweak: DownloadedTweak) -> String {
        text(tweak) + "\n" + fileDetails(tweak)
    }

    /// The most lines the sentence takes.
    static let lines = 2

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Symbols.ok.image(size: 14)
                .foregroundStyle(Palette.success)
                .accessibilityHidden(true)
            Text(Self.text(tweak))
                .font(AppFont.bodyMedium)
                .foregroundStyle(Palette.text)
                .lineLimit(Self.lines)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .help(Self.help(tweak))
        }
        .padding(.horizontal, Metrics.paneGutter)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface2.opacity(0.5))
    }
}
