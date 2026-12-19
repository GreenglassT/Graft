import SwiftUI
import UniformTypeIdentifiers

/// The Apple account, set up in the app: what `graft --init` asks in Terminal,
/// as a few screens. Every screen is a state of `AccountSetupStore`, and this
/// only draws it.
///
/// On the first-run screen (`SetupView`) it starts at Welcome. In Settings
/// › Account it is a sheet that starts at the form or at the result, with
/// Cancel (`onCancel`).
struct AccountSetupView: View {
    @ObservedObject var store: AccountSetupStore
    /// The done screen's button: load the app, or close the Settings sheet.
    let onFinished: () -> Void
    /// Settings' Cancel. Nil on the first-run screen.
    var onCancel: (() -> Void)? = nil
    /// The first-run screen's check is still running: Start using Graft waits
    /// for it (ContentView finishes only once it has run).
    var finishing: Bool = false
    /// The apps, for the done screen's apps still set to Sideload: Settings
    /// passes `ContentView`'s, so Switch all to LiveContainer switches them
    /// and the line follows what config.yaml says. Nil on the first-run
    /// screen, whose `--init` runs with no config.yaml, so no apps.
    @ObservedOptionalObject var config: ConfigStore? = nil
    /// Told when Switch all to LiveContainer starts (true) and ends (false):
    /// Settings keeps its sheet from closing meanwhile, as while a setup
    /// writes.
    var onSwitchingAll: (Bool) -> Void = { _ in }
    /// Where the review's Copy UDID puts a device's UDID: the general
    /// pasteboard in the app (`GraftApp`, through `ContentView`), a
    /// pasteboard of its own in a test; nil, the default, copies nothing.
    var pasteboard: NSPasteboard? = nil
    /// The review's Open developer.apple.com: the browser in the app
    /// (`GraftApp`, through `ContentView`); the default opens nothing.
    var openPortal: @MainActor (URL) -> Void = { _ in }
    /// The free result's Open Apple TV settings, after the iPhone steps:
    /// Settings › Apple TV, where a free Apple ID's Apple TV setup is (as
    /// `BuildTargetBar`'s button opens it), once this screen is done with.
    /// Nil hides the button; the line stays.
    var onOpenAppleTVSettings: (() -> Void)? = nil

    @State private var choosing: Choice = .p12
    @State private var showingImporter = false
    /// The apps Switch all to LiveContainer asks about, while it asks.
    @State private var confirmingSwitchAll: [AppRecord]?
    @State private var switchingAll = false
    /// The apps Switch all to LiveContainer switched, by name in Graft, for
    /// the line that says so: two apps can show the same name.
    @State private var switchedAll: [String] = []
    /// What this Mac can't do, said on Welcome (`MacSupport.firstRunLine`).
    @Environment(\.macSupport) private var mac

    enum Choice { case p12, profile }

    static let p12Type = UTType(filenameExtension: "p12") ?? .data
    static let profileType = UTType(filenameExtension: "mobileprovision") ?? .data

    static let welcomeTitle = "Welcome to Graft"
    static let welcomeBody = "Graft adds tweaks to iOS apps and installs them on your iPhone "
        + "or iPad. First, choose your Apple account type."
    static let startLabel = "Get started"
    static let questionTitle = "Apple account type"
    static let questionBody = "Paid: Graft signs and installs apps itself. Free: Graft delivers apps "
        + "to LiveContainer, which SideStore or a similar tool keeps installed."
    static let freeLabel = "Free Apple ID"
    static let paidLabel = "Paid Apple Developer account"
    static let formTitle = "Your signing certificate and profile"
    static let p12Note = "Export your Apple Development certificate with its private key "
        + "from Keychain Access as a .p12. Leave the password empty if none was set. "
        + "Graft keeps it in your login keychain, never in a file."
    static let profileNote = "A development provisioning profile from developer.apple.com, "
        + "for the devices you install on."
    static let reviewTitle = "Review the signing details"
    static let setUpLabel = "Set up"
    /// Cancel's place while a setup writes: it can't be stopped halfway.
    static let settingUpLabel = "Setting up…"
    static let warningsTitle = "Warnings"
    static let finishLabel = "Start using Graft"
    static let doneLabel = "Done"
    static let freeStepsIntro = "On your iPhone or iPad, if not already done:"
    /// After the iPhone steps: where a free Apple ID's Apple TV setup is
    /// (spec §5.2's amendment), with `appleTVSettingsLabel` beside it.
    static let appleTVSetupLine = "Apple TV: Graft builds Apple TV apps with a free Apple ID through Xcode. "
        + "Settings › Apple TV walks you through it."
    static let appleTVSettingsLabel = SettingsRow.appleTV.openLabel

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.sectionGap) {
            switch store.step {
            case .welcome: welcome
            case .question: question
            case .paidForm: paidForm
            case let .paidReview(result): review(result)
            case let .done(result): done(result)
            }
            if let error = store.error {
                Text(error)
                    .font(Self.noteFont(error))
                    .foregroundStyle(Palette.danger)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // A refusal appears under the form with nothing else changing, so
        // VoiceOver says it (WCAG 4.1.3); the field it cleared is silent.
        .onChange(of: store.error) { error in
            if let error { VoiceOverAnnouncement.thisMac.post(error) }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [choosing == .profile ? Self.profileType : Self.p12Type],
            allowsMultipleSelection: false
        ) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            switch choosing {
            case .p12: store.form.p12Path = url.path
            case .profile: store.form.profilePath = url.path
            }
        }
    }

    // MARK: Screens

    private var welcome: some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            title(Self.welcomeTitle)
            prose(Self.welcomeBody)
            if let line = mac.firstRunLine {
                note(line)
            }
            Button(Self.startLabel) { store.begin() }
                .defaultButton()
        }
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            title(Self.questionTitle)
            prose(Self.questionBody)
            HStack(spacing: Metrics.controlGap) {
                // Neither is the default: Return mustn't answer which
                // account this is.
                Button(Self.freeLabel) { Task { await store.chooseFree() } }
                Button(Self.paidLabel) { store.choosePaid() }
                if store.isRunning {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Setting up a free Apple ID")
                }
            }
            .disabled(store.isRunning)
        }
    }

    private var paidForm: some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            Marks.signingCertificate.label(Self.formTitle)
                .font(AppFont.bodyMedium)
                .foregroundStyle(Palette.text)
            // Frozen while the review runs, so what it checks is what Set up sends.
            fileRow("Certificate (.p12)", path: store.form.p12Path) { choose(.p12) }
                .disabled(store.isRunning)
            note(Self.p12Note)
            Group {
                row("Password") {
                    SecureField("Password", text: $store.form.password)
                        .textFieldStyle(.roundedBorder)
                }
                fileRow("Provisioning profile", path: store.form.profilePath) { choose(.profile) }
            }
            .disabled(store.isRunning)
            note(Self.profileNote)
            HStack(spacing: Metrics.controlGap) {
                // Enabled while the review runs: it writes nothing, and
                // Cancel and Back stop it (and its CLI).
                if let onCancel {
                    Button("Cancel") { store.cancel(); onCancel() }
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button("Back") { store.back() }
                }
                Spacer()
                if store.isRunning {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Checking the signing files")
                }
                Button("Continue") { store.startReview() }
                    .defaultButton()
                    .disabled(!store.form.isReady || store.isRunning)
            }
        }
    }

    private func review(_ result: InitResultRecord) -> some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            Text(Self.reviewTitle)
                .font(AppFont.bodyMedium)
                .foregroundStyle(Palette.text)
            if store.replacing { note(Self.replaceNote(result)) }
            row("Team ID") { value(result.teamId ?? "Not stated") }
            row("Certificate") { value(result.certificate ?? "Not stated") }
            row("Profile") { value(result.profileName ?? "Not named") }
            row("Expires") { value(Self.expiryLine(result)) }
            row("Devices") { value(Self.devicesLine(result)) }
            udidRow(result.devices)
            // Whether the device on the cable is one of them, said here rather
            // than at its first install (2.4).
            ForEach(Self.connectedLines(result), id: \.self) { line in
                // The buttons line up with the words, past the mark, however
                // wide the mark is drawn (`lineWords`).
                VStack(alignment: .lineWords, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        (line.inProfile ? Symbols.ok : Symbols.attention).image(size: 11)
                            .foregroundStyle(line.inProfile ? Palette.success : Palette.warn)
                            .accessibilityHidden(true)
                        // Bounded, whole in its tooltip: in Settings' sheet
                        // there's no scroll view, and a device's name is
                        // whatever was typed on it.
                        prose(line.text)
                            .lineLimit(4)
                            .help(line.text)
                            .alignmentGuide(.lineWords) { $0[.leading] }
                    }
                    if Self.offersRegisterButtons(line, account: result.account) {
                        // Under the words.
                        registerButtons(udid: line.udid)
                    }
                }
            }
            warnings(result.notes)
            HStack(spacing: Metrics.controlGap) {
                // While the setup writes there is nothing to cancel or go back
                // to: it can't be stopped halfway, and the CLI undoes a failure.
                if let onCancel {
                    if store.isWriting {
                        Button(Self.settingUpLabel) {}
                            .disabled(true)
                    } else {
                        Button("Cancel") { store.cancel(); onCancel() }
                            .keyboardShortcut(.cancelAction)
                    }
                }
                Button("Back") { store.back() }
                    .disabled(store.isWriting)
                Spacer()
                if store.isRunning {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Setting up signing")
                }
                Button(Self.setUpLabel) { Task { await store.confirm() } }
                    .defaultButton()
                    .disabled(store.isRunning)
            }
        }
    }

    /// Under a connected device the profile doesn't list, on a paid
    /// account: Add Apple TV's two buttons, by its labels. Copy UDID copies
    /// that device's UDID, and Open developer.apple.com opens the page where
    /// the account registers it. Graft registers nothing. Bordered, not
    /// filled: Set up is the screen's main action.
    private func registerButtons(udid: String) -> some View {
        HStack(spacing: Metrics.controlGap) {
            Button(AddAppleTVSheet.copyUDIDLabel) { Self.copyUDID(udid, to: pasteboard) }
                .fixedSize()
            Button(AddAppleTVSheet.openPortalLabel) { openPortal(DeveloperPortal.url) }
                .fixedSize()
        }
    }

    /// The profile's devices, labeled as the rows above are: UDID, or UDIDs
    /// for more than one, beside the list, so a dim run of digits says
    /// what it is.
    @ViewBuilder
    private func udidRow(_ devices: [String]) -> some View {
        if !devices.isEmpty {
            HStack(alignment: .top, spacing: Metrics.cardPadding) {
                Text(Self.udidLabel(count: devices.count))
                    .font(AppFont.label).labelCaps()
                    .foregroundStyle(Palette.textDim)
                    .frame(width: 150, alignment: .leading)
                deviceList(devices)
            }
        }
    }

    /// Whether a line is one token with no spaces, as a UDID or a path is,
    /// rather than a sentence.
    static func isIdentifier(_ line: String) -> Bool {
        !line.isEmpty && !line.contains { $0.isWhitespace }
    }

    /// Sentences in the proportional font; UDIDs and paths stay monospace.
    static func noteFont(_ line: String) -> Font {
        isIdentifier(line) ? AppFont.monoSmall : AppFont.body
    }

    /// The label beside the profile's device list.
    static func udidLabel(count: Int) -> String { count == 1 ? "UDID" : "UDIDs" }

    /// One row per UDID, scrolling past a few: a profile can cover a hundred
    /// devices, and the sheet in Settings would otherwise push its buttons
    /// off the screen.
    @ViewBuilder
    private func deviceList(_ devices: [String]) -> some View {
        if !devices.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(devices, id: \.self) { udid in note(udid) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: devices.count > 6 ? 120 : nil)
            .fixedSize(horizontal: false, vertical: devices.count <= 6)
        }
    }

    /// The CLI's warnings: what to know although it worked (or would).
    @ViewBuilder
    private func warnings(_ notes: [String]) -> some View {
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.warningsTitle)
                    .font(AppFont.label).labelCaps()
                    .foregroundStyle(Palette.warn)
                ForEach(Array(notes.enumerated()), id: \.offset) { _, text in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Symbols.attention.image(size: 11)
                            .foregroundStyle(Palette.warn)
                            .accessibilityHidden(true)
                        note(text)
                    }
                }
            }
        }
    }

    private func done(_ result: InitResultRecord) -> some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Symbols.ok.image(size: 14)
                    .foregroundStyle(Palette.success)
                    .accessibilityHidden(true)
                Text(result.summary)
                    .font(AppFont.bodyMedium)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            warnings(result.notes)
            if !result.pinned.isEmpty { boundedNote(Self.pinnedLine(pinnedNames(result.pinned))) }
            if !result.sideloads.isEmpty { sideloads(result.sideloads) }
            if !result.steps.isEmpty {
                prose(Self.freeStepsIntro)
                ForEach(Array(result.steps.enumerated()), id: \.offset) { index, text in
                    FreeStepRow(number: index + 1, text: text)
                }
                appleTVSetup
            }
            HStack {
                Spacer()
                if finishing {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading your apps")
                }
                Button(onCancel == nil ? Self.finishLabel : Self.doneLabel, action: onFinished)
                    .defaultButton(Self.doneIsDefault(sideloadsLeft: sideloadsLeft(result)))
                    // Not while Switch all runs: it would close on a run
                    // that's still saying how each app went.
                    .disabled(finishing || switchingAll)
            }
        }
        // Asked once, naming the apps; Cancel changes nothing.
        .confirmationDialog(
            Self.switchAllTitle(confirmingSwitchAll?.count ?? 0),
            isPresented: $confirmingSwitchAll.isPresent(),
            titleVisibility: .visible,
            presenting: confirmingSwitchAll
        ) { apps in
            Button(Self.switchAllConfirm) { Task { await switchAll(apps) } }
            Button("Cancel", role: .cancel) {}
        } message: { apps in
            Text(Self.switchAllMessage(apps.map(\.shownName)))
        }
    }

    /// After the iPhone steps: where Apple TV setup is, and the button
    /// there. It waits while Done does: it closes this screen too.
    private var appleTVSetup: some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
            // Bounded, whole in its tooltip: in Settings' sheet there's no
            // scroll view, and the steps and lines above it already stack.
            prose(Self.appleTVSetupLine)
                .lineLimit(3)
                .help(Self.appleTVSetupLine)
            Spacer(minLength: 0)
            if let onOpenAppleTVSettings {
                Button(Self.appleTVSettingsLabel, action: onOpenAppleTVSettings)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(finishing || switchingAll)
            }
        }
    }

    /// The result's `pinned` apps by the names the sidebar shows, as the
    /// lines beside it name theirs: each app's display name, or the name
    /// given for one Graft doesn't list (`ConfigStore.shownName(of:)`).
    /// Without the apps (`config`), the names the result gave.
    private func pinnedNames(_ names: [String]) -> [String] {
        guard let config else { return names }
        return names.map(config.shownName(of:))
    }

    /// How many iPhone and iPad apps the result's Switch all would still
    /// switch, as config.yaml has them; none without the apps (`config`),
    /// which offers no Switch all.
    private func sideloadsLeft(_ result: InitResultRecord) -> Int {
        guard let config else { return 0 }
        return Self.sideloads(named: result.sideloads, in: config.apps).apps.count
    }

    /// The apps the switch to a free Apple ID left set to Sideload, as
    /// config.yaml has them: the iPhone and iPad apps, on one line with
    /// Switch all to LiveContainer, the failed switches under it in one
    /// banner, then the Apple TV apps, which stay Sideload. Without the apps
    /// (`config`), the names the result gave, on a line that's true of an
    /// Apple TV app too (`sideloadsByNameLine`).
    @ViewBuilder
    private func sideloads(_ names: [String]) -> some View {
        if let config {
            let left = Self.sideloads(named: names, in: config.apps)
            if !left.apps.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
                    boundedNote(Self.sideloadsLine(left.apps.map(\.shownName)))
                    Spacer(minLength: 0)
                    Button(Self.switchLabel(count: left.apps.count)) { confirmingSwitchAll = left.apps }
                        .buttonStyle(Self.switchAllStyle)
                        // One switch at a time: a second click sends nothing.
                        .disabled(switchingAll || left.apps.contains { config.switchingDelivery.contains($0.name) })
                        // And none while one of them builds, as on its page.
                        .paidOnly(left.apps.lazy.compactMap { config.deliverySwitchWait($0.name) }.first)
                }
            }
            // The failures, where the button is, in Edit App's words: one
            // banner, four lines at most and whole in its tooltip, so a
            // failure every app meets can't push Done out of the sheet.
            if let failure = Self.switchAllFailure(left.apps, failures: config.deliverySwitchFailures) {
                ErrorBanner(message: failure)
            }
            if !switchedAll.isEmpty { boundedNote(Self.switchedLine(switchedAll.map(config.shownName(of:)))) }
            if !left.appleTV.isEmpty { boundedNote(Self.appleTVSideloadsLine(left.appleTV.map(\.shownName))) }
        } else {
            boundedNote(Self.sideloadsByNameLine(names))
        }
    }

    /// Switch all to LiveContainer, once its question says Switch: each app
    /// in turn, through its page's switch (`ConfigStore.switchDelivery`). A
    /// failure stops only that app: the others switch, and stay switched.
    /// What switched is read back from config.yaml, not assumed.
    private func switchAll(_ apps: [AppRecord]) async {
        guard let config, !switchingAll else { return }
        switchingAll = true
        onSwitchingAll(true)
        defer {
            switchingAll = false
            onSwitchingAll(false)
        }
        for app in apps {
            await config.switchDelivery(of: app, to: .livecontainer)
        }
        for app in apps where !switchedAll.contains(app.name) {
            guard config.apps.first(where: { $0.name == app.name })?.delivery == .livecontainer else { continue }
            switchedAll.append(app.name)
        }
    }

    // MARK: Words

    static func devicesLine(_ result: InitResultRecord) -> String {
        let count = result.deviceCount ?? result.devices.count
        return count == 0 ? "None listed" : "Covers " + pluralized(count, "device")
    }

    /// One line per device connected during the review: whether this
    /// profile lists it, and for one it doesn't, how to make one that does.
    /// `udid` is the device's, for its Copy UDID.
    struct ConnectedLine: Hashable {
        let text: String
        let inProfile: Bool
        let udid: String
    }

    static func connectedLines(_ result: InitResultRecord) -> [ConnectedLine] {
        result.connectedNow.map { device in
            let name = device.name.flatMap { $0.isEmpty ? nil : $0 } ?? "The device connected to this Mac"
            return device.inProfile
                ? ConnectedLine(text: "\(name) is in this provisioning profile.", inProfile: true, udid: device.udid)
                : ConnectedLine(text: "\(name) isn't in this provisioning profile. " + notInProfileFix,
                                inProfile: false, udid: device.udid)
        }
    }

    /// Whether a connected device's line has Copy UDID and Open
    /// developer.apple.com under it: one the profile doesn't list, on a paid
    /// account, which registers its devices at developer.apple.com. A free
    /// Apple ID registers none there, so its screen has neither.
    static func offersRegisterButtons(_ line: ConnectedLine, account: AccountMode) -> Bool {
        !line.inProfile && account == .paid
    }

    /// Copy UDID, under a device the profile doesn't list: its UDID, alone,
    /// on `pasteboard`, and nothing else. Nil copies nothing.
    static func copyUDID(_ udid: String, to pasteboard: NSPasteboard?) {
        guard let pasteboard else { return }
        Pasteboard.copy(udid, to: pasteboard)
    }

    /// What to do about a connected device the profile doesn't list, from
    /// this screen: as pre-flight says it (`preflight.NOT_IN_PROFILE_HINT`),
    /// with Back in place of Settings' Replace certificate and profile….
    static let notInProfileFix = "Register the device at developer.apple.com › Devices, create a profile, "
        + "then click Back and choose it."

    static func expiryLine(_ result: InitResultRecord) -> String {
        guard let date = result.expiryDate else { return "Not stated" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    /// What a replace swaps, said before it runs.
    static func replaceNote(_ result: InitResultRecord) -> String {
        let moved = result.movedFromTeam.map { " It moves the account from team \($0)." } ?? ""
        return "This replaces the certificate and profile in use now, and the password in "
            + "your login keychain. Your apps, repos and settings stay." + moved
    }

    static func pinnedLine(_ apps: [String]) -> String {
        "Unchanged (set to LiveContainer): " + apps.joined(separator: ", ") + "."
    }

    /// The apps still set to Sideload, beside Switch all to LiveContainer,
    /// which says what to do about them.
    static func sideloadsLine(_ apps: [String]) -> String {
        "Still set to Sideload, which a free Apple ID can't build: "
            + apps.joined(separator: ", ") + "."
    }

    /// The apps still set to Sideload, by the names the result gave, when
    /// the apps aren't read (`config` nil): which are Apple TV apps isn't
    /// known, and a free Apple ID builds those through Xcode, so the line
    /// says only what's true of every one of them.
    static func sideloadsByNameLine(_ apps: [String]) -> String {
        "Still set to Sideload: " + apps.joined(separator: ", ") + "."
    }

    /// The Apple TV apps among them, which have no switch: LiveContainer
    /// runs on iPhone and iPad. A free Apple ID builds them through the
    /// person's own Xcode (spec §5.2's amendment).
    static func appleTVSideloadsLine(_ apps: [String]) -> String {
        "Apple TV apps build through Xcode once Settings › Apple TV is set up: "
            + apps.joined(separator: ", ") + "."
    }

    static let switchAllLabel = "Switch all to LiveContainer"
    /// Switch all's name with one app left to switch.
    static let switchOneLabel = "Switch to LiveContainer"
    /// Switch all's style while any app is still set to Sideload: the
    /// prominent one, the action the result is there for. Done is plain
    /// until none is left (`doneIsDefault`). A value, so a test can say
    /// which.
    static let switchAllStyle = FilledButtonStyle()

    /// Switch all's name for `count` apps still set to Sideload: Switch to
    /// LiveContainer for one, Switch all to LiveContainer for more.
    static func switchLabel(count: Int) -> String { count == 1 ? switchOneLabel : switchAllLabel }

    /// Whether Done is the default button, filled, which Return presses:
    /// not while `sideloadsLeft` apps are still set to Sideload, when Switch
    /// all is the prominent button.
    static func doneIsDefault(sideloadsLeft: Int) -> Bool { sideloadsLeft == 0 }
    static let switchAllConfirm = "Switch"

    static func switchAllTitle(_ count: Int) -> String {
        "Switch \(pluralized(count, "app")) to LiveContainer?"
    }

    /// The question's message: the apps it switches, by the names the
    /// sidebar shows.
    static func switchAllMessage(_ apps: [String]) -> String {
        apps.joined(separator: ", ")
    }

    static func switchedLine(_ apps: [String]) -> String {
        "Switched to LiveContainer: " + apps.joined(separator: ", ") + "."
    }

    /// Switch all's failures as one banner's text, or nil for none: Edit
    /// App's words for a failed save, once for each reason, naming every app
    /// that failed for it ("Couldn't save changes to Example+, Bravo: …"),
    /// in the order the line lists them. Keyed by the app's name in Graft,
    /// so two apps that show the same name are both named.
    static func switchAllFailure(
        _ apps: [AppRecord], failures: [String: ConfigStore.DeliverySwitchFailure]
    ) -> String? {
        var reasons: [String] = []
        var named: [String: [String]] = [:]
        for app in apps {
            guard let failure = failures[app.name] else { continue }
            if named[failure.reason] == nil { reasons.append(failure.reason) }
            named[failure.reason, default: []].append(app.shownName)
        }
        guard !reasons.isEmpty else { return nil }
        return reasons.map { "Couldn't save changes to \(named[$0, default: []].joined(separator: ", ")): \($0)" }
            .joined(separator: "\n")
    }

    /// The done screen's apps still set to Sideload: the iPhone and iPad
    /// apps Switch all to LiveContainer switches, and the Apple TV apps.
    struct Sideloads: Equatable {
        var apps: [AppRecord] = []
        var appleTV: [AppRecord] = []
    }

    /// Of the apps the result named, those config.yaml still has set to
    /// Sideload, in the result's order: one switched since, or removed from
    /// Graft, isn't listed.
    static func sideloads(named names: [String], in apps: [AppRecord]) -> Sideloads {
        var found = Sideloads()
        for name in names {
            guard let app = apps.first(where: { $0.name == name }), app.delivery == .sideload else { continue }
            if app.platform == .tvos { found.appleTV.append(app) } else { found.apps.append(app) }
        }
        return found
    }

    // MARK: Pieces

    private func choose(_ choice: Choice) {
        choosing = choice
        showingImporter = true
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(AppFont.title)
            .foregroundStyle(Palette.text)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func prose(_ text: String) -> some View {
        Text(text)
            .font(AppFont.body)
            .foregroundStyle(Palette.text)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Self.noteFont(text))
            .foregroundStyle(Palette.textDim)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// `note`, bounded, for a line as long as the list of apps it names:
    /// the sheet has no scroll view to take a long one, so it stops at three
    /// lines, and its tooltip has it whole.
    private func boundedNote(_ text: String) -> some View {
        note(text)
            .lineLimit(3)
            .truncationMode(.tail)
            .help(text)
    }

    private func value(_ text: String) -> some View {
        Text(text)
            .font(AppFont.mono)
            .foregroundStyle(Palette.text)
            .textSelection(.enabled)
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: Metrics.cardPadding) {
            Text(label)
                .font(AppFont.label).labelCaps()
                .foregroundStyle(Palette.textDim)
                .frame(width: 150, alignment: .leading)
            content()
        }
    }

    private func fileRow(_ label: String, path: String, choose: @escaping () -> Void) -> some View {
        row(label) {
            Text(path.isEmpty ? "None chosen" : path)
                .font(AppFont.monoSmall)
                .foregroundStyle(path.isEmpty ? Palette.textDim : Palette.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: Metrics.controlGap)
            Button("Choose…", action: choose)
                .controlSize(.small)
                .accessibilityLabel("Choose \(label)")
        }
    }
}

private extension HorizontalAlignment {
    /// A connected device's line on the review: where its words start, past
    /// its mark. The register buttons under it start there too. Anything
    /// else in the line's stack starts at its leading edge.
    enum LineWords: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[.leading] }
    }

    static let lineWords = HorizontalAlignment(LineWords.self)
}

/// One of a free Apple ID's device steps, with a link for each page it names:
/// the first-run screen's done screen, and Set Up LiveContainer's free
/// variant (`SetUpLiveContainerSheet`). Its `Link` is the one
/// `NoRealDefaultsTests.allowedLinks` counts in this file.
struct FreeStepRow: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).")
                .font(AppFont.bodyMedium)
                .foregroundStyle(Palette.textDim)
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(FreeSetupStep.links(in: text), id: \.self) { url in
                    Link(FreeSetupStep.linkLabel(for: url), destination: url)
                        .linkText()
                        .controlSize(.small)
                }
            }
        }
    }
}

/// Saying something to VoiceOver: SwiftUI's announcement on macOS 14 and
/// later, as before macOS 13 was supported, and AppKit's on macOS 13, which
/// has no `AccessibilityNotification`.
enum VoiceOverAnnouncement: Equatable {
    case swiftUI
    case appKit

    /// The one this Mac's macOS has.
    static var thisMac: VoiceOverAnnouncement {
        if #available(macOS 14, *) { return .swiftUI }
        return .appKit
    }

    func post(_ text: String) {
        switch self {
        case .swiftUI:
            if #available(macOS 14, *) { AccessibilityNotification.Announcement(text).post() }
        case .appKit:
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
            NSAccessibility.post(
                element: window, notification: .announcementRequested,
                userInfo: [.announcement: text]
            )
        }
    }
}
