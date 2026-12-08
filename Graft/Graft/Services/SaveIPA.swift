import Foundation

private typealias Flag = CLIContract.Flag

/// Save IPA… on an app's page (2.5.1): the staged IPA builds would use,
/// saved as it is, where the user chooses.
///
/// The file is the decrypted app as Graft holds it, without the Apple ID's
/// account data: staging takes that out (`provide_ipa.stage`), and the CLI
/// heals an IPA staged before it did, as a build does. No tweaks, no Edit
/// App options, not signed. Nothing here decrypts, so it works the same on an
/// Intel Mac. Export IPA…, beside it on the IPA line, makes the tweaked,
/// ready-to-sign file.
///
/// What it says names no source. A staged IPA came from the App Store, a
/// drop or a dump, and nothing the page reads says which: `cached-ipa` has
/// no source, and `ipa-saved`'s `source` is the staged file's path.
///
/// `--save-ipa` does the reading and refusing (an IPA that's still
/// encrypted, a hold honored); the app asks where, then has the CLI write
/// into a staging folder of its own and places the file there itself, as
/// Export IPA… does (`ExportStaging`). It changes nothing in Graft, so it
/// isn't a `mutate`: nothing reloads.
enum SaveIPA {
    static let label = StagedIPAFiles.saveLabel
    static let savingLabel = StagedIPAFiles.savingLabel
    static let help = "Save the IPA builds use, as Graft holds it: decrypted, unsigned, no tweaks."
    /// Under the IPA line, while Export IPA… and Save IPA… are both on it:
    /// how the two files differ.
    static let differs = "Export IPA… adds your tweaks and Edit App options, ready to sign on your "
        + "device. Save IPA… is the app as Graft holds it: no tweaks, none of your account data. "
        + "Both are for your own use: don't share them."
    static let panelTitle = "Save IPA"
    static let panelMessage = "The decrypted app as Graft holds it: unsigned, no tweaks. For your own use."
    static let panelPrompt = "Save"
    /// The folder the last Save panel chose, through `@AppStorage`.
    static let folderKey = "saveIPAFolder"

    /// The line under the button once a save is done.
    static func savedLine(_ filename: String) -> String { "Saved \(filename)" }

    /// Whether the page offers Save IPA…: there's a file builds would use,
    /// and the CLI said it can save it. An older CLI, without `--save-ipa`,
    /// doesn't say so, and the button stays hidden.
    /// (`savesIPA` is false for a record of nothing staged.)
    static func offers(_ cached: CachedIPARecord?) -> Bool {
        cached?.savesIPA == true
    }

    /// Where the Save panel opens: the folder last saved in, while it's still
    /// a folder, else `desktop`.
    static func startFolder(last: String, desktop: URL?, isFolder: (String) -> Bool) -> URL? {
        if !last.isEmpty, isFolder(last) { return URL(fileURLWithPath: last, isDirectory: true) }
        return desktop
    }

    static let noSettings = ExportStaging.noSettings(feature: "Save IPA", verb: "save")

    /// Why Save IPA… won't write at `destination`, or nil: it's in Graft's
    /// own folder for staged IPAs or archived builds, which the CLI refuses
    /// too, but never sees here (it writes into the staging folder). Nil
    /// `paths` is a refusal, for Export IPA…'s reason: without them Graft
    /// can't tell.
    static func refusal(for destination: URL, paths: SettingsPaths?) -> String? {
        guard let paths else { return noSettings }
        return ExportStaging.ownFolderRefusal(
            "Graft won't save the IPA in", for: destination, cacheDir: paths.cacheDir, builtDir: paths.builtDir
        )
    }

    /// The page's line for a save that didn't happen.
    static func failure(saving destination: URL, _ error: Error) -> String {
        "Graft couldn't save \(destination.lastPathComponent). \(error.localizedDescription)"
    }

    /// Whether Save IPA… is off: a get or a drop is about to replace this
    /// app's file, or a save is under way, for this app or another (one at a
    /// time, from the press: the Save panel is part of it).
    static func isDisabled(appBusy: Bool, saving: Bool) -> Bool {
        appBusy || saving
    }

    /// Whether the page still shows `outcome`: for this app, and a "Saved …"
    /// line only while the staged file it copied is the one builds use. A
    /// later get or drop stages another file, and the line would name a
    /// version the page no longer has.
    static func shows(_ outcome: Outcome, for app: String, cached: CachedIPARecord?) -> Bool {
        guard outcome.app == app else { return false }
        guard case let .saved(_, saved) = outcome, let source = saved.record.source, let cached else {
            return true
        }
        return source == cached.path
    }

    /// How the last Save IPA… on a page ended, for the app it was for.
    enum Outcome: Equatable {
        case saved(app: String, SavedIPA)
        case failed(app: String, String)

        var app: String {
            switch self {
            case let .saved(app, _), let .failed(app, _): return app
            }
        }
    }
}

/// A save that happened: the CLI's record of the file, and the warnings it
/// gave on the way (`log` events sourced `CLIContract.warningLogSource`),
/// which the page shows under the "Saved …" line.
struct SavedIPA: Equatable {
    let record: IPASavedRecord
    let warnings: [String]
}

/// Why `ConfigStore.saveIPA` saved nothing, said for the page: the CLI's
/// refusal in its own words, or why the file couldn't be written or placed.
struct SaveIPAError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) { errorDescription = message }
}

extension ConfigStore {
    /// Save IPA…'s work once the Save panel has answered: `--save-ipa` into
    /// a staging folder of its own on `destination`'s volume, then the file
    /// put at `destination` (`ExportStaging.place`). Graft.app isn't
    /// sandboxed, and the Save panel's grant covers the file the user chose,
    /// not a temporary one the CLI would make beside it in Desktop or
    /// Downloads, which could raise a Files and Folders prompt; so the CLI
    /// never writes there, and needs no `--overwrite`: the panel asked
    /// before Replace (`replacing`), and the placing replaces.
    ///
    /// Not `mutate`: it changes nothing in Graft, so there's nothing to
    /// reload. Returns the CLI's record, for the file at `destination`, with
    /// the warnings the CLI gave.
    func saveIPA(appName: String, to destination: URL, replacing: Bool) async throws -> SavedIPA {
        let staging: ExportStaging
        do {
            staging = try ExportStaging.prepare(
                for: destination, replacing: replacing, folderWords: "the save's temporary folder"
            )
        } catch {
            throw SaveIPAError(SaveIPA.failure(saving: destination, Self.underlying(error)))
        }
        defer { staging.discard() }
        let events: [BuildEvent]
        do {
            events = try await runner.runEvents(
                [Flag.json, appName, Flag.saveIPA, staging.stagedFile.path], failing: "Save IPA"
            )
        } catch let error as CLIError {
            throw SaveIPAError(staging.userFacing(error.localizedDescription))
        }
        guard let made = events.lazy.compactMap({ event -> IPASavedRecord? in
            if case let .ipaSaved(record) = event, !record.dryRun { return record }
            return nil
        }).first else {
            throw SaveIPAError(
                "Saving finished without saying where it wrote the IPA, so nothing was saved as "
                    + "\(destination.path)."
            )
        }
        do {
            let replaced = try await staging.place()
            return SavedIPA(record: made.placed(at: destination, replaced: replaced), warnings: events.warningLines)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SaveIPAError(SaveIPA.failure(saving: destination, Self.underlying(error)))
        }
    }

    /// What went wrong underneath one of `ExportStaging`'s errors, whose
    /// sentences are Export IPA…'s ("The IPA was built, but…").
    private static func underlying(_ error: Error) -> Error {
        (error as? ExportStagingError)?.underlying ?? error
    }
}
