import SwiftUI

struct BuildsView: View {
    @ObservedObject var store: BuildsStore
    /// Passed on to ReinstallSheet, which refreshes the delivery badges off
    /// it: a re-install pushes to the phone. Read here for the apps (each
    /// build's display name, `reinstallRefusal`) and the running build
    /// ("Clean up old builds…").
    @ObservedObject var config: ConfigStore
    /// Also passed straight through, and to both sheets rather than one: the
    /// build-log and re-install headers each draw the app's icon. Nothing in
    /// this view's own table does.
    @PassedThrough var artwork: ArtworkStore
    /// Only for `Install to Mac…`, which is `--install-to-mac` — the same verb
    /// the Cache pane presses, so the two surfaces cannot drift on what
    /// "install here" means or on the PlayCover settings it fixes up.
    @PassedThrough var staged: StagedIPAStore
    /// The phones, for the device Re-install's confirmation names.
    @ObservedObject var devices: DevicesStore
    /// config.yaml's default device (`default_device_udid`), where a build
    /// with no phone of its own is re-installed. Read again each time
    /// Re-install… is chosen, as the CLI reads it.
    @ObservedObject var settings: SettingsStore
    /// Handed to Re-install, which reads the app's update plan again once it
    /// has installed. Nil in a test that hosts this pane for something else.
    @PassedThrough var appUpdates: AppUpdatesStore?
    /// Open with JIT: a re-install of an app open with JIT waits (S7), as
    /// its Build & Install does. Observed, so Re-install… comes back when
    /// the session ends. Nil in a test that hosts this pane for something else.
    @ObservedOptionalObject var jit: JITStore? = nil
    @State private var selected: BuildRecord.ID?
    /// Install to Mac…: the app being waited for, then what it did, until
    /// dismissed (`MacInstallStrip`).
    @State private var macInstall: MacInstallRun?
    /// The run `macInstall` follows, which the strip's Stop cancels.
    @State private var macInstallTask: Task<Void, Never>?
    /// Re-install… asking first; `reinstallTarget` once it's confirmed.
    @State private var pendingReinstall: BuildRecord?
    @State private var reinstallTarget: BuildRecord?
    @State private var logTarget: BuildRecord?
    /// The dry run's answer while "Clean up old builds…" asks to confirm it.
    @State private var pendingPrune: PruneSummary?
    @State private var checkingPrune = false
    @State private var pruneCheckError: String?
    /// Whether Install to Mac can run here (`MacSupport`).
    @Environment(\.macSupport) private var mac

    /// The confirmation "Clean up old builds…" shows, from the dry run.
    ///
    /// It states the keep count — config.yaml's `archive_keep`, the number
    /// each build already prunes to — and exactly how many archives would go,
    /// because that is a number the CLI just counted rather than a guess.
    /// Zero is its own answer with nothing to confirm. `archive_keep: 0` says
    /// so in its own words: on demand it keeps none at all, where after a
    /// build it spares the one just made.
    static func pruneConfirmation(_ preview: PruneSummary) -> (title: String, message: String, canConfirm: Bool) {
        guard preview.removed > 0 else {
            return (
                "Nothing to clean up",
                "Every app version has \(preview.keep) or fewer archived builds.",
                false
            )
        }
        let size = fileSize(preview.bytesRemoved)
        if preview.keep == 0 {
            return (
                "Clean up old builds?",
                "Your setting keeps no archived builds, so this moves all \(preview.removed) "
                    + "to the Trash (\(size)). Their Re-install stops working.",
                true
            )
        }
        return (
            "Clean up old builds?",
            "Graft keeps the newest \(pluralized(preview.keep, "build")) of each app version "
                + "(Settings › Archived builds kept). This moves "
                + "\(pluralized(preview.removed, "archived IPA")) to the Trash (\(size)).",
            true
        )
    }

    /// Whether "Clean up old builds…" can be pressed, and its tooltip.
    ///
    /// Not while a build runs in this app: a build archives its IPA first and
    /// pushes or installs it after, and at `archive_keep: 0` a sweep in that
    /// window would move the archive about to be delivered to the Trash. The
    /// CLI's retention lock already makes a clean-up wait for any build that
    /// is delivering, this app's or a Terminal one; this gate only says up
    /// front which build it is waiting for, instead of a wait that ends in
    /// "a build is delivering".
    /// `working` is the button's own check or clean-up in flight.
    static func cleanUpAvailability(buildingApp: String?, working: Bool) -> (enabled: Bool, help: String) {
        if let buildingApp {
            return (
                false,
                "\(buildingApp) is building — clean up when it finishes, so its archive "
                    + "isn't moved to the Trash before it's delivered"
            )
        }
        return (!working, "Move archived IPAs past Settings › Archived builds kept to the Trash")
    }

    /// The line under the header after a clean-up.
    static func pruneResultLine(_ result: BuildsStore.PruneResult?) -> (text: String, failed: Bool)? {
        switch result {
        case nil:
            return nil
        case let .moved(count, bytes):
            return (
                "Moved \(pluralized(count, "archived IPA")) to the Trash (\(fileSize(bytes))). "
                    + "Empty the Trash to free the space.",
                false
            )
        case let .partly(moved, failures):
            return (
                "Moved \(moved) to the Trash. These could not be moved: "
                    + failures.joined(separator: "; "),
                true
            )
        case let .failed(message):
            return (message, true)
        }
    }

    /// What a build row can do with its artifact.
    ///
    /// **One value, not two booleans.** Two booleans admit a state where both
    /// are true, and that state is the one this whole feature exists to make
    /// unreachable: a Mac build has a tweak dylib retargeted at a bundled stub
    /// `Preferences.framework`, and iOS has the real one, so re-installing one
    /// to a phone points the tweak at the stub and breaks it silently.
    ///
    /// The wrong action is *absent*, not disabled. A disabled control still
    /// says "this is a thing you might do here", and for the phone action on a
    /// Mac build that is not true at any point.
    enum RowAction: Equatable {
        case reinstall
        case installToMac
        /// Nothing to install: the build failed, or kept no archive.
        case none
    }

    static func action(for build: BuildRecord) -> RowAction {
        guard build.success, build.ipaPath != nil else { return .none }
        return build.isForThisMac ? .installToMac : .reinstall
    }

    /// Why Re-install would be refused for this row, or nil when it would run.
    ///
    /// `--reinstall-build` installs a sideload archive as a normal app under
    /// the paid team's profile, so on a free Apple ID the CLI refuses it for
    /// an app that is still `delivery: sideload` — by the app's mode *now*,
    /// which is what the CLI reads, not the mode it was built with. Disabled
    /// with this as its tooltip rather than offered and failed.
    static func reinstallRefusal(
        for build: BuildRecord, apps: [AppRecord], account: AccountMode?
    ) -> String? {
        guard account.isFree,
              apps.first(where: { $0.name == build.app })?.delivery == .sideload
        else { return nil }
        return PaidOnly.sideloadApp
    }

    private func reinstallRefusal(for build: BuildRecord) -> String? {
        JITStore.buildWait(appName: Self.appName(for: build, apps: config.apps),
                           running: jit?.isRunning(app: build.app) == true)
            ?? Self.reinstallRefusal(for: build, apps: config.apps, account: config.account)
    }

    /// The build's app by the name the sidebar shows (`AppRecord.shownName`):
    /// its short name only when it has no display name, or is no longer in
    /// the config.
    static func appName(for build: BuildRecord, apps: [AppRecord]) -> String {
        apps.first { $0.name == build.app }?.shownName ?? build.app
    }

    static let reinstallButton = "Re-install"

    /// Where `--reinstall-build` installs a build, by the CLI's own rule
    /// (`_do_reinstall_build`, `installer.select_device`): the phone the build
    /// went to, else config.yaml's default device, and that phone has to be
    /// connected; with neither, the first phone connected.
    enum ReinstallTarget: Equatable {
        /// Connected, by its name.
        case phone(String)
        /// Connected, but `--devices` couldn't describe it (locked, or not
        /// trusted), so its name isn't known: who it is, in words.
        case unnamed(String)
        /// No phone is named, and several are connected: the CLI takes the
        /// first.
        case firstConnected
        /// config.yaml couldn't be read for its default device: the CLI's
        /// choice, the default or the first one connected.
        case defaultOrFirst
        /// The phone it has to go to, in words, isn't connected.
        case notConnected(String)
        /// No phone is connected at all.
        case noneConnected

        /// Whether the CLI would install it there now.
        var canInstall: Bool {
            switch self {
            case .notConnected, .noneConnected: return false
            default: return true
            }
        }
    }

    /// The phones `--devices` couldn't describe, by the UDID each is known by
    /// (`DeviceErrorRecord.knownUDID`): a locked phone on Wi-Fi is listed by a
    /// service name, and is still the phone it was seen as.
    static func unreadableUDIDs(_ errors: [DeviceErrorRecord]) -> [String] {
        errors.map(\.knownUDID)
    }

    /// `defaultDevice` is `default_device_udid`; `defaultKnown` says whether
    /// it could be read. `unreadable` is the phones connected that
    /// `--devices` couldn't describe (`DevicesStore.deviceErrors`).
    static func reinstallTarget(
        for build: BuildRecord, defaultDevice: String?, defaultKnown: Bool,
        devices: [DeviceRecord], unreadable: [String]
    ) -> ReinstallTarget {
        func named(_ udid: String?) -> String? {
            guard let udid = udid?.trimmingCharacters(in: .whitespaces), !udid.isEmpty else { return nil }
            return udid
        }
        func connected(_ udid: String, who: String) -> ReinstallTarget {
            if let device = devices.first(where: { $0.udid == udid }) { return .phone(device.name) }
            return unreadable.contains(udid) ? .unnamed(who) : .notConnected(who)
        }
        let anyConnected = !devices.isEmpty || !unreadable.isEmpty
        if let udid = named(build.udid) { return connected(udid, who: "the device this build went to") }
        guard defaultKnown else { return anyConnected ? .defaultOrFirst : .noneConnected }
        if let udid = named(defaultDevice) { return connected(udid, who: "your default device") }
        guard anyConnected else { return .noneConnected }
        if devices.count + unreadable.count == 1, let only = devices.first { return .phone(only.name) }
        return .firstConnected
    }

    /// What Re-install… says before it installs on a phone: the app, the
    /// build (its version and when it was made) and the device. When that
    /// device isn't connected, it says so, and offers nothing to press but OK.
    struct ReinstallWords: Equatable {
        let title: String
        let message: String
        let canConfirm: Bool
    }

    static func reinstallConfirmation(
        for build: BuildRecord, appName: String, target: ReinstallTarget
    ) -> ReinstallWords {
        let what = "the \(appName) \(build.version) build from \(DateHelpers.readable(build.timestamp))"
        let title = "Re-install \(appName)?"
        func on(_ place: String) -> ReinstallWords {
            ReinstallWords(title: title, message: "This installs \(what) on \(place).", canConfirm: true)
        }
        switch target {
        case let .phone(name): return on("“\(name)”")
        case let .unnamed(who): return on(who)
        case .firstConnected: return on("the first connected iPhone or iPad")
        case .defaultOrFirst:
            return on("your default device, or with none set, the first connected iPhone or iPad")
        case let .notConnected(who):
            return ReinstallWords(
                title: who.prefix(1).uppercased() + who.dropFirst() + " isn't connected",
                message: "Graft re-installs \(what) on \(who). Connect it, then choose Re-install… again.",
                canConfirm: false
            )
        case .noneConnected:
            return ReinstallWords(
                title: "No iPhone or iPad is connected",
                message: "Connect the one to install \(what) on, then choose Re-install… again.",
                canConfirm: false
            )
        }
    }

    /// The devices and default a build of `platform` re-installs among: an
    /// iPhone build's never name an Apple TV, and an Apple TV build's are the
    /// paired TVs and the default TV (2.6).
    static func reinstallDevices(
        _ devices: [DeviceRecord], defaultDevice: String?, defaultTV: String?, platform: AppPlatform
    ) -> (devices: [DeviceRecord], defaultDevice: String?) {
        (DevicePlatformFilter.devices(devices, for: platform), platform == .tvos ? defaultTV : defaultDevice)
    }

    /// The confirmation for `build`, from what the stores hold now.
    private func reinstallWords(for build: BuildRecord) -> ReinstallWords {
        let platform = config.apps.first { $0.name == build.app }?.platform ?? .ios
        let choices = Self.reinstallDevices(
            devices.devices, defaultDevice: settings.settings?.defaultDeviceUDID,
            defaultTV: settings.settings?.defaultTVUDID, platform: platform
        )
        let target = Self.reinstallTarget(
            for: build, defaultDevice: choices.defaultDevice,
            defaultKnown: settings.settings != nil,
            devices: choices.devices, unreadable: platform == .tvos ? [] : Self.unreadableUDIDs(devices.deviceErrors)
        )
        return Self.reinstallConfirmation(for: build, appName: Self.appName(for: build, apps: config.apps),
                                          target: target)
    }

    /// One item in a row's menu: what it says, and whether it can be chosen.
    ///
    /// **A disabled item carries its reason in its title.** A `.help` on a
    /// menu item is never shown — AppKit draws no tooltip inside an open menu —
    /// so `.paidOnly`, which explains itself only as a tooltip, left
    /// "Re-install…" grayed out with nothing anywhere saying why.
    struct MenuItem: Equatable {
        let title: String
        let enabled: Bool
    }

    /// Install to Mac… in Builds, while it runs and after: the app's name,
    /// and the CLI's answer once it's back.
    struct MacInstallRun: Equatable {
        let app: String
        var result: MacInstall?
    }

    /// The install item's tooltip: what to expect of any app under PlayCover,
    /// on Install to Mac… only (spec 5d item 4).
    static func installHelp(for build: BuildRecord) -> String? {
        action(for: build) == .installToMac ? PlayCover.expectations : nil
    }

    /// A refused Re-install…'s reason, as its title says it (a menu draws no
    /// tooltip): the paid account's (`PaidOnly.sideloadApp`), or the app's
    /// Open with JIT session (`JITStore.buildWait`), the only two
    /// `reinstallRefusal(for:)` gives.
    static func refusalNote(_ refusal: String) -> String {
        refusal == PaidOnly.sideloadApp ? "needs a paid account" : "stop Open with JIT first"
    }

    /// The install item for a row, from the same `action(for:)` the row menu
    /// and the context menu both read — the context menu used to decide for
    /// itself, on `success && ipaPath != nil`, and so offered Re-install… on a
    /// Mac build: the stub-linked archive this type exists to keep off phones
    /// (the CLI refuses it too, after the sheet is already open).
    ///
    /// `unavailable` is this Mac's reason Install to Mac can't run here
    /// (`MacSupport.unavailableLine`): PlayCover needs Apple silicon, and the
    /// handover is in the Apple silicon download only. Said in the title, as
    /// the paid account is.
    static func installItem(for build: BuildRecord, refusal: String?, unavailable: String? = nil) -> MenuItem {
        switch action(for: build) {
        case .reinstall:
            guard let refusal else { return MenuItem(title: "Re-install…", enabled: true) }
            return MenuItem(title: "Re-install… (\(refusalNote(refusal)))", enabled: false)
        case .installToMac:
            if let unavailable {
                let note = unavailable.prefix(1).lowercased() + unavailable.dropFirst()
                return MenuItem(title: "Install to Mac… (\(note))", enabled: false)
            }
            return MenuItem(title: "Install to Mac…", enabled: true)
        case .none:
            // Labeled for the target it *is*, so a failed Mac build never
            // shows the phone verb even grayed out. A build that stopped at
            // the person's step built nothing, and didn't fail (D1): its
            // Status says "Needs Developer Mode" (`status(for:)`).
            let verb = build.isForThisMac ? "Install to Mac…" : "Re-install…"
            let why = build.success ? "archive not kept"
                : build.stoppedAtNextStep ? "not built: needs Developer Mode" : "build failed"
            return MenuItem(title: "\(verb) (\(why))", enabled: false)
        }
    }

    static func logItem(for build: BuildRecord) -> MenuItem {
        build.logPath == nil
            ? MenuItem(title: "View log… (not saved)", enabled: false)
            : MenuItem(title: "View log…", enabled: true)
    }

    static func revealItem(for build: BuildRecord) -> MenuItem {
        build.ipaPath == nil
            ? MenuItem(title: "Reveal in Finder (no archive)", enabled: false)
            : MenuItem(title: "Reveal in Finder", enabled: true)
    }

    private func install(_ record: BuildRecord) {
        switch Self.action(for: record) {
        case .reinstall:
            // config.yaml's default device as it is now, which is what the
            // CLI will read. A read that fails keeps the one read before; with
            // none read yet, it's unknown, and the confirmation says so.
            Task {
                _ = try? await settings.loadSettings()
                pendingReinstall = record
            }
        case .installToMac: installToMac(record)
        case .none: break
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, Metrics.paneGutter).padding(.vertical, 10)
            Divider().background(Palette.line)
            if let line = Self.pruneResultLine(store.pruneResult) {
                if line.failed {
                    ErrorBanner(
                        message: line.text, fit: .fullBleed(gutter: Metrics.paneGutter),
                        onDismiss: { store.dismissPruneResult() }
                    )
                } else {
                    Text(line.text)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.success)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Metrics.paneGutter).padding(.vertical, 8)
                }
            }
            if let pruneCheckError {
                ErrorBanner(
                    message: pruneCheckError, fit: .fullBleed(gutter: Metrics.paneGutter),
                    onDismiss: { self.pruneCheckError = nil }
                )
            }
            if let macInstall {
                if let complaint = macInstall.result?.complaint {
                    ErrorBanner(
                        message: complaint, title: "Install to Mac",
                        fit: .fullBleed(gutter: Metrics.paneGutter),
                        onDismiss: { self.macInstall = nil }
                    )
                } else {
                    MacInstallStrip(
                        app: macInstall.app,
                        lines: macInstall.result?.summaryLines(app: macInstall.app, retry: .buildsRow),
                        onStop: { macInstallTask?.cancel() },
                        onDismiss: { self.macInstall = nil }
                    )
                    Divider().background(Palette.line)
                }
            }
            if store.builds.isEmpty {
                Text("No builds yet.")
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textDim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                table
            }
        }
        .background(Palette.bg)
        .navigationTitle("Builds")
        .reinstallConfirmation(presenting: $pendingReinstall, words: reinstallWords(for:)) {
            reinstallTarget = $0
        }
        .sheet(item: $reinstallTarget) { target in
            ReinstallSheet(build: target, runner: store.runner, config: config, artwork: artwork,
                           appUpdates: appUpdates) {
                reinstallTarget = nil
                Task { _ = try? await store.load() }
            }
        }
        .sheet(item: $logTarget) { target in
            BuildLogView(build: target, appName: Self.appName(for: target, apps: config.apps),
                         runner: store.runner, artwork: artwork) {
                logTarget = nil
            }
        }
        // The value is passed to the button rather than re-read: dismissing
        // clears the binding (`stopBuildConfirmation`'s trap).
        .alert(
            pendingPrune.map { Self.pruneConfirmation($0).title } ?? "",
            isPresented: $pendingPrune.isPresent(),
            presenting: pendingPrune
        ) { preview in
            if Self.pruneConfirmation(preview).canConfirm {
                Button("Cancel", role: .cancel) {}
                Button("Move to Trash", role: .destructive) {
                    Task { await store.prune() }
                }
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { preview in
            Text(Self.pruneConfirmation(preview).message)
        }
    }

    /// The title row, with "Clean up old builds…".
    private var header: some View {
        let availability = Self.cleanUpAvailability(
            buildingApp: config.buildingApp.map(config.shownName(of:)), working: checkingPrune || store.isPruning
        )
        return HStack {
            SectionTitle(text: "Builds")
            Spacer()
            Button {
                Task { await checkPrune() }
            } label: {
                if checkingPrune || store.isPruning {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(store.isPruning ? "Cleaning up…" : "Checking…")
                    }
                } else {
                    Text("Clean up old builds…")
                }
            }
            .controlSize(.small)
            .disabled(!availability.enabled)
            .help(availability.help)
        }
    }

    /// Ask the CLI what a clean-up would move, then confirm that.
    private func checkPrune() async {
        checkingPrune = true
        defer { checkingPrune = false }
        pruneCheckError = nil
        store.dismissPruneResult()
        do {
            pendingPrune = try await store.previewPrune()
        } catch {
            pruneCheckError = error.localizedDescription
        }
    }

    private var table: some View {
        Table(store.builds, selection: $selected) {
            TableColumn("When") { record in
                Text(DateHelpers.readable(record.timestamp))
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textMuted)
            }
            .width(160)
            TableColumn("App") { record in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(Self.appName(for: record, apps: config.apps))
                            .font(AppFont.bodyMedium).foregroundStyle(Palette.text)
                        // Only Mac rows are marked. A tag on every row would
                        // say nothing — the same reason the Cache pane's
                        // "BUILD USES THIS" chip is gated on having a sibling.
                        // `TagChip` is the component `InstalledAppsSection` and
                        // `CachePaneView` already use for "this row is the
                        // one"; a second visual grammar for it would be worse
                        // than none.
                        if record.isForThisMac { TagChip(label: "MAC") }
                    }
                    Text(record.version).font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                }
            }
            TableColumn("Tweaks") { record in
                Text(tweaksSummary(record.tweaks))
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textMuted)
            }
            TableColumn("Status") { record in
                statusView(for: record)
            }
            .width(180)
            // Titled, though narrow: an empty header is a sort button VoiceOver
            // can't name.
            TableColumn("Actions") { record in
                Menu {
                    let log = Self.logItem(for: record)
                    Button(log.title) { logTarget = record }
                        .disabled(!log.enabled)
                    // Disabled rather than missing, so the menu keeps its
                    // shape — with the reason in the title (`MenuItem`).
                    let install = Self.installItem(for: record, refusal: reinstallRefusal(for: record),
                                                    unavailable: mac.unavailableLine)
                    Button(install.title) { self.install(record) }
                        .disabled(!install.enabled)
                        .help(Self.installHelp(for: record) ?? "")
                    let reveal = Self.revealItem(for: record)
                    Button(reveal.title) {
                        Task { await store.reveal(record.id) }
                    }
                    .disabled(!reveal.enabled)
                    Button("Copy build command") {
                        Pasteboard.copy("graft \(record.app)")
                    }
                } label: {
                    // A Label, not the glyph with `.accessibilityLabel`: a
                    // Menu's name comes from its label, and VoiceOver read
                    // the glyph's ("More") whatever the modifier said.
                    Label { Text("Build actions") } icon: { Symbols.rowMenu.image }
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .width(64)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .background(Palette.bg)
        .contextMenu(forSelectionType: BuildRecord.ID.self) { ids in
            if let id = ids.first, let record = store.builds.first(where: { $0.id == id }) {
                if record.logPath != nil {
                    Button("View log…") { logTarget = record }
                }
                // Only an artifact there is something to do with; which verb
                // is `action(for:)`'s, as in the row menu.
                if Self.action(for: record) != .none {
                    let install = Self.installItem(for: record, refusal: reinstallRefusal(for: record),
                                                    unavailable: mac.unavailableLine)
                    Button(install.title) { self.install(record) }
                        .disabled(!install.enabled)
                        .help(Self.installHelp(for: record) ?? "")
                }
            }
        } primaryAction: { ids in
            if let id = ids.first, let record = store.builds.first(where: { $0.id == id }), record.logPath != nil {
                logTarget = record
            }
        }
    }

    /// What a row's Status column says. Static and pure, so a test pins it:
    /// a `Table` cell is invisible to an NSView walk here
    /// (`ClickHarness.backingTableView`).
    enum RowStatus: Equatable {
        case built
        /// Stopped at the person's step (Developer Mode, D1): neutral.
        case nextStep
        /// Failed, with the first line of its error.
        case failed(String)
    }

    static func status(for build: BuildRecord) -> RowStatus {
        if build.success { return .built }
        if build.stoppedAtNextStep { return .nextStep }
        return .failed(build.error?.split(separator: "\n").first.map(String.init) ?? "Failed")
    }

    @ViewBuilder
    private func statusView(for record: BuildRecord) -> some View {
        switch Self.status(for: record) {
        case .built:
            HStack(spacing: 6) {
                Circle().fill(Palette.success).frame(width: 7, height: 7)
                Text("Built")
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textMuted)
            }
        case .nextStep:
            // The person's step (Developer Mode), not a failure: no red.
            HStack(spacing: 6) {
                Circle().fill(Palette.accent).frame(width: 7, height: 7)
                Text(BuildNextStep.historyStatus)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textMuted)
            }
        case let .failed(line):
            HStack(spacing: 6) {
                Circle().fill(Palette.danger).frame(width: 7, height: 7)
                Text(line)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private func tweaksSummary(_ tweaks: [String]) -> String {
        if tweaks.isEmpty { return "—" }
        if tweaks.count <= 2 { return tweaks.joined(separator: ", ") }
        return "\(tweaks[0]), \(tweaks[1]) +\(tweaks.count - 2)"
    }

    /// Hand a Mac build's archive to PlayCover, and say how it went (spec 5d
    /// items 2 and 5): "Waiting for PlayCover to install …" while the CLI
    /// waits for the install, then the install or the wait running out, and
    /// what Graft did to the app's PlayCover settings. A refusal is a banner.
    ///
    /// Takes the filename, not the path: `--install-to-mac` resolves names in
    /// `cache_dir` and `built_dir` and refuses anything with a separator in it.
    ///
    /// The wait holds the quit, and the strip's Stop ends it (review 23-2,
    /// §11): nothing else here holds for it, as the app pane's build does.
    private func installToMac(_ record: BuildRecord) {
        guard let path = record.ipaPath else { return }
        let filename = (path as NSString).lastPathComponent
        let app = Self.appName(for: record, apps: config.apps)
        macInstall = MacInstallRun(app: app)
        macInstallTask = Task {
            let result = await staged.installToMac(filename: filename, holdingQuit: true)
            // Only if this is still the run on screen: a second press since
            // started its own.
            if macInstall == MacInstallRun(app: app) {
                macInstall = MacInstallRun(app: result.appName(or: app), result: result)
            }
        }
    }

}

extension View {
    /// Re-install…'s confirmation, while `item` holds the build. Return is
    /// Re-install, as in any macOS confirmation, and Escape and Command-period
    /// are Cancel: what keeps a Return from going to the wrong phone is the
    /// alert naming it. Re-install hands `onConfirm` the build it was asked
    /// about. A device that isn't connected gets OK alone.
    func reinstallConfirmation(
        presenting item: Binding<BuildRecord?>,
        words: @escaping (BuildRecord) -> BuildsView.ReinstallWords,
        onConfirm: @escaping (BuildRecord) -> Void
    ) -> some View {
        alert(
            item.wrappedValue.map { words($0).title } ?? "",
            isPresented: item.isPresent(),
            presenting: item.wrappedValue
        ) { build in
            if words(build).canConfirm {
                Button("Cancel", role: .cancel) {}
                // Passed the value rather than re-read: dismissing clears the
                // binding (`stopBuildConfirmation`'s trap).
                Button(BuildsView.reinstallButton) { onConfirm(build) }
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { build in
            Text(words(build).message)
        }
    }
}
