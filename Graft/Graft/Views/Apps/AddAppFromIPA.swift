import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The From IPA tab's state: nothing chosen yet, a file being read, what the
/// CLI read from it (`--inspect-ipa`), or a line saying why it can't be used.
enum FromIPAState: Equatable {
    case empty
    case reading(URL)
    case read(IPAInfoRecord, URL)
    case refused(String)
}

/// Every sentence the From IPA tab says. The app's own words, picked by what
/// the CLI reported (`ipa-info`'s `reason` and fields) and by `MacSupport`,
/// not the CLI's message, which is written for Terminal; except for
/// `badLayout`, whose message names what a repack got wrong ("This IPA holds
/// … twice") in words for anyone.
enum FromIPAText {
    static let dropHere = "Drop an IPA here"
    static let choose = "Choose IPA…"
    static let chooseAnother = "Choose another IPA…"
    static let oneAtATime = "Drop one IPA at a time."
    static func reading(_ filename: String) -> String { "Reading \(filename)…" }

    /// Also what a read that stalls says: an iCloud Drive file still
    /// downloading reads as one that never ends (`ConfigStore.inspectTimeout`).
    static let damaged = "Graft couldn't read this IPA. It may be damaged, or still downloading."

    /// For `badLayout` without a message from the CLI.
    static let badLayout = "This IPA's file layout isn't supported. Repack it, or download another copy."

    static func line(for reason: IPAInfoReason, message: String? = nil) -> String {
        switch reason {
        case .missing: return "Graft can't find that file anymore."
        case .notAllowed:
            return "macOS didn't let Graft read this file. Allow Graft in System Settings › Privacy & Security › "
                + "Files and Folders, then try again."
        case .notIPA: return "That file isn't an IPA."
        case .noApp: return "This IPA has no app inside it."
        case .badInfo: return "Graft can't read this IPA's app details, so it can't add it."
        case .unsafeLinks: return "This IPA has a link that points outside the app, so Graft won't use it."
        case .badLayout:
            let said = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return said.isEmpty ? badLayout : said
        case .damaged, .unknown: return damaged
        }
    }

    static let encryptedWillDecrypt = "Still encrypted. Graft decrypts it when you add the app, if it was downloaded "
        + "with the Apple ID set up for decryption."
    static let encryptedNotSetUp = "This IPA is still encrypted. Set up decryption in Settings › App Store, or use a decrypted copy."
    static let encryptedNeedsAppleSilicon = "This IPA is still encrypted, and only a Mac with Apple silicon can decrypt it. Use a decrypted copy."
    static let encryptedNeedsAppleSiliconDownload = "This IPA is still encrypted, and only the Apple silicon download of Graft can decrypt it. Use a decrypted copy."
    static let encryptedNeedsAppleSiliconDownloadAndMacOS14 = "This IPA is still encrypted, and only the Apple silicon download of Graft, which needs macOS 14 or later, can decrypt it. Use a decrypted copy."

    /// What VoiceOver hears as the tab's state changes; nil for nothing new.
    static func announcement(for state: FromIPAState) -> String? {
        switch state {
        case .empty: return nil
        case let .reading(url): return reading(url.lastPathComponent)
        case let .refused(line): return line
        case let .read(record, _): return "\(title(record)). Check its name, then add it."
        }
    }
    static let addWithoutIPA = "Add without IPA"
    /// An encrypted Apple TV app (2.6, spec §2.3): refused, with no decrypt offer.
    static let encryptedTVOS = "This tvOS app is still encrypted. Graft can decrypt iPhone and iPad "
        + "apps on this Mac, but not Apple TV apps. Use a decrypted IPA."
    static let withoutIPA = "Graft adds the app without this file. To build the app, add a decrypted IPA on its page."
    static let nameFromBundleID = "This IPA doesn't name the app, so the bundle ID is the name. The name also shows under the app's icon."
    static func alreadyInGraft(_ app: String) -> String { "\(app) is already in Graft." }
    static func useFor(_ app: String) -> String { "Use this IPA for \(app)" }
    static func caseDiffers(_ app: String) -> String {
        "This IPA's bundle ID differs from \(app)'s only in capitalization, so Graft can't use it for \(app)."
    }
    static func hold(_ app: String, at version: String) -> String { "Hold \(app) at \(version), so builds use this IPA" }
    /// The hold box in Add App: the file's version in place of the one builds use.
    static func buildFrom(_ version: String, instead: String) -> String { "Build from \(version) instead of \(instead)" }
    /// The hold's cost, said under the box here and under the app page's
    /// hold button (`AppDetailView.olderDropLine`).
    static let whileHeld = "While held, newer versions don't count as updates."

    /// "Example 21.16.2"
    static func title(_ record: IPAInfoRecord) -> String {
        [record.displayName, record.version].compactMap { $0 }.joined(separator: " ")
    }

    /// "com.example.app · iOS 16.0 or later · iPhone and iPad", or for an
    /// Apple TV app "com.example.tv · tvOS 17.0 or later · Apple TV" (2.6).
    static func details(_ record: IPAInfoRecord) -> String {
        let os = record.isAppleTV ? "tvOS" : "iOS"
        let devices = record.isAppleTV ? "Apple TV" : record.deviceFamily.flatMap(family)
        return [record.bundleId, record.minimumIOS.map { "\(os) \($0) or later" }, devices]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static func family(_ names: [String]) -> String? {
        switch Set(names) {
        case ["iphone", "ipad"]: return "iPhone and iPad"
        case ["iphone"]: return "iPhone only"
        case ["ipad"]: return "iPad only"
        default: return nil
        }
    }

    /// "Example.ipa · 312.5 MB"
    static func file(_ record: IPAInfoRecord) -> String {
        [record.filename, record.sizeBytes.map(fileSize)].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The From IPA tab's decisions, pure so a test can ask them.
enum FromIPA {
    /// What one read leads to.
    enum Outcome: Equatable {
        case show(FromIPAState)
        /// A CLI from before `--inspect-ipa`: the file goes to Manual's Source
        /// IPA and the fields are typed, as before (both shapes).
        case manual(URL)
        /// The CLI failed some other way: its words go in the sheet's banner.
        case failed(String)
    }

    static func outcome(_ inspection: ConfigStore.IPAInspection, url: URL) -> Outcome {
        switch inspection {
        case let .read(record): return .show(.read(record, url))
        case let .unusable(reason, message): return .show(.refused(FromIPAText.line(for: reason, message: message)))
        case .timedOut: return .show(.refused(FromIPAText.damaged))
        case .olderCLI: return .manual(url)
        case let .failed(message): return .failed(message)
        }
    }

    /// What Add does, and says (`buttonTitle`).
    enum Action: Equatable {
        case add(hold: Bool)
        /// Encrypted, and this Mac can't decrypt it: the app alone.
        case addWithoutIPA
        /// The bundle id is already in Graft: the file, for that app.
        case useFor(app: String, hold: Bool)
        /// The bundle id is already in Graft, and the file can't be its IPA:
        /// this Mac can't decrypt it, or its bundle id differs in case
        /// (`--provide-ipa` compares exactly). A disabled button, with the
        /// line under it that says why (`encryptedLines`, `caseLine`).
        case unavailable(app: String)
        /// An encrypted Apple TV app (2.6): Graft can't decrypt it, and an
        /// Apple TV app added without its IPA would be added as an iPhone
        /// one. A disabled Add, with `FromIPAText.encryptedTVOS` under it.
        case refusedTVOS
    }

    /// Whether this Mac can stage the file: it isn't known to be encrypted, or
    /// it can be decrypted here. An unjudged file (`encrypted` nil) is staged,
    /// and staging judges it.
    static func stagesHere(_ record: IPAInfoRecord, mac: MacSupport) -> Bool {
        if record.isAppleTV { return record.encrypted != true }  // never decrypted here
        return record.encrypted != true || (mac.unavailableLine == nil && record.decryptReady == true)
    }

    static func action(_ record: IPAInfoRecord, mac: MacSupport, holdTicked: Bool) -> Action {
        if record.isAppleTV && record.encrypted == true { return .refusedTVOS }
        let hold = holdTicked && record.buildsFromInstead != nil
        let stages = stagesHere(record, mac: mac)
        if let app = record.configuredAs {
            return stages && record.bundleIdCaseDiffers != true ? .useFor(app: app, hold: hold) : .unavailable(app: app)
        }
        return stages ? .add(hold: hold) : .addWithoutIPA
    }

    /// Why an Apple TV app's IPA can't be added yet, or nil: on a free Apple
    /// ID, until Xcode's setup is ready (spec §5.1). Then it adds as
    /// Sideload, as on a paid account (`request`). While the first check
    /// runs it says so. `xcodeTV` nil: no Xcode route here, which says
    /// nothing, as before it.
    static func xcodeTVLine(_ record: IPAInfoRecord, account: AccountMode?, xcodeTV: XcodeTVReadiness?) -> String? {
        guard record.isAppleTV, let xcodeTV else { return nil }
        return PaidOnly.appleTV(account, xcodeTV: xcodeTV)
    }

    /// Under a disabled "Use this IPA for …" whose file differs from the app's
    /// bundle id in case; nil otherwise.
    static func caseLine(_ record: IPAInfoRecord, label: String) -> String? {
        record.configuredAs != nil && record.bundleIdCaseDiffers == true ? FromIPAText.caseDiffers(label) : nil
    }

    /// The hold box: only when builds would use another copy, and the file
    /// will be staged.
    static func offersHold(_ record: IPAInfoRecord, mac: MacSupport) -> Bool {
        record.buildsFromInstead != nil && record.version != nil && stagesHere(record, mac: mac)
            && record.bundleIdCaseDiffers != true
    }

    static func encryptedLines(_ record: IPAInfoRecord, mac: MacSupport) -> [String] {
        guard record.encrypted == true else { return [] }
        if record.isAppleTV { return [FromIPAText.encryptedTVOS] }
        if mac.unavailableLine != nil {
            if !mac.appleSiliconMac { return [FromIPAText.encryptedNeedsAppleSilicon] }
            return [mac.opensAppleSiliconDownload ? FromIPAText.encryptedNeedsAppleSiliconDownload
                                                  : FromIPAText.encryptedNeedsAppleSiliconDownloadAndMacOS14]
        }
        return record.decryptReady == true
            ? [FromIPAText.encryptedWillDecrypt]
            : [FromIPAText.encryptedNotSetUp]
    }

    static func buttonTitle(_ action: Action, label: (String) -> String) -> String {
        switch action {
        case .add: return "Add"
        case .addWithoutIPA: return FromIPAText.addWithoutIPA
        case let .useFor(app, _), let .unavailable(app): return FromIPAText.useFor(label(app))
        case .refusedTVOS: return "Add"
        }
    }

    /// What Add sends, or nil when it can send nothing.
    static func request(
        _ record: IPAInfoRecord, file: URL, action: Action, name: String, displayName: String?,
        delivery: DeliveryMode
    ) -> AddAppSheet.Request? {
        guard let bundleId = record.bundleId else { return nil }
        switch action {
        case .unavailable, .refusedTVOS:
            return nil
        case let .add(hold):
            // An Apple TV app is Sideload only; the CLI reads the platform
            // from the IPA itself.
            return .fromIPA(name: name, bundleId: bundleId, displayName: displayName,
                            delivery: record.isAppleTV ? .sideload : delivery, ipa: file, hold: hold,
                            platform: record.platform)
        case .addWithoutIPA:
            return .manual(name: name, bundleId: bundleId, displayName: displayName, delivery: delivery, ipa: nil)
        case let .useFor(app, hold):
            return .useIPA(app: app, ipa: file, hold: hold)
        }
    }

    /// What the sheet calls an app already in Graft: its sidebar name, else its key.
    static func label(of app: String, in apps: [AppRecord]) -> String {
        apps.first { $0.name == app }?.displayName ?? app
    }
}

/// One read at a time for the From IPA tab. A newer read, or `cancel()`,
/// stops the older one's CLI and drops its answer: a second drop, Choose
/// Another…, and the sheet closing (Cancel) all come through here.
@MainActor
final class FromIPAReader {
    private var task: Task<Void, Never>?
    private let timeout: Duration

    /// `nonisolated`, so the sheet can hold one in `@State` from its own
    /// (non-isolated) initializer.
    nonisolated init(timeout: Duration = ConfigStore.inspectTimeout) {
        self.timeout = timeout
    }

    var isReading: Bool { task != nil }

    func read(_ url: URL, with store: ConfigStore, then: @escaping @MainActor (FromIPA.Outcome) -> Void) {
        task?.cancel()
        let timeout = self.timeout
        task = Task { [weak self] in
            let inspection = await store.inspectIPA(at: url, timeout: timeout)
            guard !Task.isCancelled else { return }
            self?.task = nil
            then(FromIPA.outcome(inspection, url: url))
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

/// A drop for From IPA, from its own target or anywhere on the sheet.
enum FromIPADrop {
    /// One file goes to `onFile` on the main actor. Several are refused through
    /// `onSeveral`, before any is read. False rejects the drop.
    @discardableResult
    static func accept(
        _ providers: [NSItemProvider],
        onFile: @escaping @MainActor (URL) -> Void,
        onSeveral: @escaping @MainActor () -> Void
    ) -> Bool {
        guard providers.count == 1, let provider = providers.first else {
            if providers.count > 1 { Task { @MainActor in onSeveral() } }
            return false
        }
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return false }
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
            guard let data, let url = URL(dataRepresentation: data, relativeTo: nil, isAbsolute: true) else { return }
            Task { @MainActor in onFile(url) }
        }
        return true
    }
}

/// "Choose IPA…" or "Choose another IPA…": an open panel for one .ipa.
struct ChooseIPAButton: View {
    let title: String
    let onFile: (URL) -> Void
    @State private var choosing = false

    var body: some View {
        Button(title) { choosing = true }
            .fileImporter(
                isPresented: $choosing,
                allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data],
                allowsMultipleSelection: false
            ) { result in
                if case let .success(urls) = result, let url = urls.first { onFile(url) }
            }
    }
}

/// From IPA's drop target. Its own, not `IPADropZone`: that one's refusals
/// and "IPA:" row are the app pane's, and here every file goes to the CLI,
/// which judges it.
struct IPAFileTarget: View {
    let onFile: (URL) -> Void
    let onSeveral: () -> Void
    /// False while Add works: a drop is refused, not accepted and ignored.
    var accepting = true
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Symbols.dropIPA.image(size: 18).foregroundStyle(Palette.textDim)
            Text(FromIPAText.dropHere).font(AppFont.bodyMedium).foregroundStyle(Palette.text)
            Spacer()
            ChooseIPAButton(title: FromIPAText.choose, onFile: onFile)
        }
        .padding(Metrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Metrics.radius)
                .strokeBorder(hovering ? Palette.accent : Palette.line,
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        )
        .onDrop(of: [.fileURL], isTargeted: $hovering) { providers in
            accepting && FromIPADrop.accept(providers, onFile: onFile, onSeveral: onSeveral)
        }
    }
}
