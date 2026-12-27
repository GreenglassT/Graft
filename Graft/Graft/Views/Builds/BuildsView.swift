import AppKit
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
    /// A free Apple ID's Apple TV through Xcode: an Apple TV app's Re-install
    /// opens once its setup is ready. Nil, in a test of something else,
    /// keeps the paid-only refusal.
    @ObservedOptionalObject var xcodeTV: XcodeTVStore? = nil
    /// Settings › Apple TV, from the line under the header while an Apple TV
    /// build's Reinstall… waits for Xcode's setup (`xcodeTVLine`). Nil hides
    /// the button; the line stays.
    var onOpenAppleTVSettings: (() -> Void)? = nil
    /// An Apple TV's page, by UDID, from that line when the build waits for
    /// the TV it went to, whose page has its checklist
    /// (`reinstallTVPage`). Nil hides the button; the line stays.
    var onOpenTV: ((String) -> Void)? = nil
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
                    + "to the Trash (\(size)). Reinstall won't be available for them.",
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
    ///
    /// An Apple TV app on a free Apple ID re-installs through the person's
    /// own Xcode once its setup is ready (`xcodeTV`; nil for no Xcode
    /// route, as before it).
    ///
    /// While another run holds Graft's busy slot (`busy`), it waits, with
    /// the busy reason (`ConfigStore.Busy.explanation`), as Build & Install
    /// does: the sheet would refuse it anyway.
    ///
    /// `tv`: the name of the TV the build went to, when its page explains
    /// the wait (`reinstallTVPage`).
    static func reinstallRefusal(
        for build: BuildRecord, apps: [AppRecord], account: AccountMode?, xcodeTV: XcodeTVReadiness? = nil,
        busy: ConfigStore.Busy? = nil, tv: String? = nil
    ) -> String? {
        permanentRefusal(for: build, apps: apps, account: account, xcodeTV: xcodeTV, tv: tv) ?? busy?.explanation
    }

    private static func permanentRefusal(
        for build: BuildRecord, apps: [AppRecord], account: AccountMode?, xcodeTV: XcodeTVReadiness?,
        tv: String? = nil
    ) -> String? {
        guard account.isFree, let app = apps.first(where: { $0.name == build.app }),
              app.delivery == .sideload
        else { return nil }
        guard app.platform == .tvos else { return PaidOnly.sideloadRefusalInBuilds(app.platform) }
        return PaidOnly.appleTV(account, xcodeTV: xcodeTV, otherwise: PaidOnly.sideloadTVApp, tv: tv)
    }

    /// The line under the header while an Apple TV build's Reinstall… waits
    /// for Xcode's setup, so the reason is on the page and not only in the
    /// row's tooltip (spec §5.2's amendment): `PaidOnly.xcodeTVSetup`, or
    /// `xcodeTVChecking` while the first check runs. Nil when no build's
    /// Reinstall… waits for it, and with no Xcode route (`xcodeTV` nil).
    static func xcodeTVLine(
        builds: [BuildRecord], apps: [AppRecord], account: AccountMode?, xcodeTV: XcodeTVReadiness?
    ) -> String? {
        xcodeTVLine(builds: builds, apps: apps, account: account, readiness: { _ in xcodeTV })
    }

    /// `xcodeTVLine`, each build's Reinstall… judged for the TV it goes to:
    /// `readiness` (`reinstallReadiness`), nil for no Xcode route.
    static func xcodeTVLine(
        builds: [BuildRecord], apps: [AppRecord], account: AccountMode?,
        readiness: (BuildRecord) -> XcodeTVReadiness?
    ) -> String? {
        xcodeTVWait(builds: builds, apps: apps, account: account, readiness: readiness, tvPage: { _ in nil })?.line
    }

    /// `xcodeTVLine`, and the Apple TV whose page explains it: the TV the
    /// waiting build went to, when that's a TV of its own (`tvPage`,
    /// `reinstallTVPage`). Then the line names it; else the page is nil and
    /// the line points at Settings › Apple TV, the default TV's checklist.
    static func xcodeTVWait(
        builds: [BuildRecord], apps: [AppRecord], account: AccountMode?,
        readiness: (BuildRecord) -> XcodeTVReadiness?, tvPage: (BuildRecord) -> DeviceRecord?
    ) -> (line: String, page: DeviceRecord?)? {
        for build in builds where action(for: build) == .reinstall {
            guard let ready = readiness(build) else { continue }
            let page = tvPage(build)
            guard let refusal = permanentRefusal(for: build, apps: apps, account: account, xcodeTV: ready,
                                                 tv: page?.name),
                  PaidOnly.isXcodeTVSetup(refusal) || refusal == PaidOnly.xcodeTVChecking
            else { continue }
            return (refusal, PaidOnly.isXcodeTVSetup(refusal) ? page : nil)
        }
        return nil
    }

    /// The paired Apple TV a Reinstall… of `build` goes to when it names one
    /// (`reinstallTV`): its page has the checklist its wait reads. Nil for
    /// the default, whose checklist is Settings › Apple TV's, and for a TV
    /// that isn't paired.
    static func reinstallTVPage(for build: BuildRecord, devices: [DeviceRecord]) -> DeviceRecord? {
        guard let tv = reinstallTV(for: build) else { return nil }
        return devices.first { $0.udid == tv && $0.isAppleTV }
    }

    /// The Apple TV a Reinstall… of `build` goes to, for Xcode's setup: the
    /// one it was delivered to, else nil, the default TV, as the CLI picks
    /// it (`reinstallTarget`).
    static func reinstallTV(for build: BuildRecord) -> String? {
        guard let udid = build.udid?.trimmingCharacters(in: .whitespaces), !udid.isEmpty else { return nil }
        return udid
    }

    /// Where Xcode's setup stands for the TV a Reinstall… of `build` goes to
    /// (`reinstallTV`), never another TV's; nil with no Xcode route. Only a
    /// TV paired in Graft (one of `devices`) is judged by its own checklist.
    /// One that isn't (forgotten since the build) has none: its answer would
    /// ask to add it, which Settings › Apple TV, Ready for the default, can't
    /// fix. It's judged by the rows about Xcode and its Apple ID alone
    /// (`XcodeTVStore.accountReadiness`), and Reinstall… says it isn't
    /// connected (`reinstallTarget`).
    static func reinstallReadiness(for build: BuildRecord, xcodeTV: XcodeTVStore?,
                                   devices: [DeviceRecord]) -> XcodeTVReadiness? {
        guard let xcodeTV else { return nil }
        guard let tv = reinstallTV(for: build) else { return xcodeTV.readiness(for: nil) }
        return reinstallTVPage(for: build, devices: devices) != nil ? xcodeTV.readiness(for: tv)
            : xcodeTV.accountReadiness
    }

    /// The Apple TVs whose Xcode setup Builds asks as it appears: the default,
    /// and each one paired in Graft (one of `devices`) an Apple TV build's
    /// Reinstall… goes to, once each, in a fixed order. A TV that isn't
    /// paired isn't asked: its build is judged by the default's answer's
    /// rows about Xcode and its Apple ID (`reinstallReadiness`).
    static func xcodeTVChecks(builds: [BuildRecord], apps: [AppRecord], devices: [DeviceRecord]) -> [String?] {
        let tvApps = Set(apps.filter { $0.platform == .tvos }.map(\.name))
        let delivered = Set(builds.filter { tvApps.contains($0.app) && action(for: $0) == .reinstall }
            .compactMap { reinstallTVPage(for: $0, devices: devices)?.udid })
        return [nil] + delivered.sorted().map { Optional($0) }
    }

    /// `xcodeTVChecks`, while Builds asks at all (`asksXcodeTV`); none
    /// otherwise.
    private var xcodeTVsAsked: [String?] {
        asksXcodeTV ? Self.xcodeTVChecks(builds: store.builds, apps: config.apps, devices: devices.devices) : []
    }

    /// Whether Builds asks Xcode's setup as it appears: a free Apple ID with
    /// an Apple TV app set to Sideload, whose Reinstall… waits for the answer.
    private var asksXcodeTV: Bool {
        xcodeTV != nil && config.account.isFree
            && config.apps.contains { $0.platform == .tvos && $0.delivery == .sideload }
    }

    private func reinstallRefusal(for build: BuildRecord) -> String? {
        JITStore.buildWait(appName: Self.appName(for: build, apps: config.apps),
                           running: jit?.isRunning(app: build.app) == true)
            ?? Self.reinstallRefusal(for: build, apps: config.apps, account: config.account,
                                     xcodeTV: Self.reinstallReadiness(for: build, xcodeTV: xcodeTV,
                                                                      devices: devices.devices),
                                     busy: config.busy,
                                     tv: Self.reinstallTVPage(for: build, devices: devices.devices)?.name)
    }

    /// The build's app by the name the sidebar shows (`AppRecord.shownName`):
    /// its short name only when it has no display name, or is no longer in
    /// the config.
    static func appName(for build: BuildRecord, apps: [AppRecord]) -> String {
        apps.first { $0.name == build.app }?.shownName ?? build.app
    }

    static let reinstallButton = "Reinstall"
    static let emptyText = "No builds."
    static let reinstallTitle = "Reinstall…"
    static let installOnMacTitle = "Install on Mac…"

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
        if let udid = named(build.udid) { return connected(udid, who: "the device this build was delivered to") }
        guard defaultKnown else { return anyConnected ? .defaultOrFirst : .noneConnected }
        if let udid = named(defaultDevice) { return connected(udid, who: "the default device") }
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
        let title = "Reinstall \(appName)?"
        func on(_ place: String) -> ReinstallWords {
            ReinstallWords(title: title, message: "This installs \(what) on \(place).", canConfirm: true)
        }
        switch target {
        case let .phone(name): return on("“\(name)”")
        case let .unnamed(who): return on(who)
        case .firstConnected: return on("the first connected iPhone or iPad")
        case .defaultOrFirst:
            return on("the default device, or the first connected iPhone or iPad when none is set")
        case let .notConnected(who):
            return ReinstallWords(
                title: who.prefix(1).uppercased() + who.dropFirst() + " isn't connected",
                message: "Reinstalling \(what) needs \(who). Connect the device, then choose Reinstall… again.",
                canConfirm: false
            )
        case .noneConnected:
            return ReinstallWords(
                title: "No iPhone or iPad is connected",
                message: "Connect the device to install \(what) on, then choose Reinstall… again.",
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

    /// How every `ConfigStore.Busy.explanation` ends.
    private static let busySuffix = " — wait for it to finish"

    /// A refused Re-install…'s reason, as its title says it (a menu draws no
    /// tooltip): the paid account's (`PaidOnly.sideloadRefusalInBuilds`),
    /// Xcode's setup for an Apple TV app on a free Apple ID (as Settings ›
    /// Apple TV's row says it), or the app's Open with JIT session
    /// (`JITStore.buildWait`), the only three `reinstallRefusal(for:)` gives.
    static func refusalNote(_ refusal: String) -> String {
        if PaidOnly.isXcodeTVSetup(refusal) { return XcodeTVText.needsSetup.lowercased() }
        if refusal == PaidOnly.xcodeTVChecking { return "checking Xcode" }
        if refusal.hasSuffix(busySuffix) {
            // The building reason starts with the app's name, which stays as
            // shown; the others start with a verb.
            if refusal.hasSuffix(" is building" + busySuffix) { return refusal }
            return refusal.prefix(1).lowercased() + refusal.dropFirst()
        }
        return [PaidOnly.sideloadAppInBuilds, PaidOnly.sideloadTVApp].contains(refusal)
            ? "needs a paid account" : "stop Open with JIT first"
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
            guard let refusal else { return MenuItem(title: reinstallTitle, enabled: true) }
            return MenuItem(title: "Reinstall… (\(refusalNote(refusal)))", enabled: false)
        case .installToMac:
            if let unavailable {
                let note = unavailable.prefix(1).lowercased() + unavailable.dropFirst()
                return MenuItem(title: "Install on Mac… (\(note))", enabled: false)
            }
            return MenuItem(title: installOnMacTitle, enabled: true)
        case .none:
            // Labeled for the target it *is*, so a failed Mac build never
            // shows the phone verb even grayed out. A build that stopped at
            // the person's step built nothing, and didn't fail (D1): its
            // Status says "Needs Developer Mode" (`status(for:)`).
            let verb = build.isForThisMac ? installOnMacTitle : reinstallTitle
            let why = build.success ? "archive not kept"
                : build.stoppedAtNextStep ? "not built: needs Developer Mode" : "build failed"
            return MenuItem(title: "\(verb) (\(why))", enabled: false)
        }
    }

    /// The button a build row draws for its main action, from the same
    /// `action(for:)` the context menu reads: **Reinstall…**, or **Install on
    /// Mac…** for a Mac build. nil when there is nothing to install (the
    /// build failed, or kept no archive): the Status column already says why.
    ///
    /// A refused action stays, disabled, with the reason as its tooltip: a
    /// button on the row, unlike a menu item, can show one.
    struct RowButton: Equatable {
        let title: String
        let enabled: Bool
        let help: String
    }

    static func rowButton(for build: BuildRecord, refusal: String?, unavailable: String? = nil) -> RowButton? {
        switch action(for: build) {
        case .reinstall:
            return RowButton(title: reinstallTitle, enabled: refusal == nil, help: refusal ?? "")
        case .installToMac:
            return RowButton(title: installOnMacTitle, enabled: unavailable == nil,
                             help: unavailable ?? installHelp(for: build) ?? "")
        case .none:
            return nil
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
            if let wait = Self.xcodeTVWait(builds: store.builds, apps: config.apps, account: config.account,
                                           readiness: {
                                               Self.reinstallReadiness(for: $0, xcodeTV: xcodeTV,
                                                                       devices: devices.devices)
                                           },
                                           tvPage: { Self.reinstallTVPage(for: $0, devices: devices.devices) }) {
                xcodeTVLine(wait.line, page: wait.page)
            }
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
                        message: complaint, title: "Install on Mac",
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
                Text(Self.emptyText)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textDim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Read for its width: the columns are sized to the table
                // (`columns(tableWidth:)`), so every row's button is in
                // sight in the narrowest window.
                GeometryReader { table(Self.columns(tableWidth: $0.size.width)) }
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
        // An Apple TV app's Reinstall… on a free Apple ID waits for Xcode's
        // setup for the TV it goes to: ask each as Builds appears (at most
        // once every 5 s for a TV).
        .task(id: xcodeTVsAsked) {
            for tv in xcodeTVsAsked { await xcodeTV?.refresh(tv: tv) }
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

    /// The table, with Tweaks where it has room for it (`Columns.showsTweaks`)
    /// and without it in a narrower table. Two tables, as a column can come
    /// and go inside one only from macOS 14.4: crossing `tweaksHidesBelow`
    /// swaps one for the other.
    private func table(_ columns: Columns) -> some View {
        Group {
            if columns.showsTweaks {
                Table(store.builds, selection: $selected) {
                    TableColumn("When", content: whenCell)
                        .width(Self.whenWidth)
                    // The one column that isn't fixed: App takes the rest of
                    // the table (`Columns`).
                    TableColumn("App", content: appCell)
                        .width(ideal: Self.appStart)
                    TableColumn("Tweaks") { record in tweaksView(for: record, columnWidth: columns.tweaks) }
                        .width(columns.tweaks)
                    TableColumn("Status", content: statusView(for:))
                        .width(columns.status)
                    // Titled, though narrow: an empty header is a sort button
                    // VoiceOver can't name.
                    TableColumn("Actions", content: actionsCell)
                        .width(columns.actions)
                }
            } else {
                Table(store.builds, selection: $selected) {
                    TableColumn("When", content: whenCell)
                        .width(Self.whenWidth)
                    TableColumn("App", content: appCell)
                        .width(ideal: Self.appStart)
                    TableColumn("Status", content: statusView(for:))
                        .width(columns.status)
                    TableColumn("Actions", content: actionsCell)
                        .width(columns.actions)
                }
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .background(Palette.bg)
        // A header cut short, such as Tweaks at 40 points, is whole in its
        // tooltip: each header's tooltip is its title.
        .background(TableHeaderTooltips(titles: Self.columnTitles(showsTweaks: columns.showsTweaks), columns: columns))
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

    /// The table's columns' titles, as `table(_:)` names them.
    static func columnTitles(showsTweaks: Bool) -> [String] {
        showsTweaks ? ["When", "App", "Tweaks", "Status", "Actions"] : ["When", "App", "Status", "Actions"]
    }

    private func whenCell(_ record: BuildRecord) -> some View {
        Text(DateHelpers.readable(record.timestamp))
            .font(AppFont.monoSmall)
            .foregroundStyle(Palette.textMuted)
    }

    // The app's name is one line, cut at its end, whole in its tooltip.
    private func appCell(_ record: BuildRecord) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                let name = Self.appName(for: record, apps: config.apps)
                Text(name)
                    .font(AppFont.bodyMedium).foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(name)
                // Only Mac rows are marked. A tag on every row would
                // say nothing — the same reason the Cache pane's
                // "BUILD USES THIS" chip is gated on having a sibling.
                // `TagChip` is the component `InstalledAppsSection` and
                // `CachePaneView` already use for "this row is the
                // one"; a second visual grammar for it would be worse
                // than none.
                //
                // Pinned to its own width, so the name gives way and
                // the chip is never cut, as in the sidebar's rows.
                if record.isForThisMac {
                    TagChip(label: "MAC")
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            Text(record.version).font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                .lineLimit(1)
                .help(record.version)
        }
    }

    // The names on one line, with every tweak in the tooltip; in a column
    // too narrow for a short name, how many, centered (`Self.tweaksCell`).
    @ViewBuilder
    private func tweaksView(for record: BuildRecord, columnWidth: CGFloat) -> some View {
        let every = record.tweaks.joined(separator: ", ")
        switch Self.tweaksCell(record.tweaks, columnWidth: columnWidth) {
        case let .names(names):
            Text(names)
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.textMuted)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(every)
        case let .count(count):
            let centered = Text(count)
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.textMuted)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .center)
                .help(every)
            if record.tweaks.isEmpty {
                centered
            } else {
                // VoiceOver reads the tweaks, as the tooltip has them, then
                // how many: a bare "3" says nothing.
                centered.accessibilityLabel(every).accessibilityValue(count)
            }
        }
    }

    private func actionsCell(_ record: BuildRecord) -> some View {
        HStack(spacing: 8) {
            // The row's main action, on the row: a build that can't be
            // installed has none (`rowButton`). In a place as wide as the
            // widest of them, Install on Mac…, so every row's ⋯ menu sits in
            // one column, whichever button the row has, or none.
            ZStack(alignment: .leading) {
                Button(Self.installOnMacTitle) {}
                    .controlSize(.small)
                    .hidden()
                    .accessibilityHidden(true)
                if let button = Self.rowButton(for: record, refusal: reinstallRefusal(for: record),
                                                unavailable: mac.unavailableLine) {
                    Button(button.title) { self.install(record) }
                        .controlSize(.small)
                        .disabled(!button.enabled)
                        .help(button.help)
                }
            }
            Menu {
                let log = Self.logItem(for: record)
                Button(log.title) { logTarget = record }
                    .disabled(!log.enabled)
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
    }

    /// Why an Apple TV build's Reinstall… waits, on the page, once an answer
    /// says the setup isn't ready (as Add App's line has it), with the way to
    /// the checklist it was judged by: the page of the TV the build went to
    /// (`page`), else Open Apple TV settings. While the first check runs
    /// there's nothing to finish.
    private func xcodeTVLine(_ line: String, page: DeviceRecord?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
            // Bounded, whole in its tooltip: it sits above the table, which
            // takes the room it leaves.
            Text(line)
                .font(AppFont.monoSmall)
                .foregroundStyle(PaidOnly.isXcodeTVSetup(line) ? Palette.warn : Palette.textDim)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .help(line)
            Spacer(minLength: 0)
            if let page {
                if let onOpenTV {
                    Button(XcodeTVText.openTVPage(page.name)) { onOpenTV(page.udid) }
                        .controlSize(.small)
                        .fixedSize()
                }
            } else if let onOpenAppleTVSettings, line == PaidOnly.xcodeTVSetup {
                Button(SettingsRow.appleTV.openLabel, action: onOpenAppleTVSettings)
                    .controlSize(.small)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Metrics.paneGutter).padding(.vertical, 8)
    }

    // MARK: - Widths

    /// The Builds table's Tweaks, Status and Actions widths in a table of a
    /// given width, and whether Tweaks shows. When keeps `whenWidth`, and
    /// App, the one column that isn't fixed, takes the rest: the table looks
    /// the same however the window got to its width.
    ///
    /// Where When 160, App 100, Tweaks 100, Status 180 and Actions 170 fit,
    /// App, Tweaks and Actions share the rest equally. Narrower, App keeps
    /// 100 and the room beside the row's buttons gives first, then Tweaks,
    /// then Status, each down to `Columns.narrowest`. Below
    /// `tweaksHidesBelow` Tweaks hides, and App takes its room too.
    struct Columns: Equatable {
        /// Tweaks' width where it shows.
        var tweaks: CGFloat
        var status: CGFloat
        var actions: CGFloat
        /// False in a table narrower than `tweaksHidesBelow`.
        var showsTweaks = true

        /// The widths the table shares the rest from.
        static let start = Columns(tweaks: 100, status: 180, actions: 170)

        /// The least each gives. Actions keeps Install on Mac… and the row's
        /// menu (110.5 points measured) with room to spare, Tweaks a dash,
        /// and Status a status like Built.
        static let narrowest = Columns(tweaks: 40, status: 70, actions: 118)
    }

    /// When's width: a date and time, whole.
    static let whenWidth: CGFloat = 160
    /// App's width wherever the others give way.
    static let appWidth: CGFloat = 100
    /// Where App starts, 10 points under `appWidth`, before it takes the
    /// rest: a table a few points narrower than planned (another macOS's
    /// spacing, a pane a point narrower) narrows App and doesn't scroll
    /// sideways.
    static let appStart: CGFloat = 90
    /// A status wraps to a second line before it's cut: the row is two lines
    /// tall already, the app's name over its version. Every status's whole
    /// text is its tooltip.
    static let statusLines = 2

    /// A build that succeeded, in Status.
    static let builtStatus = "Built"

    /// The narrowest table that shows Tweaks: When, App at `appWidth`, and
    /// Tweaks, Status and Actions at their least (`Columns.narrowest`), 588
    /// points. Measured 2026-12-10: in a 588-point table the rows are 588
    /// points wide with App at 100, and at 587 App gets 99. In a narrower
    /// table, such as 540 beside the sidebar at its widest, Tweaks hides and
    /// nothing else does.
    static let tweaksHidesBelow: CGFloat = Metrics.insetTableChrome(columns: 5) + whenWidth + appWidth
        + Columns.narrowest.tweaks + Columns.narrowest.status + Columns.narrowest.actions

    /// The narrowest Tweaks column that shows a row's names: one short tweak
    /// name, whole. Taken as eleven characters, a one-word name and its .deb
    /// ("example.deb"): measured 2026-12-10 at `AppFont.monoSmall`, it takes
    /// 74.8 points, laid out 75 wide, and is cut at 73. A tweak Graft
    /// downloads is named `<package id>_<version>[_<architecture>].deb`,
    /// almost always longer.
    static let tweaksNamesWidth: CGFloat = 75

    static func columns(tableWidth: CGFloat) -> Columns {
        var columns = Columns.start
        let room = tableWidth - Metrics.insetTableChrome(columns: 5)
        let needed = whenWidth + appWidth + columns.tweaks + columns.status + columns.actions
        if room >= needed {
            // App and Tweaks get a third each, rounded up to a half point,
            // and Actions the rest: the split AppKit's own resizing makes
            // between three columns that share room.
            let extra = room - needed
            let share = (extra / 3 * 2).rounded(.up) / 2
            columns.tweaks += share
            columns.actions += max(0, extra - 2 * share)
            return columns
        }
        var shortfall = needed - room
        let order: [WritableKeyPath<Columns, CGFloat>] = [\.actions, \.tweaks, \.status]
        for width in order {
            let given = min(shortfall, columns[keyPath: width] - Columns.narrowest[keyPath: width])
            columns[keyPath: width] -= given
            shortfall -= given
        }
        columns.showsTweaks = tableWidth >= tweaksHidesBelow
        return columns
    }

    /// What a row's Tweaks cell shows.
    enum TweaksCell: Equatable {
        /// The names (`tweaksSummary`), one line, cut at its end.
        case names(String)
        /// How many, centered: "3", or "—" for none.
        case count(String)
    }

    /// The names in any column at least `tweaksNamesWidth` wide, and
    /// wherever they fit whole. In a narrower column, names that don't fit
    /// whole would be cut short of even a short name (to a letter or two at
    /// 40 points), so the cell shows how many, with the names in its tooltip.
    static func tweaksCell(_ tweaks: [String], columnWidth: CGFloat) -> TweaksCell {
        let names = tweaksSummary(tweaks)
        if columnWidth >= tweaksNamesWidth { return .names(names) }
        if !tweaks.isEmpty, monoSmallWidth(names).rounded(.up) <= columnWidth { return .names(names) }
        return .count(tweaks.isEmpty ? names : "\(tweaks.count)")
    }

    /// `text`'s width at `AppFont.monoSmall`.
    static func monoSmallWidth(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: AppFont.monoSmallNSFont]).width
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
                Text(Self.builtStatus)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textMuted)
                    .lineLimit(Self.statusLines)
                    .help(Self.builtStatus)
            }
        case .nextStep:
            // The person's step (Developer Mode), not a failure: no red.
            HStack(spacing: 6) {
                Circle().fill(Palette.accent).frame(width: 7, height: 7)
                Text(BuildNextStep.historyStatus)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textMuted)
                    .lineLimit(Self.statusLines)
                    .truncationMode(.tail)
                    .help(BuildNextStep.historyStatus)
            }
        case let .failed(line):
            HStack(spacing: 6) {
                Circle().fill(Palette.danger).frame(width: 7, height: 7)
                Text(line)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textMuted)
                    .lineLimit(Self.statusLines)
                    .truncationMode(.tail)
                    .help(line)
            }
        }
    }

    static func tweaksSummary(_ tweaks: [String]) -> String {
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

/// Gives each column header of a table its title as a tooltip, so a header
/// cut short, such as Builds' Tweaks at 40 points, is whole on hover.
/// SwiftUI's `Table` has no tooltip for a header, and AppKit's column has one
/// (`NSTableColumn.headerToolTip`). Drawn behind the table, it finds it in
/// its window by its columns' titles, as the table first draws and again
/// whenever `columns` changes, as the table's columns do with it.
struct TableHeaderTooltips<Widths: Equatable>: NSViewRepresentable {
    /// The table's columns' titles, in order: which table it is.
    let titles: [String]
    /// The table's columns and their widths.
    let columns: Widths

    func makeNSView(context: Context) -> TooltipsView { TooltipsView() }

    func updateNSView(_ view: TooltipsView, context: Context) {
        view.titles = titles
        view.apply()
    }

    final class TooltipsView: NSView {
        var titles: [String] = []

        /// Clicks go to the table in front of it, never here.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        /// Each header's tooltip, its title: on the run loop's next turn,
        /// once the table and its columns are in place, and looked for again
        /// every tenth of a second, `tries` times in all, while they aren't.
        func apply(tries: Int = 6) {
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard let table = self.table() else {
                        guard tries > 1 else { return }
                        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { [weak self] _ in
                            MainActor.assumeIsolated { self?.apply(tries: tries - 1) }
                        }
                        return
                    }
                    for column in table.tableColumns where column.headerToolTip != column.title {
                        column.headerToolTip = column.title
                    }
                }
            }
        }

        /// The table in this view's window whose columns are `titles`.
        private func table() -> NSTableView? {
            guard let root = window?.contentView, !titles.isEmpty else { return nil }
            func tables(in view: NSView) -> [NSTableView] {
                ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(tables(in:))
            }
            return tables(in: root).first { $0.tableColumns.map(\.title) == titles }
        }
    }
}
