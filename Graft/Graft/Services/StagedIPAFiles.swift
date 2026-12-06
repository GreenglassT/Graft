import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Show in Finder and Save IPA… for the IPA a dump just staged (2.4), and
/// for the app page's Save IPA… (2.5.1, `SaveIPA`), whose panel opens in a
/// folder of the page's choosing (`chooseAppIPASaveURL`).
///
/// A dump stages its decrypted IPA in Graft's cache, and the Decrypt card
/// offers to add it as an app. Someone dumping from a jailbroken device
/// mostly wants the file itself, so the card's success line, and the
/// installed-apps row that offers the same file, can also show it in Finder
/// or save a copy anywhere.
///
/// The three steps that reach outside the app are closures, so a test passes
/// its own and nothing it presses opens a Finder window or a Save panel.
/// `live` is the app's: NSWorkspace, NSSavePanel and `placeCopy(of:at:)`,
/// named only in `GraftApp` (`NoRealDefaultsTests`). `inert`, the default
/// everywhere else, shows nothing and saves nothing. `live`'s first two also
/// refuse in a test host (`AdminShell.insideTests`), as a second layer: a
/// test's safety can't rest on the code it tests.
///
/// **A copy, never the cached file.** The cache is what a build reads, and
/// the add sheet, the Cache pane and `--delete-staged` all count on the file
/// staying where the CLI put it. Save IPA… only reads it, and won't write in
/// the folder it's in, which covers the cached file itself
/// (`refusal(saving:to:)`).
struct StagedIPAFiles {
    /// Show `file` in Finder.
    var reveal: @MainActor (_ file: URL) -> Void
    /// Ask where to save a copy, suggesting `suggestedName`, or nil for
    /// Cancel. Overwriting is the panel's own Replace prompt, answered before
    /// this returns; nothing after it asks again.
    var chooseSaveURL: @MainActor (_ suggestedName: String) async -> URL?
    /// Copy `from` to `to`, replacing a file at `to`: the panel asked.
    var copy: @MainActor (_ from: URL, _ to: URL) async throws -> Void
    /// The app page's Save IPA… (`SaveIPA`): ask where to save the IPA
    /// builds use, suggesting `suggestedName`, opening in `folder` (the last
    /// one chosen, or Desktop), or nil for Cancel. The panel asks before
    /// Replace, as above. The default saves nothing, as `inert` does.
    var chooseAppIPASaveURL: @MainActor (_ suggestedName: String, _ folder: URL?) async -> URL? = { _, _ in nil }

    static var live: StagedIPAFiles {
        StagedIPAFiles(
            reveal: showInFinder, chooseSaveURL: askWhereToSave, copy: placeCopy,
            chooseAppIPASaveURL: askWhereToSaveAppIPA
        )
    }

    /// Shows nothing, and every Save panel is cancelled, so nothing is
    /// copied: `DeviceAppsStore`'s and `ContentView`'s default.
    static let inert = StagedIPAFiles(reveal: { _ in }, chooseSaveURL: { _ in nil }, copy: { _, _ in })

    /// The label of each, shared by the card and the row.
    static let showInFinderLabel = AppDetailView.showInFinderLabel
    static let saveLabel = "Save IPA…"
    static let savingLabel = "Saving…"

    /// What Save IPA… suggests: "<App name> <version>.ipa", made safe for a
    /// file name the way Export IPA…'s suggestion is.
    static func suggestedName(appName: String, version: String) -> String {
        AppDetailView.exportFilename(name: appName, version: version)
    }

    @MainActor
    static func showInFinder(_ file: URL) {
        guard !AdminShell.insideTests else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    /// The Save panel, in Downloads, as a sheet on Graft's window when there
    /// is one (`AppDetailView.sheetParent`, Export IPA…'s rule).
    @MainActor
    static func askWhereToSave(_ suggestedName: String) async -> URL? {
        await askWhere(
            suggestedName,
            in: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first,
            message: "A copy of the decrypted IPA, for your own devices. Graft keeps its own copy for builds."
        )
    }

    /// The app page's Save panel (`SaveIPA`), opening in `folder`.
    @MainActor
    static func askWhereToSaveAppIPA(_ suggestedName: String, _ folder: URL?) async -> URL? {
        await askWhere(suggestedName, in: folder, message: SaveIPA.panelMessage)
    }

    @MainActor
    private static func askWhere(_ suggestedName: String, in folder: URL?, message: String) async -> URL? {
        guard !AdminShell.insideTests else { return nil }
        let panel = NSSavePanel()
        panel.title = SaveIPA.panelTitle
        panel.message = message
        panel.prompt = SaveIPA.panelPrompt
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .data]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = folder
        let response: NSApplication.ModalResponse
        if let window = AppDetailView.sheetParent(
            main: NSApp.mainWindow, frontToBack: NSApp.orderedWindows,
            usable: { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
        ) {
            response = await withCheckedContinuation { done in
                panel.beginSheetModal(for: window) { done.resume(returning: $0) }
            }
        } else {
            response = panel.runModal()
        }
        guard response == .OK else { return nil }
        return panel.url
    }

    /// Copy `source` to `destination` the way Export IPA… places its file
    /// (`ExportStaging`): into a folder of its own on the destination's
    /// volume, outside the folders macOS protects, then moved into place, or
    /// swapped in over the file the user chose to replace. Graft.app isn't
    /// sandboxed, and the Save panel's grant covers the file the user chose,
    /// not a temporary one beside it in Downloads, which could raise a Files
    /// and Folders prompt. A copy that fails leaves a replaced file as it was.
    ///
    /// The bytes are copied off the main actor: a dumped IPA can be hundreds
    /// of megabytes, and the window would freeze for it.
    @MainActor
    static func placeCopy(of source: URL, at destination: URL) async throws {
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: source.path])
        }
        do {
            let staging = try ExportStaging.prepare(
                for: destination, replacing: FileManager.default.fileExists(atPath: destination.path)
            )
            defer { staging.discard() }
            let copyItem = staging.ops.copyItem
            let staged = staging.stagedFile
            do {
                try await Task.detached(priority: .userInitiated) { try copyItem(source, staged) }.value
            } catch let error as CocoaError {
                // Named as the user's file, not the staging folder's copy.
                var info = error.userInfo
                info[NSFilePathErrorKey] = destination.path
                info[NSURLErrorKey] = nil
                throw CocoaError(error.code, userInfo: info)
            }
            try await staging.place()
        } catch let error as ExportStagingError {
            // Its sentences are Export IPA…'s ("The IPA was built, but…"):
            // say what went wrong underneath instead.
            throw error.underlying
        }
    }

    /// The card's error line for a copy that failed.
    static func failure(saving destination: URL, _ error: Error) -> String {
        "Graft couldn't save a copy of the IPA as \(destination.path). \(error.localizedDescription)"
    }

    /// Why Save IPA… won't write at `destination`, or nil: it's in the folder
    /// the staged IPA is in, Graft's cache, where a second IPA would be one
    /// more staged file and the same name would replace Graft's own copy.
    /// By file identity, so another spelling of the folder is the same one.
    static func refusal(saving source: URL, to destination: URL) -> String? {
        guard let cache = identity(of: source.deletingLastPathComponent().path),
              identity(of: destination.deletingLastPathComponent().path) == cache
        else { return nil }
        return refusedInCache
    }

    static let refusedInCache = "Nothing was saved: that's the folder where Graft keeps its own "
        + "copy of the IPA. Choose another folder."

    private struct Identity: Equatable {
        let device: Int32
        let inode: UInt64
    }

    private static func identity(of path: String) -> Identity? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Identity(device: info.st_dev, inode: info.st_ino)
    }
}

/// Show in Finder and Save IPA…, as the Decrypt card's success line and an
/// installed-apps row draw them beside Add as app: small, plain labels, each
/// at its own width.
struct StagedIPAFileButtons: View {
    /// The staged IPA.
    let file: URL
    /// A Save IPA… is under way (`DeviceAppsStore.isSavingCopy`).
    let isSaving: Bool
    let onReveal: () -> Void
    let onSave: () -> Void

    var body: some View {
        Button(StagedIPAFiles.showInFinderLabel, action: onReveal)
            .controlSize(.small)
            .fixedSize()
            .help(file.path)
        SaveIPAButton(
            isSaving: isSaving,
            help: "Save a copy of the decrypted IPA, for your own devices. Graft keeps its own copy for builds.",
            action: onSave
        )
        .controlSize(.small)
    }
}

/// Save IPA…, with "Saving…" and a spinner while it runs: the Decrypt
/// card's and an app page's. Its size comes from where it's used.
struct SaveIPAButton: View {
    let isSaving: Bool
    var disabled = false
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if isSaving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(StagedIPAFiles.savingLabel)
                }
            } else {
                Text(StagedIPAFiles.saveLabel)
            }
        }
        .fixedSize()
        .disabled(isSaving || disabled)
        .help(help)
    }
}
