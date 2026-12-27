import SwiftUI

/// Edit App (D§6.4, B): an app's options in five groups — General, Source,
/// Installation, Modifications and Export options — with nothing folded
/// away. What a row does is its tooltip; what stays on the sheet is a short
/// tag where a setting has no effect or is locked, a warning, or a problem
/// Save waits on.
struct EditAppSheet: View {
    static let generalHeader = "General"
    static let sourceHeader = "Source"
    static let installationHeader = "Installation"

    static let nameLabel = "Name"
    static let nameHelp = "Shown in the sidebar and under the app's icon on the device."

    static let appStoreVersionLabel = "App Store version"
    /// The field's placeholder: an empty field is the latest version.
    static let appStoreVersionPrompt = "Latest"
    static let appStoreVersionHelp = "The App Store version builds use, such as 21.16.2. Leave empty to use "
        + "the latest."

    /// An Apple TV app's version row: it never comes from the App Store, so
    /// it's named for the IPA, and its `preferred_version` is only the hold
    /// that chooses which of its IPAs builds use. Empty,
    /// `ipa_cache.find_in_cache` takes the highest version staged for the
    /// app's platform.
    static let ipaVersionLabel = "IPA version"
    static let ipaVersionPrompt = "Newest"
    static let ipaVersionHelp = "The IPA version builds use, such as 1.2.0. Leave empty to use the newest "
        + "version among this app's IPAs."

    /// The Source group's version row, by platform: its label, placeholder
    /// and tooltip.
    static func versionRow(_ platform: AppPlatform) -> (label: String, prompt: String, help: String) {
        platform == .tvos
            ? (ipaVersionLabel, ipaVersionPrompt, ipaVersionHelp)
            : (appStoreVersionLabel, appStoreVersionPrompt, appStoreVersionHelp)
    }

    static let deliveryLabel = "Delivery"
    /// Under Delivery on a free Apple ID, as on Add App (D§6.4, D§7.2).
    static let freeDeliveryTag = AddAppSheet.freeDeliveryReason

    static let keepBundleIdLabel = "Keep bundle ID"
    static let keepBundleIdHelp = "Keep the app's own bundle ID. Some apps tie sign-in to it. When off, the "
        + "bundle ID gets a .plus suffix and the Apple Watch app is removed."
    /// Under Keep bundle ID while it's off (a D§11 warning).
    static let keepBundleIdOff = "Changing the bundle ID can break sign-in in some apps."

    static let autoProfileLabel = "Create the provisioning profile automatically"
    static let openSettingsLabel = SettingsRow.appStoreConnectKey.openLabel
    static let removeAppLabel = "Remove app…"

    /// The question before Settings opens over changes not saved, with Save
    /// (the default) and Cancel, and no more words.
    static let saveFirstTitle = "Save changes before opening Settings?"
    /// Done's, after a save with warnings, over changes made since: the
    /// same buttons.
    static let saveBeforeClosingTitle = "Save changes before closing?"
    static let saveFirstSave = "Save"
    static let saveFirstCancel = "Cancel"

    /// Under the line of a problem Save waits on, when the Settings button
    /// was pressed over changes that can't be saved: the question would
    /// offer a Save that can't run, so it isn't asked.
    static let fixBeforeSettings = "Fix this or cancel your changes before opening Settings."
    /// The same, when Done was pressed after a save with warnings: the
    /// footer then has only Done, so the line asks to change the field
    /// back.
    static let fixBeforeClosing = "Fix this or change it back before closing."

    /// What a question before changes are dropped is about: the Settings
    /// button, or Done after a save with warnings. Either asks about the
    /// changes not saved: since the sheet opened, or since that save.
    enum SaveFirst: Equatable {
        case openingSettings, closing

        /// The question's words: `saveFirstTitle` or `saveBeforeClosingTitle`.
        var title: String {
            self == .openingSettings ? EditAppSheet.saveFirstTitle : EditAppSheet.saveBeforeClosingTitle
        }

        /// The line under a problem Save waits on, in place of the question:
        /// `fixBeforeSettings` or `fixBeforeClosing`.
        var fixFirst: String {
            self == .openingSettings ? EditAppSheet.fixBeforeSettings : EditAppSheet.fixBeforeClosing
        }
    }

    /// The form's tallest: past it, the form scrolls, so Save stays on a
    /// 13-inch screen whatever the groups hold (spec §6).
    static let formMaxHeight: CGFloat = 520

    let app: AppRecord
    @ObservedObject var store: ConfigStore
    /// `ContentView`'s, injected through the app pane: the LiveContainer
    /// picker lists what `--lc-status` found on the default device, and the
    /// device pane reads the same store, so a phone already checked there
    /// shows its answer here at once while this sheet re-reads it.
    @ObservedObject var liveContainer: LiveContainerStore
    /// `ContentView`'s polled store, for which phone is the default.
    @ObservedObject var devices: DevicesStore
    /// `ContentView`'s settings, for whether an App Store Connect key is set:
    /// "Create the provisioning profile automatically" needs one to turn on.
    @ObservedObject var settings: SettingsStore
    /// The staged IPA's version, for Version number's placeholder; nil when
    /// none is staged.
    let stagedVersion: String?
    /// The app's own icon (`ArtworkStore`), which the icon row shows while
    /// Graft has none of its own for it.
    let appIcon: NSImage?
    let onClose: () -> Void
    /// Open App Store Connect key settings, beside "Needs an App Store
    /// Connect key.": closes the sheet and opens the Settings page at that
    /// row. Nil draws no button. With changes not saved, the sheet asks
    /// first (`saveFirstTitle`): Save writes them as the sheet's own Save
    /// does, then this; Cancel leaves the sheet as it was.
    let onOpenSettings: (() -> Void)?
    /// After Remove app… removed the app, once the sheet has closed.
    let onRemoved: () -> Void

    /// The whole form, plus the baseline it will be diffed against. One list of
    /// fields for the bindings, for Save's enablement, and for the write.
    @State private var draft: AppOptionsDraft
    @State private var saving = false
    @State private var error: String?
    /// What the CLI warned about on a save that worked. The sheet stays open
    /// to show it, with Done in place of Cancel and Save; the draft's
    /// baseline is then what that save wrote (`AppOptionsDraft.afterSaving`).
    @State private var savedWarnings: [String] = []
    /// Held so the sheet can cancel the write if it goes away underneath it.
    @State private var saveTask: Task<Void, Never>?
    /// The app Remove app… is asking about, while its alert is up.
    @State private var confirmingRemove: AppRecord?
    @State private var removing = false
    /// The question up, the Settings button's or Done's (`SaveFirst`), or
    /// nil.
    @State private var savingFirst: SaveFirst?
    /// Where the form shows `FixBeforeLine`: under the problem Save waits
    /// on, after the Settings button or Done was pressed over it. Nil for
    /// nowhere; any change to the draft takes it away.
    @State private var blockedAt: AppOptionsDraft.ProblemPlace?
    /// The presses over a problem: each one scrolls the form to `blockedAt`,
    /// a second press over the same problem included, and the last one's
    /// line is the one shown.
    @State private var blockedPress = BlockedPress()
    /// The save running, or the one the sheet shows warnings from, was the
    /// question's Save: once it has worked, Settings opens (`onOpenSettings`)
    /// rather than the sheet only closing.
    @State private var settingsAfterSave = false

    /// - Parameter edit: an edit already made, for a test of what Save does
    ///   with it. A Toggle in a grouped Form has no control a test can click
    ///   reliably, and the draft-to-flags mapping is tested on its own
    ///   (`AppOptionsDraftTests`). The app passes nothing.
    init(
        app: AppRecord, store: ConfigStore, liveContainer: LiveContainerStore,
        devices: DevicesStore, settings: SettingsStore, stagedVersion: String? = nil,
        appIcon: NSImage? = nil, onClose: @escaping () -> Void,
        onOpenSettings: (() -> Void)? = nil, onRemoved: @escaping () -> Void = {},
        edit: AppOptionsDraft? = nil
    ) {
        self.app = app
        self._store = ObservedObject(wrappedValue: store)
        self.liveContainer = liveContainer
        self.devices = devices
        self.settings = settings
        self.stagedVersion = stagedVersion
        self.appIcon = appIcon
        self.onClose = onClose
        self.onOpenSettings = onOpenSettings
        self.onRemoved = onRemoved
        _draft = State(initialValue: edit ?? AppOptionsDraft(app: app))
    }

    private var defaultDevice: DeviceRecord? { Self.defaultDevice(in: devices.devices) }

    /// The default device the LiveContainer picker lists from: an iPhone or
    /// iPad, never the default Apple TV (2.6), which LiveContainer isn't for.
    static func defaultDevice(in devices: [DeviceRecord]) -> DeviceRecord? {
        devices.first { $0.isDefault && !$0.isAppleTV }
    }

    /// "Command name: photos", read-only under the title: what `graft`
    /// takes for the app, which Edit App can't change (D§6.4).
    static func commandNameLine(_ app: AppRecord) -> String { AddAppSheet.NameFields.commandLine(app.name) }

    /// Whether the LiveContainer picker is on the sheet: for an app being
    /// delivered into LiveContainer, by a CLI that reports the pin (C-LCPIN).
    /// An older CLI reports neither the pin nor the flag that sets it, so a
    /// picker there would show "Automatic" over a hand-written pin and send a
    /// flag the CLI refuses.
    static func offersLCPin(app: AppRecord, delivery: DeliveryMode) -> Bool {
        app.platform != .tvos && app.reportsLCPin && delivery == .livecontainer
    }

    /// Whether the App Store region row is on the sheet: for a CLI that
    /// reports the region (`reportsStoreCountry`), and never for an Apple TV
    /// app, which Graft never looks up, downloads or updates from the App
    /// Store (2.6 hands-on F4). Left off the sheet rather than locked, as the
    /// LiveContainer picker is for one: a picker with nothing to choose. A
    /// `store_country` already in config.yaml stays there.
    static func offersStoreCountry(_ app: AppRecord) -> Bool {
        app.platform != .tvos && app.reportsStoreCountry
    }

    /// Whether "Create the provisioning profile automatically" is on the
    /// sheet: only a Sideload build uses a profile (D§6.4's Edit App B
    /// decision). A saved `auto_profile` stays as it is while the app is in
    /// LiveContainer, and takes effect if it goes back to Sideload.
    static func offersAutoProfile(_ delivery: DeliveryMode) -> Bool { delivery == .sideload }

    /// One entry in the LiveContainer picker.
    struct LCPinChoice: Hashable {
        let pin: AppOptionsDraft.LCPin
        let label: String
    }

    /// The picker's entries: Automatic, each LiveContainer on the default
    /// device, and the current pin when it names none of them.
    ///
    /// The current pin is matched the way the CLI matches it
    /// (`pinnedInstance`). The matching instance then carries the pin's own
    /// spelling as its tag, so the picker shows it selected rather than
    /// showing nothing; a pin that matches nothing — another phone's, or one
    /// deleted since — stays listed, because dropping it would silently
    /// re-point the app at Automatic on the next save.
    ///
    /// - Parameter instances: what the default device answered, or nil when
    ///   it has not — no default device, its status not read, or a phone
    ///   that could not be read. Only an answer can say a pin is "not on" the
    ///   phone; without one the pin is listed by itself.
    static func lcPinChoices(
        instances: [LCInstanceRecord]?, current: String?, deviceName: String?
    ) -> [LCPinChoice] {
        let listed = instances ?? []
        let pinned = current.flatMap { pinnedInstance($0, in: listed) }
        var choices = [LCPinChoice(pin: .automatic, label: "Automatic")]
        for instance in listed {
            let isPinned = pinned == instance
            // The name alone fits the sheet's popup; the bundle ID joins it
            // only when the name is not enough — two primaries from two
            // Apple IDs are both "LiveContainer", which is the very case a
            // pin exists to settle.
            let shared = listed.filter { $0.displayName == instance.displayName }.count > 1
            let label = shared && instance.displayName != instance.bundleId
                ? "\(instance.displayName) — \(instance.bundleId)"
                : instance.displayName
            choices.append(LCPinChoice(
                pin: .bundleId(isPinned ? (current ?? instance.bundleId) : instance.bundleId),
                label: label
            ))
        }
        if let current, pinned == nil {
            let label = instances == nil
                ? current
                : deviceName.map { "\(current) (not on \($0))" } ?? current
            choices.append(LCPinChoice(pin: .bundleId(current), label: label))
        }
        return choices
    }

    /// The LiveContainer a pin names, matched exactly as the CLI's
    /// `lc_discovery._pinned` matches it, or nil where the CLI would refuse
    /// the pin.
    ///
    /// Ignoring case; an exact match first — the one spelled as pinned, if
    /// two differ only in case — and only failing that, the one id the pin is
    /// a dotted prefix of. Counting exact and prefix matches together found
    /// two for `com.kdt.livecontainer` beside
    /// `com.kdt.livecontainer.ABCDE12345`, and the picker listed the pin a
    /// second time as "(not on …)", with the same tag as the row it was
    /// installed as. A pin outside the LiveContainer family matches nothing:
    /// the CLI refuses it before looking.
    static func pinnedInstance(_ pin: String, in instances: [LCInstanceRecord]) -> LCInstanceRecord? {
        let want = pin.lowercased()
        guard want.hasPrefix(liveContainerFamily) else { return nil }
        let exact = instances.filter { $0.bundleId.lowercased() == want }
        if !exact.isEmpty {
            return exact.first { $0.bundleId == pin } ?? exact[0]
        }
        let prefixed = instances.filter { $0.bundleId.lowercased().hasPrefix(want + ".") }
        return prefixed.count == 1 ? prefixed[0] : nil
    }

    /// Every LiveContainer bundle ID starts with this, in any case
    /// (`lc_discovery.FAMILY_PREFIX`), and the bare one is a primary
    /// (`lc_instance.LC_ORIGINAL_ID`).
    private static let liveContainerFamily = "com.kdt.livecontainer"

    /// The instances a status lists, or nil when there is no list to trust:
    /// nothing read, or a phone that did not answer.
    static func instances(from status: LCStatusRecord?) -> [LCInstanceRecord]? {
        guard let status, status.reachable else { return nil }
        return status.instances
    }

    /// The phone the picker's list is read from, or nil when there is nothing
    /// to read: no picker, or no default device connected.
    ///
    /// The sheet's `.task` is keyed on this, so it runs again whenever the
    /// answer changes. Keyed on whether the picker shows, it ran once as the
    /// sheet opened — and with the phone not plugged in, returned and never
    /// ran again.
    static func lcPinLoadTarget(app: AppRecord, delivery: DeliveryMode, defaultUDID: String?) -> String? {
        offersLCPin(app: app, delivery: delivery) ? defaultUDID : nil
    }

    static let lcPinLabel = "LiveContainer"
    static let lcPinHelp = "Automatic uses the device's only LiveContainer, or its primary one. Choose one "
        + "to deliver into another."
    static let twoPrimaries = "Two primary LiveContainers. Choose one."
    static let connectDefaultDevice = "Connect the default device to choose one of its LiveContainers."

    /// The line under the LiveContainer picker, only when it matters
    /// (D§6.4), or nil: no default device connected to list LiveContainers
    /// from, or two primaries with the picker at Automatic, which the CLI
    /// won't choose between (`lc_discovery._unpinned`) unless one is the
    /// configured team's.
    static func lcPinLine(
        deviceName: String?, instances: [LCInstanceRecord]?, pin: AppOptionsDraft.LCPin, team: String? = nil
    ) -> String? {
        guard deviceName != nil else { return connectDefaultDevice }
        guard pin == .automatic, let instances else { return nil }
        let primaries = instances
            .filter { $0.role == "primary" || $0.bundleId.lowercased() == liveContainerFamily }
            .map { $0.bundleId.lowercased() }
        if let team, primaries.contains("\(liveContainerFamily).\(team.lowercased())") { return nil }
        return primaries.count > 1 ? twoPrimaries : nil
    }

    /// The line under the auto-provisioning toggle when there is no key to
    /// make a profile with, beside Open App Store Connect key settings.
    static let autoProfileNeedsKey = "Needs an App Store Connect key."

    /// Whether the Delivery row says Sideload needs a paid account: on a
    /// free Apple ID, for an iPhone or iPad app. An Apple TV app's Sideload
    /// is its only delivery, locked as on a paid account, and on a free
    /// Apple ID it installs through the person's own Xcode (spec §5.1).
    static func showsFreeDeliveryTag(account: AccountMode?, platform: AppPlatform) -> Bool {
        account.isFree && platform != .tvos
    }

    /// Why the Delivery picker is locked, or nil: an Apple TV app is
    /// Sideload only (2.6); a free account can't sideload.
    static func deliveryLock(app: AppRecord, account: AccountMode?) -> String? {
        if app.platform == .tvos { return AdvancedOptionsSection.tvosReason }
        return deliveryLocked(original: app.delivery, account: account) ? PaidOnly.sideload : nil
    }

    /// What Save sends for `app` with only Delivery changed to `delivery`:
    /// the draft the picker makes, with the edits a switch takes back
    /// (`revertEditsHiddenByDelivery`, as `.onChange(of:)` below does), or
    /// nil where the sheet couldn't send it: the picker locked
    /// (`deliveryLock`), `delivery` already the app's, or a draft Save
    /// waits on. A line's Switch to LiveContainer or Switch to Sideload
    /// sends exactly this (`ConfigStore.switchDelivery`), so a switch in one
    /// click is the sheet's change, with the sheet's checks.
    ///
    /// Nothing else on the sheet asks for an answer before that Save: the
    /// LiveContainer picker that a switch to LiveContainer shows starts at
    /// the app's saved pin, and the profile switch a switch to Sideload
    /// shows is optional.
    static func deliverySwitch(_ app: AppRecord, to delivery: DeliveryMode, account: AccountMode?) -> AppOptionsDraft? {
        guard deliveryLock(app: app, account: account) == nil else { return nil }
        var draft = AppOptionsDraft(app: app)
        draft.edited.delivery = delivery
        draft.revertEditsHiddenByDelivery(lcPinShown: offersLCPin(app: app, delivery: delivery))
        guard draft.hasChanges, draft.problem == nil else { return nil }
        return draft
    }

    /// Why "Create the provisioning profile automatically" can't be changed,
    /// or nil when it can (C-AUTOPROFILE). The toggle is on the sheet only
    /// for Sideload (`offersAutoProfile`).
    ///
    /// A free Apple ID has no profile to make, and says why for the app's
    /// `platform`: LiveContainer signs an iPhone app, and Xcode makes an
    /// Apple TV app's profile (`PaidOnly.autoProfile(_:)`). A paid one needs
    /// a usable App Store Connect key to turn it *on* — `settings`'
    /// `app_store_connect`, with its .p8 on disk — but can always turn it
    /// off, which is the way out of an app that doesn't build without one.
    /// Nil disables nothing: an account not known, settings not read, or a
    /// CLI too old to report the key (`AccountMode`'s rule).
    static func autoProfileLock(account: AccountMode?, settings: SettingsRecord?, current: Bool,
                                platform: AppPlatform = .ios) -> String? {
        if account.isFree { return PaidOnly.autoProfile(platform) }
        guard !current, let settings, settings.reportsAppStoreConnect else { return nil }
        return settings.appStoreConnect?.isUsable == true ? nil : autoProfileNeedsKey
    }

    private var autoProfileLock: String? {
        Self.autoProfileLock(account: store.account, settings: settings.settings,
                             current: draft.original.autoProfile, platform: app.platform)
    }

    /// The default device's LiveContainers, or nil until it has answered.
    private var defaultInstances: [LCInstanceRecord]? {
        Self.instances(from: defaultDevice.flatMap { liveContainer.status[$0.udid] })
    }

    static let storeLabel = "App Store region"
    static let storeUnset = "Not set (this Mac's region's store, then the US)"
    static let storeHelp = "The App Store region used for this app's update check and icon. "
        + "Add App's Search sets it to the region searched."

    /// The region picker's choices: every storefront (`Storefronts`), by
    /// name, and "not set" first only for an app that has no region.
    static func storeChoices(current: String?) -> [String?] {
        (current == nil ? [nil] : []) + Storefronts.byName.map { Optional($0) }
    }

    /// The sheet's title, by the name the sidebar shows.
    static func title(for app: AppRecord) -> String { "Edit \(app.shownName)" }

    /// One of the CLI's warning lines, closed as a sentence.
    static func warningLine(_ warning: String) -> String {
        CLIFailure.sentence(warning)
    }

    /// A save that failed after the sheet closed, on the app's error channel.
    static func saveFailed(_ app: AppRecord, _ why: String) -> String {
        "Couldn't save changes to \(app.shownName): \(why)"
    }

    /// A removal that failed, in the sheet's banner, titled as the sidebar's
    /// alert titles it.
    static func removeFailed(_ app: AppRecord, _ why: String) -> String {
        "\(SidebarView.removeFailedTitle(for: app)): \(why)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(for: app))
                    .font(AppFont.bodyMedium)
                    .foregroundStyle(Palette.text)
                Text(app.bundleId)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                Text(Self.commandNameLine(app))
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .textSelection(.enabled)
            }

            Divider().background(Palette.line)

            Form {
                Section(Self.generalHeader) {
                    TextField(text: $draft.edited.displayName, prompt: Text(app.name)) {
                        Text(Self.nameLabel)
                    }
                    .accessibilityLabel(Self.nameLabel)
                    .help(Self.nameHelp)
                    // Only for a CLI that reports the advanced options: an
                    // older one has no flags to send for them.
                    if app.reportsAdvancedOptions {
                        GeneralOptionRows(draft: $draft, app: app, stagedVersion: stagedVersion, appIcon: appIcon,
                                          blockedAt: blockedAt)
                    }
                }
                Section(Self.sourceHeader) { sourceRows }
                Section(Self.installationHeader) { installationRows }
                AdvancedOptionsSection(draft: $draft, app: app, blockedAt: blockedAt)
            }
            .formStyle(.grouped)
            // The sheet's own background around the groups, as the app's
            // lists have it: the grouped style's backdrop is a grey slab on
            // the sheet's navy.
            .scrollContentBackground(.hidden)
            .frame(maxHeight: Self.formMaxHeight)
            // Each press over a problem scrolls its line into view
            // (`FixBeforeLine`).
            .environment(\.blockedPress, blockedPress)

            if let error {
                // No dismiss control on purpose: the next Save clears it, and
                // there is nothing else the user could do with the X.
                ErrorBanner(message: error)
            }

            if !savedWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.savedWithWarnings)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                    ForEach(savedWarnings, id: \.self) { warning in
                        Text(Self.warningLine(warning))
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.warn)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            footer
        }
        .padding(20)
        .frame(width: 460)
        .background(Palette.bg)
        // The sheet can still be torn down without Cancel — the app selection
        // changes, or the window closes. Cancel the Task so its result can't
        // be written into @State that no longer exists.
        .onDisappear { saveTask?.cancel() }
        // Re-read each time the picker appears rather than once per session:
        // installing LiveContainer2 on the device page and coming straight
        // here is the way someone arrives wanting to pin it. The store keeps
        // its last answer on screen while this runs. Read again whenever the
        // default device changes too — connected with the sheet open, or
        // another phone made the default (`lcPinLoadTarget`).
        .task(id: Self.lcPinLoadTarget(
            app: app, delivery: draft.edited.delivery, defaultUDID: defaultDevice?.udid
        )) {
            guard let udid = Self.lcPinLoadTarget(
                app: app, delivery: draft.edited.delivery, defaultUDID: defaultDevice?.udid
            ), !liveContainer.loading.contains(udid) else { return }
            await liveContainer.load(udid: udid)
        }
        // Whether a key is set comes from Settings' read, which may not have
        // run this session; once is enough, since Settings re-reads it.
        .task {
            if settings.settings == nil { _ = try? await settings.loadSettings() }
        }
        // A delivery switch hides or locks controls: Sideload hides the
        // LiveContainer picker, and LiveContainer hides "Create the
        // provisioning profile automatically" and locks Minimum iOS and
        // Files. An edit made to any of them before the switch must not ride
        // along on the save unseen.
        .onChange(of: draft.edited.delivery) { delivery in
            draft.revertEditsHiddenByDelivery(
                lcPinShown: Self.offersLCPin(app: app, delivery: delivery)
            )
        }
        // Keep bundle ID off locks Remove the Apple Watch app on: an edit
        // made to it before must not ride along on the save unseen.
        .onChange(of: draft.edited.keepBundleId) { _ in draft.revertEditsLockedByBundleId() }
        // `FixBeforeLine` is about the draft as it was: a change, the fix
        // included, takes it away.
        .onChange(of: draft) { _ in blockedAt = nil }
        // The sidebar's alert, and its removal (D§7.1).
        .removeAppConfirmation(presenting: $confirmingRemove) { app in
            // Not held in `saveTask`: the sheet goes away as the app does,
            // and canceling would stop the CLI mid-write.
            Task { await remove(app) }
        }
    }

    // MARK: - Source

    @ViewBuilder private var sourceRows: some View {
        // "latest" is the placeholder, Latest (Newest for an Apple TV app);
        // a held app shows its version.
        let row = Self.versionRow(app.platform)
        TextField(text: $draft.edited.appStoreVersion, prompt: Text(row.prompt)) {
            Text(row.label)
        }
        .accessibilityLabel(row.label)
        .help(row.help)
        if Self.offersStoreCountry(app) {
            Picker(Self.storeLabel, selection: $draft.edited.storeCountry) {
                ForEach(Self.storeChoices(current: app.storeCountry), id: \.self) { code in
                    Text(code.map(Storefronts.label) ?? Self.storeUnset).tag(code)
                }
            }
            .controlText()
            .help(Self.storeHelp)
        }
    }

    // MARK: - Installation

    @ViewBuilder private var installationRows: some View {
        // `displayName`, matching `AddAppSheet`'s picker: the selection is
        // bound to the enum and the tag is the enum, so what
        // `AppOptionsDraft` diffs and what `--set-app-options` receives are
        // the CLI's values.
        Picker(selection: $draft.edited.delivery) {
            ForEach(DeliveryMode.allCases, id: \.self) { mode in
                Text(mode.displayName).tag(mode)
            }
        } label: {
            Text(Self.deliveryLabel)
            // On a free Apple ID, whatever the app's delivery. Warn-colored
            // while the draft is still Sideload: that is an app no build
            // will accept, and this picker is how it gets out of that state.
            if Self.showsFreeDeliveryTag(account: store.account, platform: app.platform) {
                line(Self.freeDeliveryTag, warn: draft.edited.delivery == .sideload)
            }
        }
        .controlText()
        // An Apple TV app is Sideload only (2.6); a free account can't sideload.
        .paidOnly(Self.deliveryLock(app: app, account: store.account))
        if Self.offersLCPin(app: app, delivery: draft.edited.delivery) {
            let lcLine = Self.lcPinLine(
                deviceName: defaultDevice?.name, instances: defaultInstances, pin: draft.edited.lcPin,
                team: settings.settings?.signingTeamId
            )
            Picker(selection: $draft.edited.lcPin) {
                ForEach(Self.lcPinChoices(
                    instances: defaultInstances, current: app.lcBundleId, deviceName: defaultDevice?.name
                ), id: \.self) { choice in
                    Text(choice.label).tag(choice.pin)
                }
            } label: {
                Text(Self.lcPinLabel)
                if let lcLine { line(lcLine, warn: lcLine == Self.twoPrimaries) }
            }
            .controlText()
            .help(Self.lcPinHelp)
        }
        Toggle(isOn: $draft.edited.keepBundleId) {
            Text(Self.keepBundleIdLabel)
            if !draft.edited.keepBundleId { line(Self.keepBundleIdOff, warn: true) }
        }
        .controlFill()
        .accessibilityLabel(Self.keepBundleIdLabel)
        .help(Self.keepBundleIdHelp)
        if Self.offersAutoProfile(draft.edited.delivery) {
            Toggle(Self.autoProfileLabel, isOn: $draft.edited.autoProfile)
                .controlFill()
                .accessibilityLabel(Self.autoProfileLabel)
                .paidOnly(autoProfileLock)
            // Its own row: inside the locked toggle, the Settings button
            // would be locked with it.
            if autoProfileLock == Self.autoProfileNeedsKey {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
                    line(Self.autoProfileNeedsKey)
                    Spacer(minLength: 0)
                    if onOpenSettings != nil {
                        Button(Self.openSettingsLabel) { openSettings() }
                            .controlSize(.small)
                            .fixedSize()
                            // As Cancel waits: the draft is being written, or
                            // the app removed.
                            .disabled(saving || removing)
                    }
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            if savedWarnings.isEmpty {
                // Removing gets a place of its own here, beside the
                // sidebar's right-click (D§6.4). A build of the app would
                // install minutes after the app is gone, so it waits, as the
                // sidebar's does.
                Button(Self.removeAppLabel) { confirmingRemove = app }
                    .disabled(saving || removing)
                    .paidOnly(store.buildingApp == app.name ? SidebarView.removeWhileBuilding : nil)
                Spacer()
                // Disabled during the write — this also disables the Escape
                // binding attached to it. A Cancel mid-write dismissed the
                // sheet while `--set-app-options` was still rewriting
                // config.yaml, and said nothing happened. There is no "undo
                // the write" to offer here; the honest behavior is to wait
                // for the CLI to answer.
                Button("Cancel") { onClose() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(saving || removing)
                Button("Save") { startSave() }
                    .defaultButton()
                    // And while a row has a problem the CLI would
                    // refuse: its line says which.
                    .disabled(saving || removing || !draft.hasChanges || draft.problem != nil)
            } else {
                Spacer()
                // The change is on disk; all that is left is to read why
                // it may not do what was asked. Then on to Settings, when
                // the question's Save is what saved it. A change made since
                // is asked about first (`done`).
                Button(Self.doneLabel) { done() }
                    .defaultButton()
                    // While its question's Save writes, as Save waits.
                    .disabled(saving)
            }
        }
        // On the footer, which is always drawn, rather than on the
        // button's row in the Form.
        .alert(savingFirst?.title ?? "", isPresented: Binding(
            get: { savingFirst != nil },
            set: { if !$0 { savingFirst = nil } }
        ), presenting: savingFirst) { reason in
            // The Settings button's Save opens Settings once it has saved;
            // Done's goes where the save before it was going.
            Button(Self.saveFirstSave) {
                startSave(thenOpenSettings: reason == .openingSettings || settingsAfterSave)
            }
            .defaultButton()
            Button(Self.saveFirstCancel, role: .cancel) {}
        }
    }

    /// The Settings button: straight to Settings, or, with changes not
    /// saved, the question first (`askFirst`). Never drops the draft
    /// unasked. After a save with warnings, only a change made since is
    /// one not saved.
    private func openSettings() {
        guard let onOpenSettings else { return }
        if draft.hasChanges {
            askFirst(.openingSettings)
        } else {
            onOpenSettings()
        }
    }

    /// Done, after a save with warnings: on (`closeAfterSave`), or, with a
    /// change made since that save, the question first (`askFirst`). Never
    /// drops the change unasked.
    private func done() {
        if draft.hasChanges {
            askFirst(.closing)
        } else {
            closeAfterSave()
        }
    }

    /// Changes not saved, before `reason` would drop them: the question.
    /// Changes Save waits on can't be saved, so for them it asks nothing:
    /// the sheet stays, and the problem's line says to fix it or cancel
    /// (`SaveFirst.fixFirst`, `FixBeforeLine`).
    private func askFirst(_ reason: SaveFirst) {
        if let blocking = draft.blockingProblem {
            blockedAt = blocking.place
            blockedPress = BlockedPress(count: blockedPress.count + 1, line: reason.fixFirst)
        } else {
            savingFirst = reason
        }
    }

    /// The sheet's work is saved: close it, or open Settings when the
    /// question's Save saved it.
    private func closeAfterSave() {
        if settingsAfterSave, let onOpenSettings {
            onOpenSettings()
        } else {
            onClose()
        }
    }

    /// A line under a row's label: a reason, a warning or a problem.
    private func line(_ text: String, warn: Bool = false) -> some View {
        Text(text)
            .font(AppFont.monoSmall)
            .foregroundStyle(warn ? Palette.warn : Palette.textDim)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Above the CLI's warnings after a save that worked.
    static let savedWithWarnings = "Saved with warnings:"
    static let doneLabel = "Done"

    /// Whether the delivery picker is disabled: on a free Apple ID, for an app
    /// that is already LiveContainer, since Sideload is the only other choice
    /// and the CLI refuses it.
    ///
    /// A *sideload* app in a free config keeps the picker live. It is the way
    /// out — no build of it will run until it is LiveContainer — and choosing
    /// Sideload there is no change, so nothing refused can be sent.
    static func deliveryLocked(original: DeliveryMode, account: AccountMode?) -> Bool {
        account.isFree && original == .livecontainer
    }

    /// Save, or a question's Save (`thenOpenSettings` for the Settings
    /// button's, or Done's after the Settings button's), which writes the
    /// same: a draft with a problem saves neither way, and its line says
    /// why. (The question isn't asked over a problem.)
    private func startSave(thenOpenSettings: Bool = false) {
        guard !saving, draft.hasChanges, draft.problem == nil else { return }
        saving = true
        error = nil
        let earlier = settingsAfterSave
        settingsAfterSave = thenOpenSettings
        let sending = draft
        saveTask = Task { await save(sending, earlier: earlier) }
    }

    /// Send only what changed — the CLI patches exactly the fields it receives.
    /// Which fields those are is `AppOptionsDraft`'s business, and tested there.
    ///
    /// Canceling `saveTask` *does* kill the subprocess — `CLIRunner.runOnce`
    /// SIGTERMs it — so a canceled save may or may not have landed, and the
    /// call can come back either with a result or with a `CancellationError`.
    /// Either way the sheet is gone by then, so the outcome goes to
    /// `store.lastError` — which outlives this view and is already surfaced by
    /// SidebarView — instead of into a `@State` nobody will ever see.
    ///
    /// `sending` is the draft as Save was pressed; `earlier`, where the
    /// sheet was going before this save asked (`settingsAfterSave`), which a
    /// refused save puts back.
    private func save(_ sending: AppOptionsDraft, earlier: Bool) async {
        defer { saving = false }
        do {
            let updated = try await store.updateAppOptions(appName: app.name, draft: sending)
            guard !Task.isCancelled else { return }
            // A save the CLI warned about stays open to say so: turning on
            // "Create the provisioning profile automatically" for an app
            // with its own `profile:` saves, and changes nothing until that
            // line goes, which only the warning says (fix-check #6/#26).
            let warnings = updated?.warnings ?? []
            if warnings.isEmpty {
                closeAfterSave()
            } else {
                savedWarnings = warnings
                // What Done and the Settings button compare against from
                // here: a change typed since is the one left to save.
                draft = draft.afterSaving(sending.edited)
            }
        } catch {
            // The sheet stays, with the draft and why: Settings waits, and
            // so does wherever the save before this one was going.
            settingsAfterSave = earlier
            if Task.isCancelled {
                store.lastError = Self.saveFailed(app, CLIFailure.afterLabel(error))
            } else {
                self.error = error.localizedDescription
            }
        }
    }

    /// Remove app…, once its alert says Remove: the sidebar's removal
    /// (`SidebarView.removeApp`). Done, the sheet closes; a failure stays on
    /// it, in the banner.
    private func remove(_ app: AppRecord) async {
        removing = true
        defer { removing = false }
        error = nil
        if let why = await SidebarView.removeApp(app, store: store, labelForm: true) {
            error = Self.removeFailed(app, why)
        } else {
            onClose()
            onRemoved()
        }
    }
}

/// Under the line of the problem Save waits on
/// (`AppOptionsDraft.blockingProblem`), after the Settings button or Done
/// was pressed over it: `EditAppSheet.fixBeforeSettings` or
/// `fixBeforeClosing`, the last press's (`BlockedPress.line`). Wraps to
/// three lines, its whole text in its tooltip. As it appears, and at each
/// press after, the form scrolls to it and to the problem's line above it:
/// the form scrolls past its height, and the problem can be far from the
/// button.
struct FixBeforeLine: View {
    @Environment(\.blockedPress) private var press

    var body: some View {
        Text(press.line)
            .font(AppFont.monoSmall)
            .foregroundStyle(Palette.warn)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .help(press.line)
            .background(ScrollsIntoView(request: press.count, margin: Self.problemRoom))
    }

    /// Room kept in view above and below the line: the problem's own line
    /// above it, up to three lines of it, is in view too.
    static let problemRoom: CGFloat = 60
}

/// Edit App's presses over a problem Save waits on (`FixBeforeLine`): how
/// many, so each scrolls the form to the line, and the line the last one
/// asked for.
struct BlockedPress: Equatable {
    var count = 0
    var line = EditAppSheet.fixBeforeSettings
}

private struct BlockedPressKey: EnvironmentKey {
    static let defaultValue = BlockedPress()
}

extension EnvironmentValues {
    /// Edit App's presses over a problem Save waits on (`FixBeforeLine`);
    /// none elsewhere.
    var blockedPress: BlockedPress {
        get { self[BlockedPressKey.self] }
        set { self[BlockedPressKey.self] = newValue }
    }
}

/// Scrolls its nearest scroll view the least that brings its frame, with
/// `margin` points above and below, into view: as it appears, and again
/// whenever `request` changes. AppKit's own scroll, which reaches into a
/// grouped Form, where `ScrollViewReader.scrollTo` doesn't move it.
struct ScrollsIntoView: NSViewRepresentable {
    let request: Int
    let margin: CGFloat

    final class Coordinator {
        /// The request it last scrolled for, nil before the first.
        var scrolled: Int?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard context.coordinator.scrolled != request else { return }
        context.coordinator.scrolled = request
        let margin = margin
        // After the layout that places it: a view just made has no frame
        // yet.
        Task { @MainActor [weak view] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let view else { return }
            view.scrollToVisible(view.bounds.insetBy(dx: 0, dy: -margin))
        }
    }
}
