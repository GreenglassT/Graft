import SwiftUI

/// Set up LiveContainer on one device, in one sheet (spec §5c, §7.9).
///
/// On a paid account, **Set up** runs the Mac's side in order
/// (`LiveContainerStore.runSetUp`): `--lc-install`, whose checks come first
/// (it reads the registered devices again when this device is new to them,
/// Plan E, before anything downloads), then `--lc-push-cert`. Each step's row
/// says where it is; a failure stops there and the sheet says what's left.
/// Install or update only and Copy certificate only, the device page's old
/// buttons, are here one step at a time, inside the Options disclosure with
/// the LiveContainers and the channel; Set up comes first.
///
/// Then the steps on the device, naming it. The .p12's password is the
/// person's: LiveContainer asks for it on the device, and Graft can't enter it
/// there. Checking "Certificate imported" removes the certificate from the device
/// (`--lc-clean --cert-only`, the path Remove certificate took):
/// LiveContainer's guest apps can read its Documents folder.
///
/// Where SideStore or AltStore is on the device, a paid account gets no Set
/// Up, as on the device's page: `--lc-install` won't install over them. Its
/// steps then start with importing the certificate from that store.
///
/// Before anything is pressed, the paid side says what would stop it: no App
/// Store Connect key (`needsKey`), which `--lc-install` makes LiveContainer's
/// profiles with, and Developer Mode (`developerMode`), which a development-
/// signed LiveContainer needs on iOS 16 and later to open at all.
///
/// On a free Apple ID there is no Set Up and no certificate of Graft's: the
/// CLI's own steps (`LCStatusRecord.freeSetupSteps`), with the SideStore and
/// iloader links the first-run screen shows (`FreeStepRow`), then the same
/// steps on the device. With LiveContainer already there, it says what it
/// found, and the one step left is importing the certificate (`freeSteps`).
///
/// While a run is going, Close waits (Stop is beside the run), so the
/// download, install and certificate never carry on with nothing on screen.
/// When a run ends, `onRunEnded` lets `ContentView` read the device list
/// again, so the app pane's bar sees what Set Up installed.
///
/// LiveContainer is never bundled: `--lc-install` downloads it, unmodified,
/// from its own GitHub releases.
///
/// `ContentView` presents it, for the device page's Set Up LiveContainer… and
/// for the app pane's "LiveContainer isn't on …" (`BuildTargetBar`).
struct SetUpLiveContainerSheet: View {
    let device: DeviceRecord
    @ObservedObject var store: LiveContainerStore
    /// `ContentView`'s, for whether an App Store Connect key is set
    /// (`needsKey`). Read when the sheet opens, if nothing has yet.
    @ObservedObject var settings: SettingsStore
    /// `ContentView`'s, for Developer Mode on this device (`--device-info`).
    @ObservedObject var deviceInfo: DeviceInfoStore
    /// `ConfigStore.account`. Nil (not known yet) disables nothing.
    let account: AccountMode?
    /// The button that opened the sheet: its verb is the sheet's title's
    /// and its own button's ("Install LiveContainer on iPad mini",
    /// Install), so the flow says one verb throughout.
    let verb: DeviceLiveContainerSection.SetUpButton
    /// A run started here ended, however it ended. `ContentView` reads the
    /// device list again (`--devices`).
    var onRunEnded: () -> Void = {}
    /// Open App Store Connect key settings, for a missing key: `ContentView`
    /// closes the sheet and shows Settings at that row. Nil offers no button.
    var onOpenSettings: (() -> Void)? = nil

    /// Whether the Options disclosure is open (spec §7.9): closed, so Set up
    /// is what the sheet leads with.
    @State private var optionsOpen: Bool
    @Environment(\.dismiss) private var dismiss

    /// Written out rather than left to the memberwise one, which the `@State
    /// private var`s make `private`. `optionsOpen` starts the disclosure
    /// open, for a test that reads what's inside it.
    init(
        device: DeviceRecord, store: LiveContainerStore, settings: SettingsStore,
        deviceInfo: DeviceInfoStore, account: AccountMode?, verb: DeviceLiveContainerSection.SetUpButton = .setUp,
        onRunEnded: @escaping () -> Void = {}, onOpenSettings: (() -> Void)? = nil,
        optionsOpen: Bool = false
    ) {
        self.device = device
        self.store = store
        self.settings = settings
        self.deviceInfo = deviceInfo
        self.account = account
        self.verb = verb
        self.onRunEnded = onRunEnded
        self.onOpenSettings = onOpenSettings
        _optionsOpen = State(initialValue: optionsOpen)
    }

    // MARK: Words

    /// The run's button opened by Set up LiveContainer…; one opened by
    /// Install or Update says that verb (`runLabel`).
    static let setUpLabel = "Set up"
    /// Set up's style: filled (`FilledButtonStyle`), and the sheet's default
    /// (Return) button, as every other sheet's main action is. A value, so a
    /// test can say which.
    static let setUpStyle = FilledButtonStyle()
    static let installLabel = "Install or update only"
    static let pushLabel = "Copy certificate only"
    static let tickLabel = "Certificate imported"
    static let optionsLabel = "Options"
    static let individualStepsLabel = "Individual steps:"
    static let closeLabel = "Close"
    static let freeIntro = "With your free Apple ID:"
    /// The free steps when the CLI sent none of its own (a CLI too old, or a
    /// device not read yet), the iOS 26 step included.
    static let freeFallback = [
        "Install LiveContainer with SideStore or iloader, using your free Apple ID.",
        "In LiveContainer, open Settings and tap Import Certificate from SideStore, so it can "
            + "sign the apps you import. iloader doesn't do this. On iOS 26 and later, apps "
            + "won't open until the certificate is imported.",
    ]
    /// LiveContainer says it of iOS 26 and every later one ("JITLess mode
    /// is required since iOS 26").
    static let iOS26Note = "On iOS 26 and later, apps won't open until the certificate is imported."
    /// The first device step where SideStore or AltStore installed LiveContainer.
    static let storeCertificateStep = "Settings › Import Certificate from SideStore (or the store "
        + "that installed LiveContainer), so it can sign the apps you import. " + iOS26Note
    static let closeWaits = "Wait for setup to finish, or click Stop. Closing the sheet leaves setup "
        + "running with no window."
    static let channelHelp = "The LiveContainer developers recommend nightly."

    /// "Install LiveContainer on iPad mini": the opening button's verb.
    static func title(name: String, verb: DeviceLiveContainerSection.SetUpButton = .setUp) -> String {
        "\(verb.verb) LiveContainer on \(name)"
    }

    /// The run's button: the opening button's verb, Install, Update or Set
    /// up.
    static func runLabel(_ verb: DeviceLiveContainerSection.SetUpButton) -> String { verb.verb }

    static func paidIntro(name: String) -> String {
        "Installs LiveContainer from GitHub, signed with your certificate so its apps stay signed in, "
            + "then copies the certificate to \(name)."
    }

    static func busyLine(name: String) -> String {
        "LiveContainer task running on \(name). This device's actions wait until it finishes."
    }

    static func altStoreNote(name: String) -> String {
        "SideStore or AltStore is on \(name), so Graft won't install LiveContainer there. "
            + "Install or update it with that store, then follow the steps below."
    }

    static func checklistTitle(name: String) -> String { "Then, in LiveContainer on \(name):" }

    static func tickNote(name: String) -> String {
        "Checking this removes it from \(name), where LiveContainer's apps could read it."
    }

    /// The tick's tooltip before a certificate of Graft's is on the device,
    /// naming the run's button by its word (`verb`).
    static func tickWaits(name: String, verb: DeviceLiveContainerSection.SetUpButton = .setUp) -> String {
        "No Graft certificate is on \(name). \(verb.verb) copies one to it."
    }

    /// The run button's tooltip, before anything stands in its way: its
    /// steps, the install one in its own word, update for Update.
    static func runHelp(name: String, verb: DeviceLiveContainerSection.SetUpButton = .setUp) -> String {
        "Check \(name), \(verb == .update ? "update" : "install") LiveContainer and copy the certificate, in that order"
    }

    /// The check's tooltip. The registered devices are read again only when
    /// the device is new to the saved list, and never when that list is
    /// pinned (`device_udids_pinned`), which the app can't see: so it says
    /// when, rather than promising it.
    static func checkHelp(name: String) -> String {
        "Before anything downloads, Graft checks that the .p12 password is in your keychain, "
            + "that \(name) is unlocked, that SideStore or AltStore isn't on it, and that your "
            + "developer account can provision it. If \(name) is new to the device list Graft "
            + "saved, and you haven't pinned that list, Graft reads it again from App Store "
            + "Connect first."
    }

    static func showsSetUp(account: AccountMode?) -> Bool { !account.isFree }

    static let needsKeyLine = "Add an App Store Connect key in Settings › Account and signing first."
    static let openSettingsLabel = SettingsRow.appStoreConnectKey.openLabel
    static let checkAgainLabel = "Check again"
    /// The channel picker's name, for VoiceOver: on screen it shows only
    /// "nightly" or "stable".
    static let channelLabel = "Release channel"

    /// Why Set Up and Install / Update can't start, or nil: settings that
    /// report no usable App Store Connect key (named, its .p8 on disk), on
    /// the paid side. `--lc-install` makes LiveContainer's profiles with it,
    /// and without one it could only refuse. Nil disables nothing: settings
    /// not read yet, or a CLI too old to report the key (`AccountMode`'s rule
    /// for an unknown, as `EditAppSheet.autoProfileLock` reads it). Nil too
    /// where SideStore or AltStore manages LiveContainer (`status`): Graft
    /// installs nothing there, key or not, and `altStoreNote` says why.
    static func needsKey(
        account: AccountMode?, settings: SettingsRecord?, status: LCStatusRecord? = nil
    ) -> String? {
        guard showsSetUp(account: account), status?.managedBy != .altstore,
              let settings, settings.reportsAppStoreConnect else { return nil }
        return settings.appStoreConnect?.isUsable == true ? nil : needsKeyLine
    }

    enum DeveloperMode: Equatable { case on, off, unknown }

    /// Developer Mode, as the sheet shows it, or nil where it isn't the sheet's
    /// to say. Graft signs LiveContainer with a development profile, so on
    /// iOS 16 and later it opens only with Developer Mode on (README's
    /// Delivery). Not on a free Apple ID (SideStore or iloader installs it),
    /// not where SideStore or AltStore manages it, and not before iOS 16,
    /// which has no Developer Mode. `reading` is `--device-info`'s.
    static func developerMode(
        account: AccountMode?, status: LCStatusRecord?, iosVersion: String, reading: Bool?
    ) -> DeveloperMode? {
        guard showsSetUp(account: account), status?.managedBy != .altstore else { return nil }
        if let major = Int(iosVersion.split(separator: ".").first ?? ""), major < 16 { return nil }
        switch reading {
        case true?: return .on
        case false?: return .off
        case nil: return .unknown
        }
    }

    /// What to do about it, while it's off or couldn't be read.
    static func developerModeNote(name: String) -> String {
        "LiveContainer from Graft needs Developer Mode on iOS 16 and later. On \(name): Settings › "
            + "Privacy & Security › Developer Mode, then confirm after it restarts. The switch appears "
            + "once LiveContainer is installed."
    }

    /// Which LiveContainers Set Up and Install / Update start with: the ones
    /// already on the device, by role, so an update updates each; else one,
    /// the primary. Side-by-side copies are for people who know they want
    /// them, and three used to be the default.
    static func defaultInstances(status: LCStatusRecord?) -> Set<Int> {
        let roles = ["primary": 1, "2": 2, "3": 3]
        let installed = Set((status?.instances ?? []).compactMap { roles[$0.role] })
        return installed.isEmpty ? [1] : installed
    }

    /// What VoiceOver reads for LiveContainer `n`'s checkbox, which shows
    /// only its number; its tooltip too.
    static func instanceLabel(_ n: Int) -> String {
        n == 1 ? "LiveContainer (the primary)" : "LiveContainer\(n)"
    }

    /// The free side's steps: the CLI's (`given`), or the fallback when it
    /// sent none. With LiveContainer on the device already, only the last,
    /// importing the certificate from SideStore.
    static func freeSteps(given: [String], status: LCStatusRecord?) -> [String] {
        let steps = given.isEmpty ? freeFallback : given
        guard status?.instances.isEmpty == false, let last = steps.last else { return steps }
        return [last]
    }

    /// "Graft found LiveContainer 3.8.14 on Example iPad.", for the free side,
    /// or nil when none is there. The primary's version, else the first's.
    static func foundLine(status: LCStatusRecord?, name: String) -> String? {
        guard let instances = status?.instances, !instances.isEmpty else { return nil }
        let shown = instances.first { $0.role == "primary" } ?? instances[0]
        return "Graft found LiveContainer \(shown.version) on \(name)."
    }

    /// Whether Set Up can start: the device was read, and isn't one where
    /// SideStore or AltStore keeps LiveContainer (`--lc-install` refuses it,
    /// so it isn't offered, as on the device's page). A resume puts the
    /// certificate on only, so it needs no LiveContainer ticked.
    ///
    /// `keyMissing` (`needsKey`) stops an install, not a resume: putting the
    /// certificate on uses no App Store Connect key.
    static func setUpEnabled(
        status: LCStatusRecord?, busy: Bool, instances: Set<Int>, resumes: Bool, keyMissing: Bool = false
    ) -> Bool {
        guard let status, status.reachable, status.managedBy != .altstore, !busy else { return false }
        if resumes { return true }
        return !keyMissing && !instances.isEmpty
    }

    /// Put certificate on device, alone, only where `--lc-push-cert` has
    /// somewhere to put it: the primary, Graft's to sign, with no store
    /// managing it.
    static func offersPushCert(status: LCStatusRecord?) -> Bool {
        guard let status, status.reachable, status.managedBy != .altstore else { return false }
        return status.hasPrimary
    }

    /// One step on the device.
    struct DeviceStep: Hashable {
        let text: String
        /// The step "Certificate imported" checks.
        var removesCertificate = false
    }

    /// The steps on the device. `kind` is "iPad", "iPhone", "iPod touch" or
    /// "device" (`BuildTarget.deviceKind`), for the Files app's "On My
    /// iPad". An iPod touch's is "On My iPod", as the Files app names it,
    /// and a "device" is "On My iPhone or iPad", as the Files app has no
    /// folder by that name. Where SideStore or AltStore manages
    /// LiveContainer (`managedBy`), the certificate comes from that store,
    /// not from Graft.
    static func deviceSteps(
        account: AccountMode?, kind: String, managedBy: LCStatusRecord.ManagedBy? = nil
    ) -> [DeviceStep] {
        let folder = ["device": "iPhone or iPad", "iPod touch": "iPod"][kind] ?? kind
        let rest = [
            DeviceStep(text: "Settings › JIT-Less Diagnose: \"keychain-access-groups correct\" "
                       + "should say Yes."),
            DeviceStep(text: "Import your apps from the Documents folder."),
            DeviceStep(text: "Long-press each app › Convert to Shared App."),
        ]
        if account.isFree { return rest }
        if managedBy == .altstore { return [DeviceStep(text: storeCertificateStep)] + rest }
        return [
            DeviceStep(
                text: "Settings › Import Certificate: choose AppleDevelopment.p12 (On My \(folder) › "
                    + "LiveContainer), then enter its password on the device. " + iOS26Note,
                removesCertificate: true
            ),
        ] + rest
    }

    static func stepTitle(_ step: LiveContainerStore.SetUp.Step, name: String) -> String {
        switch step {
        case .check: return "Check \(name) and your developer account"
        case .install: return "Install LiveContainer from its GitHub releases"
        case .pushCert: return "Copy the certificate to \(name)"
        }
    }

    /// One step's row. A failure's own words are in the run report under
    /// the rows, and in the row's tooltip.
    static func stepLine(
        _ step: LiveContainerStore.SetUp.Step, _ state: LiveContainerStore.SetUp.State, name: String
    ) -> String {
        let title = stepTitle(step, name: name)
        switch state {
        case .waiting: return title
        case .running: return title + "…"
        case .done: return title + ": done"
        case .failed: return title + ": failed"
        case .stopped: return title + ": stopped"
        case .notRun: return title + ": not run"
        }
    }

    /// What's left once Set Up ended short, and where running it again
    /// picks up; nil when it's all done or still running. It names no
    /// button: the run's is Install, Update or Set up.
    static func leftLine(_ setUp: LiveContainerStore.SetUp, name: String) -> String? {
        guard setUp.finished, !setUp.left.isEmpty else { return nil }
        let steps = setUp.left.map { step -> String in
            switch step {
            case .check: return "check \(name)"
            case .install: return "install LiveContainer"
            case .pushCert: return "copy the certificate to \(name)"
            }
        }
        let again = setUp.resumesAtCertificate
            ? "Running it again copies the certificate without reinstalling."
            : "Running it again starts from the check."
        return "Remaining: " + steps.joined(separator: ", ") + ". " + again
    }

    /// What VoiceOver hears as Set Up moves: each step as it starts, then
    /// how it ended. Nil when nothing is starting or ending.
    static func announcement(_ setUp: LiveContainerStore.SetUp, name: String) -> String? {
        if setUp.finished {
            return leftLine(setUp, name: name)
                ?? "Done: LiveContainer and the certificate are on \(name)."
        }
        guard let step = LiveContainerStore.SetUp.Step.allCases.first(where: {
            setUp.states[$0] == .running
        }) else { return nil }
        return stepLine(step, .running, name: name)
    }

    /// Whether the tick shows ticked: from the tick until its removal fails,
    /// and for good once the certificate is off.
    static func importTicked(ticked: Bool, certificatePushed: Bool, busy: Bool) -> Bool {
        ticked && (busy || !certificatePushed)
    }

    /// The checkbox's action. Checked, the certificate is removed from the
    /// device, and nothing else is. Unchecking does nothing: it isn't copied back.
    @MainActor
    static func tick(_ on: Bool, store: LiveContainerStore, udid: String) {
        if on { store.startRemoveCert(udid: udid) }
    }

    // MARK: Body

    private var status: LCStatusRecord? { store.status[device.udid] }
    private var kind: String { BuildTarget.deviceKind(model: device.model) }
    private var mine: LiveContainerStore.SetUp? {
        store.setUp?.udid == device.udid ? store.setUp : nil
    }
    private var resumes: Bool {
        store.resumesAtCertificate(udid: device.udid, instances: instances, channel: channel)
    }
    /// This device's choices, kept on the store for as long as Graft runs
    /// (`LiveContainerStore.setUpChoices`), so closing the sheet loses
    /// none: which LiveContainers an install puts on, once a checkbox is
    /// touched, and until then `defaultInstances`; from which channel, the
    /// choices the device page's Install / Update had; and whether
    /// "Certificate imported" was checked since the last push (what the
    /// checkbox shows is `importTicked`).
    private var choices: LiveContainerStore.SetUpChoices {
        store.setUpChoices[device.udid] ?? LiveContainerStore.SetUpChoices()
    }

    /// Change this device's choices.
    private func choose(_ change: (inout LiveContainerStore.SetUpChoices) -> Void) {
        var next = choices
        change(&next)
        store.setUpChoices[device.udid] = next
    }

    private var channel: String { choices.channel }
    private var instances: Set<Int> { choices.instances ?? Self.defaultInstances(status: status) }
    private var keyLine: String? {
        Self.needsKey(account: account, settings: settings.settings, status: status)
    }
    private var shownDeveloperMode: DeveloperMode? {
        Self.developerMode(account: account, status: status, iosVersion: device.iosVersion,
                           reading: deviceInfo.info[device.udid]?.developerMode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                    Text(Self.title(name: device.name, verb: verb))
                        .font(AppFont.title)
                        .foregroundStyle(Palette.text)
                        .accessibilityAddTraits(.isHeader)
                    deviceState
                    if Self.showsSetUp(account: account) { paidSide } else { freeSide }
                    Divider().background(Palette.line)
                    checklist
                }
                .padding(Metrics.paneGutter)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().background(Palette.line)
            HStack {
                Spacer()
                Button(Self.closeLabel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(store.isBusy)
                    .help(store.isBusy ? Self.closeWaits : "Close this sheet")
            }
            .padding(Metrics.paneGutter)
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 520, idealHeight: 680)
        .background(Palette.bg)
        // Esc and a click outside wait too, as Close does.
        .interactiveDismissDisabled(store.isBusy)
        .task(id: device.udid) {
            store.remember(device)
            // Concurrently: the settings read touches one file, the status
            // asks the device. Both only on the paid side, which uses them.
            async let read: Void = Self.readSettings(settings, account: account)
            await store.load(udid: device.udid)
            if shownDeveloperMode != nil { await deviceInfo.load(udid: device.udid) }
            await read
        }
        .onChange(of: store.isBusy) { busy in
            if !busy { onRunEnded() }
        }
        .onChange(of: mine) { setUp in
            if let setUp, let line = Self.announcement(setUp, name: device.name) {
                VoiceOverAnnouncement.thisMac.post(line)
            }
        }
    }

    /// `--settings`, for the key, unless something has read them already
    /// (Settings, Edit App) or this is the free side.
    static func readSettings(_ settings: SettingsStore, account: AccountMode?) async {
        guard showsSetUp(account: account), settings.settings == nil else { return }
        _ = try? await settings.loadSettings()
    }

    @ViewBuilder
    private var deviceState: some View {
        if let elsewhere = store.busyElsewhere(than: device.udid) {
            dim(Self.busyLine(name: store.name(of: elsewhere)))
        }
        if let error = store.loadErrors[device.udid] {
            ErrorBanner(message: error, fit: .inset, onDismiss: { store.loadErrors[device.udid] = nil })
        }
        if !store.hasLoaded.contains(device.udid) {
            dim("Checking \(device.name)…")
        } else if let status, !status.reachable {
            dim("Couldn't read \(device.name): \(status.error ?? "no answer")")
        } else if let status, status.managedBy == .altstore, !account.isFree {
            dim(Self.altStoreNote(name: device.name))
        }
    }

    /// Set up first, then what stops or explains it, the run's rows, and the
    /// Options disclosure (spec §7.9).
    private var paidSide: some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            dim(Self.paidIntro(name: device.name))
            HStack(spacing: Metrics.controlGap) {
                // The filled default: Return presses it, and only while it's
                // enabled, since a disabled button takes no shortcut.
                Button(Self.runLabel(verb)) {
                    choose { $0.ticked = false }
                    store.startSetUp(udid: device.udid, instances: instances, channel: channel)
                }
                .buttonStyle(Self.setUpStyle)
                .defaultButton()
                .disabled(!Self.setUpEnabled(status: status, busy: store.isBusy, instances: instances,
                                             resumes: resumes, keyMissing: keyLine != nil))
                .help(setUpHelp)
                Spacer(minLength: 0)
            }
            if let status {
                ForEach(DeviceLiveContainerSection.installNotes(for: status), id: \.self) { dim($0) }
            }
            if let keyLine { keyNote(keyLine) }
            if let shownDeveloperMode { developerModeBlock(shownDeveloperMode) }
            if let mine {
                ForEach(LiveContainerStore.SetUp.Step.allCases, id: \.self) { step in
                    stepRow(step, mine.states[step] ?? .waiting)
                }
                if let left = Self.leftLine(mine, name: device.name) {
                    Text(left)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let run = store.run(for: device.udid), run.action != .removeCert {
                LiveContainerRunReport(run: run, instances: status?.instances ?? [], onStop: { store.stop() })
            }
            options
        }
    }

    /// Which LiveContainers, the channel, and the one-step buttons.
    private var options: some View {
        DisclosureGroup(Self.optionsLabel, isExpanded: $optionsOpen) {
            VStack(alignment: .leading, spacing: Metrics.rowGap) {
                installChoices
                oneStepAtATime
            }
            .padding(.top, 4)
        }
        .foregroundStyle(Palette.textDim)
    }

    private var setUpHelp: String {
        if let status, status.managedBy == .altstore { return Self.altStoreNote(name: device.name) }
        if resumes {
            return "Copy the certificate to \(device.name): LiveContainer is already installed"
        }
        if let keyLine { return keyLine }
        return Self.runHelp(name: device.name, verb: verb)
    }

    /// No App Store Connect key: what to do, and the way there.
    private func keyNote(_ line: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
            Text(line)
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.warn)
                .fixedSize(horizontal: false, vertical: true)
            if let onOpenSettings {
                Button(Self.openSettingsLabel) { onOpenSettings() }
                    .controlSize(.small)
                    .fixedSize()
            }
            Spacer(minLength: 0)
        }
    }

    /// "Developer Mode: On" or "Off": the device's reading, said in words.
    static func developerModeLine(isOn: Bool) -> String {
        "Developer Mode: \(isOn ? "On" : "Off")"
    }

    /// Developer Mode on this device: on, off, or not read, with what to do
    /// while it isn't known to be on, and Check again for after the restart.
    private func developerModeBlock(_ state: DeveloperMode) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if state != .unknown {
                HStack(spacing: 6) {
                    (state == .on ? Symbols.ok : Symbols.attention).image(size: 11)
                        .foregroundStyle(state == .on ? Palette.success : Palette.warn)
                        // The line beside it says it in words.
                        .accessibilityHidden(true)
                    Text(Self.developerModeLine(isOn: state == .on))
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.text)
                }
            }
            if state != .on {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
                    dim(Self.developerModeNote(name: device.name))
                    Button(Self.checkAgainLabel) { Task { await deviceInfo.load(udid: device.udid) } }
                        .controlSize(.small)
                        .fixedSize()
                        .help("Read Developer Mode on \(device.name) again")
                    Spacer(minLength: 0)
                }
            }
        }
    }

    /// Which LiveContainers, and which channel: for Set up and Install or
    /// update only alike.
    private var installChoices: some View {
        HStack(spacing: Metrics.controlGap) {
            Text("LiveContainers:")
            ForEach([1, 2, 3], id: \.self) { n in
                Toggle("\(n)", isOn: Binding(
                    get: { instances.contains(n) },
                    set: { on in
                        var next = instances
                        if on { next.insert(n) } else { next.remove(n) }
                        choose { $0.instances = next }
                    }
                ))
                .controlFill()
                .toggleStyle(.checkbox)
                .help(Self.instanceLabel(n))
                .accessibilityLabel(Self.instanceLabel(n))
            }
            // Its title is hidden on screen and read by VoiceOver.
            Picker(Self.channelLabel, selection: Binding(
                get: { channel },
                set: { new in choose { $0.channel = new } }
            )) {
                Text("nightly").tag("nightly")
                Text("stable").tag("stable")
            }
            .controlText()
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .help(Self.channelHelp)
            Spacer(minLength: 0)
        }
        .disabled(store.isBusy || status?.managedBy == .altstore)
        .font(AppFont.monoSmall)
        .foregroundStyle(Palette.textDim)
    }

    private func stepRow(
        _ step: LiveContainerStore.SetUp.Step, _ state: LiveContainerStore.SetUp.State
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Group {
                switch state {
                case .running: ProgressView().controlSize(.small)
                case .done: Symbols.ok.image(size: 11).foregroundStyle(Palette.success)
                case .failed, .stopped: Symbols.failure.image(size: 11).foregroundStyle(Palette.danger)
                case .waiting, .notRun: Symbols.waiting.image(size: 11).foregroundStyle(Palette.textDim)
                }
            }
            // The words beside it say the same.
            .accessibilityHidden(true)
            Text(Self.stepLine(step, state, name: device.name))
                .font(AppFont.monoSmall)
                .foregroundStyle(state == .waiting || state == .notRun ? Palette.textDim : Palette.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .help(stepHelp(step, state))
    }

    private func stepHelp(_ step: LiveContainerStore.SetUp.Step, _ state: LiveContainerStore.SetUp.State) -> String {
        if case let .failed(message) = state { return message }
        return step == .check ? Self.checkHelp(name: device.name) : Self.stepTitle(step, name: device.name)
    }

    /// The device page's old buttons, for an update or a certificate alone.
    private var oneStepAtATime: some View {
        HStack(spacing: Metrics.controlGap) {
            Text(Self.individualStepsLabel)
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.textDim)
            Button {
                store.startInstall(udid: device.udid, instances: instances, channel: channel)
            } label: {
                Symbols.checkUpdates.label(Self.installLabel)
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(!Self.setUpEnabled(status: status, busy: store.isBusy, instances: instances,
                                         resumes: false, keyMissing: keyLine != nil))
            .help(keyLine ?? "Install LiveContainer, or update it, without the other steps")
            if Self.offersPushCert(status: status) {
                Button(Self.pushLabel) {
                    choose { $0.ticked = false }
                    store.startPushCert(udid: device.udid)
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(store.isBusy)
            }
            Spacer(minLength: 0)
        }
    }

    /// No refusal: what Graft found, or the way to install it, then the
    /// steps. They say what to do, and a paid-only line under them only
    /// told a new user what they can't have.
    private var freeSide: some View {
        let steps = Self.freeSteps(given: status?.freeSetupSteps ?? [], status: status)
        return VStack(alignment: .leading, spacing: Metrics.rowGap) {
            if let found = Self.foundLine(status: status, name: device.name) {
                Text(found)
                    .font(AppFont.bodyMedium)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(Self.freeIntro)
                    .font(AppFont.bodyMedium)
                    .foregroundStyle(Palette.text)
            }
            ForEach(Array(steps.enumerated()), id: \.offset) { index, text in
                FreeStepRow(number: index + 1, text: text)
            }
        }
    }

    private var checklist: some View {
        let freeCount = Self.freeSteps(given: status?.freeSetupSteps ?? [], status: status).count
        let first = account.isFree ? freeCount + 1 : 1
        let steps = Self.deviceSteps(account: account, kind: kind, managedBy: status?.managedBy)
        return VStack(alignment: .leading, spacing: Metrics.rowGap) {
            Text(Self.checklistTitle(name: device.name))
                .font(AppFont.bodyMedium)
                .foregroundStyle(Palette.text)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(first + index).")
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(Palette.textDim)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(step.text)
                            .font(AppFont.body)
                            .foregroundStyle(Palette.text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        if step.removesCertificate { importTick }
                    }
                }
            }
        }
    }

    private var importTick: some View {
        let pushed = status?.certificatePushed ?? false
        return VStack(alignment: .leading, spacing: 4) {
            Toggle(Self.tickLabel, isOn: Binding(
                get: { Self.importTicked(ticked: choices.ticked, certificatePushed: pushed, busy: store.isBusy) },
                set: { on in
                    choose { $0.ticked = on }
                    Self.tick(on, store: store, udid: device.udid)
                }
            ))
            .controlFill()
            .toggleStyle(.checkbox)
            .disabled(!pushed || store.isBusy)
            .help(pushed ? "" : Self.tickWaits(name: device.name, verb: verb))
            dim(Self.tickNote(name: device.name))
            if let run = store.run(for: device.udid), run.action == .removeCert {
                LiveContainerRunReport(run: run, instances: status?.instances ?? [], onStop: { store.stop() })
            }
        }
    }

    private func dim(_ text: String) -> some View {
        Text(text)
            .font(AppFont.monoSmall)
            .foregroundStyle(Palette.textDim)
            .fixedSize(horizontal: false, vertical: true)
    }
}
