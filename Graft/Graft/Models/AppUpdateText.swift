import Foundation

/// Where one app of a running update is (`AppUpdatesStore.Row.phase`).
enum UpdatePhase: Equatable {
    case waiting
    case updatingTweaks
    case getting(String?)
    case building
    case installing
    case done
    case failed
    case notStarted
    case stopped
    /// The plan blocked it ("Developer Mode is off on Example iPad"): not a
    /// failure.
    case blocked(String)
    /// A device's install the run skipped, as its device isn't connected:
    /// the CLI's sentence ("iPad mini isn't connected. Connect it to install
    /// this update."). Not a failure either.
    case skipped(String)
    /// The run ended mid-step with no word on it (a Force Stop, or a CLI
    /// that died): "Didn't finish" (review part 2, #4).
    case unfinished
}

/// What the app says about an app's update (spec 4.2–4.4): the sidebar's one
/// indicator, the pane's line and button, Update All, and the confirmation's
/// and the progress sheet's rows. Pure functions of Plan A's records, so
/// every state is checked without a view (`AppUpdateTextTests`).
enum AppUpdateText {
    // MARK: The sidebar

    /// The one mark a sidebar row carries (never both).
    enum Indicator: Equatable {
        /// "Update": the plan has something Update can do now, a stale
        /// delivery included (that is the offered Build & Install case), on a device
        /// that's there (`isActionable`).
        case update
        /// "Out of date": a stale delivery, when no plan has been read or
        /// the plan has no update. A chip like Update's, which wins when
        /// both apply: an update rebuilds and delivers. An app not sent to a
        /// device yet has no mark (2.3.2): Update leaves it to Build &
        /// Install, which its pane says.
        case outOfDate
    }

    /// The sidebar row's chip (2.4), in place of a bare arrow
    /// (`AppSidebarRow`).
    static let badge = "Update"
    /// What VoiceOver says for the chip.
    static let badgeLabel = "Update available"
    /// The quick plan by hand, which the pane, the sidebar and Settings offer,
    /// with the switch off too (spec §11.4).
    static let checkNow = "Check for updates now"

    static func indicator(plan: UpdatePlanApp?, delivery: DeliveryStateRecord?) -> Indicator? {
        if let plan {
            // Or a change kept while its source couldn't be asked (2.4 F1).
            if plan.showsUpdateChip { return .update }
            // Work that waits for a device that isn't connected, or isn't
            // ready, raises nothing, the stale dot included: a device that
            // was sold or reset would keep it there for good (spec §11.3,
            // devices that are gone). The pane says what waits.
            if plan.hasUpdate { return nil }
        }
        if let delivery, delivery.kind.needsAttention { return .outOfDate }
        return nil
    }

    /// The mark's tooltip: what the update is, and on which devices it
    /// installs (the pane line's headline).
    static func indicatorHelp(_ plan: UpdatePlanApp?) -> String {
        paneLine(plan)?.headline ?? badgeLabel
    }

    /// The chip is a button: it shows the app's page, and opens its update
    /// when the page's Update… would. What VoiceOver says for it, by the
    /// name the sidebar shows: "Update Example+…".
    static func chipLabel(app: String) -> String { "Update \(app)…" }

    /// The chip's tooltip: what the update is (`indicatorHelp`), then what a
    /// click does.
    static func chipHelp(_ plan: UpdatePlanApp?) -> String {
        "\(indicatorHelp(plan)). \(chipAction)"
    }

    /// The chip's tooltip's last sentence: what a click always does. The
    /// page's update line shows the update in every state the chip shows
    /// (`UpdatePlanApp.showsUpdateChip` keeps `hasUpdate`), and Update…
    /// opens it only while it doesn't wait (`AppDetailView.updateOpens`).
    static let chipAction = "Click to see the update."

    /// "for iPhone 15 Pro and iPad mini": who a new build is for, the
    /// headline's last part (D§6.1 item 5). The word keeps the names from
    /// reading as another thing that's available. Nil when only installs are
    /// due, which the headline names already.
    static func installsOn(_ plan: UpdatePlanApp) -> String? {
        guard plan.changesBuild, !plan.installTargets.isEmpty else { return nil }
        return "for \(devices(plan.installTargets))"
    }

    /// The devices' names, as a list.
    static func devices(_ targets: [UpdatePlanApp.Target]) -> String {
        list(targets.map { $0.deviceName ?? "the device" })
    }

    // MARK: The app pane

    struct PaneLine: Equatable {
        /// "Update available: App Store 2026.47.0 · 1 tweak · for iPhone 15
        /// Pro and iPad mini" (D§6.1 item 5); nil when there is only a note to
        /// make.
        let headline: String?
        /// A newer App Store version this Mac can't get, or was refused; a
        /// device that isn't ready; what a quick plan remembers.
        let notes: [String]
        let action: Action?
        /// Each device the update waits for, as it isn't connected, with
        /// its Stop updating.
        var waiting: [Waiting] = []
        /// The installs offered for the person to press, never run by
        /// Update (spec §11.1): one Build & Install per device it's offered
        /// on, to that device.
        var offered: [Offered] = []
        /// A note says to set up the App Store (B5): the line offers Open
        /// App Store settings.
        var opensSettings = false

        enum Action: Equatable {
            /// Update…: the confirmation, then `graft --update`.
            case button(String)

            var title: String {
                switch self {
                case let .button(title): return title
                }
            }
        }

        /// An install offered on one device (spec §11.1): its press picks
        /// that device for the next Build & Install and starts it, so it
        /// installs where the line says, never on the bar's device.
        struct Offered: Equatable, Identifiable {
            let udid: String
            let deviceName: String?
            /// "Build & Install on iPad mini" (`offeredName`): named for its
            /// device even when it's the only one offered, so it's never taken
            /// for the page's own Build & Install (D§5.3 retires "Install
            /// Update"). The button's title and what VoiceOver hears.
            let title: String
            /// What it does (`offeredHelp`).
            let help: String
            var id: String { udid }
        }

        /// A device the update waits for: the CLI's sentence ("iPad mini
        /// isn't connected. Connect it to install this update."), and Stop
        /// updating for it (spec §11.3, devices that are gone).
        struct Waiting: Equatable, Identifiable {
            let udid: String
            let deviceName: String?
            let sentence: String
            /// "Stop updating Example+ on iPad mini".
            let stopTitle: String
            var id: String { udid }
        }
    }

    /// A newer version this copy of Graft can't get (B8), and what it can
    /// do. The CLI's skip is "needs Apple silicon" for an Intel Mac and for
    /// the Intel download on an Apple silicon Mac alike; on the second,
    /// Graft.zip gets it where it opens (macOS 14), so it says so rather than
    /// "This Mac can't" (the re-verify's nit). `mac` nil reads as an Intel Mac.
    static func intelNote(version: String, mac: MacSupport? = nil) -> String {
        guard let mac, mac.isIntelBuildOnAppleSilicon else {
            return "The App Store has \(version). This Mac can't download it: drop a newer decrypted IPA on the IPA "
                + "section."
        }
        return mac.opensAppleSiliconDownload
            ? "The App Store has \(version). Graft's Intel download can't get it: use Graft.zip, or drop a "
                + "newer decrypted IPA on the IPA section."
            : "The App Store has \(version). Graft's Intel download can't get it: drop a newer decrypted IPA "
                + "on the IPA section."
    }

    /// The pane's words for a plan that won't get until the App Store is set
    /// up (`update_plan.setup_missing`), as Get latest says them, or nil for
    /// any other reason.
    static func setUpWords(_ reason: String) -> String? {
        switch reason {
        case CLIContract.Update.decryptionNotSetUp: return AppStoreStore.setUpFirst
        case CLIContract.Update.notSignedIn: return AppStoreStore.signedOutReason
        default: return nil
        }
    }

    /// The pane's line for `plan`. `title`: the app's name as the sidebar
    /// shows it, for Stop updating's words. `mac`: this Mac and download, for
    /// what a newer version it can't get says (`intelNote`).
    static func paneLine(_ plan: UpdatePlanApp?, title: String? = nil, mac: MacSupport? = nil) -> PaneLine? {
        guard let plan else { return nil }
        var notes: [String] = []
        var opensSettings = false
        if !plan.getsFromStore, let to = plan.store.to, let reason = plan.store.skippedReason {
            if reason == CLIContract.Update.needsAppleSilicon {
                notes.append(intelNote(version: to, mac: mac))
            } else if reason.hasPrefix(CLIContract.Update.refusedPrefix) {
                notes.append(reason)
            } else if let words = setUpWords(reason) {
                // B5: the get can't run until the App Store is set up.
                notes.append("The App Store has \(to). " + words)
                opensSettings = true
            }
        }
        // A last answer kept while its source couldn't be asked (2.4 F1), on
        // a line of its own: Update won't get it now.
        notes += carriedLines(plan)
        // A deliberate Re-install of an older build, or an install that
        // couldn't be found on the device (spec §11.1): no badge, and its own
        // line, with a Build & Install per device it's offered on, to that
        // device. With several devices, it says which.
        if plan.manualInstall, !plan.hasUpdate, let offered = offeredInstalls(plan) {
            return PaneLine(headline: offered.headline, notes: offered.notes + notes, action: nil,
                            offered: offered.buttons, opensSettings: opensSettings)
        }
        guard plan.hasUpdate else {
            return notes.isEmpty ? nil
                : PaneLine(headline: nil, notes: notes, action: nil, opensSettings: opensSettings)
        }
        // A device block is advisory (review S3): the plan that found it may
        // be the quick one, which only guesses at the phone. Update stays
        // offered, and the confirmation's full plan decides.
        let blocked = plan.blockedTargets.compactMap(\.blockedReason)
        notes += blocked
        if blocked.isEmpty, plan.waitingTargets.isEmpty, let reason = plan.blockedReason { notes.append(reason) }
        // What a quick plan remembers about each device ("Developer Mode was
        // off…"): information, never a block.
        for note in [plan.readinessNote] + plan.targets.map(\.readinessNote) {
            if let note, !notes.contains(note) { notes.append(note) }
        }
        var parts: [String] = []
        if plan.getsFromStore, let to = plan.store.to { parts.append("App Store \(to)") }
        let tweaks = plan.tweakUpdates.count
        if tweaks > 0 { parts.append(tweaks == 1 ? "1 tweak" : "\(tweaks) tweaks") }
        // From a source that isn't verified (2.3.1 A1): the confirmation asks.
        // One kept from the last check has nothing to confirm yet.
        let toConfirm = plan.runnableUnconfirmedTweaks.count
        if toConfirm > 0 { parts.append(toConfirm == 1 ? "1 tweak to confirm" : "\(toConfirm) tweaks to confirm") }
        if parts.isEmpty {
            let due = [plan.installTargets, plan.waitingTargets, plan.blockedTargets].first { !$0.isEmpty } ?? []
            parts.append("the latest build isn't on \(due.isEmpty ? "the device" : devices(due)) yet")
        } else if let installsOn = installsOn(plan) {
            // Where a new build goes (spec §11.3), on the same line.
            parts.append(installsOn)
        }
        let name = title ?? plan.displayName ?? plan.app
        let waiting = plan.waitingTargets.map { target in
            PaneLine.Waiting(udid: target.udid, deviceName: target.deviceName, sentence: target.waiting ?? "",
                             stopTitle: stopUpdatingTitle(app: name, device: target.deviceName))
        }
        // Only devices that aren't connected need it: nothing could run, so
        // no button. A blocked device keeps it (advisory, above).
        // A kept change's chip has it too (2.4 F1): the confirmation asks
        // the App Store again.
        let offersUpdate = !plan.installTargets.isEmpty || !plan.blockedTargets.isEmpty || plan.needsConfirmation
            || plan.showsUpdateChip
        return PaneLine(headline: "Update available: " + parts.joined(separator: " · "), notes: notes,
                        action: offersUpdate ? .button(buttonTitle) : nil,
                        waiting: waiting, opensSettings: opensSettings)
    }

    /// The offered installs: each reason, once, with the devices it's about
    /// when the app is on several (the first is the headline, the rest
    /// notes), and a button per device, named for it.
    private static func offeredInstalls(_ plan: UpdatePlanApp)
        -> (headline: String, notes: [String], buttons: [PaneLine.Offered])? {
        let targets = plan.targets.filter(\.manualInstall)
        var reasons: [String] = []
        for target in targets {
            if let reason = target.installSkippedReason, !reasons.contains(reason) { reasons.append(reason) }
        }
        if reasons.isEmpty, let reason = plan.installSkippedReason { reasons.append(reason) }
        let lines = reasons.map { reason in
            let about = targets.filter { $0.installSkippedReason == reason }
            guard plan.targets.count > 1, !about.isEmpty else { return sentence(reason) }
            return "\(sentence(reason)) (\(devices(about)))"
        }
        guard let headline = lines.first else { return nil }
        let buttons = targets.map { target in
            PaneLine.Offered(udid: target.udid, deviceName: target.deviceName,
                             title: offeredName(device: target.deviceName),
                             help: offeredHelp(device: target.deviceName))
        }
        return (headline, Array(lines.dropFirst()), buttons)
    }

    /// An offered install's name with its device: "Build & Install on iPad
    /// mini". Its button's title, so it isn't taken for the page's own Build
    /// & Install.
    static func offeredName(device: String?) -> String {
        "Build & Install on \(device ?? "the device")"
    }

    /// An offered install's tooltip: a Build & Install to its device, which
    /// it chooses for that build (spec §11.1, §11.5).
    static func offeredHelp(device: String?) -> String {
        let chooses = device.map { "Graft chooses \($0)" } ?? "Graft chooses it"
        return "Build & Install on \(device ?? "the device"): \(chooses) for that build. "
            + "Update doesn't install it on its own."
    }

    /// "Stop updating Example+ on iPad mini": the waiting device's action,
    /// on the pane's menu and the confirmation's row.
    static func stopUpdatingTitle(app: String, device: String?) -> String {
        "Stop updating \(app) on \(device ?? "this device")"
    }

    /// The name of the menu that holds a waiting device's Stop updating.
    static func waitingMenuName(device: String?) -> String {
        "Options for \(device ?? "this device")"
    }

    /// The pane's Update button's tooltip (review S6): where it installs,
    /// and that the device picked for the next Build & Install doesn't apply.
    static func buttonHelp(_ plan: UpdatePlanApp) -> String {
        let due = plan.installTargets.isEmpty ? plan.blockedTargets : plan.installTargets
        let via = !due.isEmpty && due.allSatisfy(\.deliversToLiveContainer) ? " via LiveContainer" : ""
        return "Installs on \(due.isEmpty ? "each device" : devices(due))\(via): each device that has the app and needs the update. "
            + "The device chosen for the next Build & Install doesn't apply to Update."
    }

    /// `text` with its first letter capitalized, for a reason the CLI words
    /// to follow a colon.
    static func sentence(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    /// The pane line's button (D§5.3): Update… opens the confirmation,
    /// whatever the update holds.
    static let buttonTitle = "Update…"

    // MARK: Update All

    /// The apps Update All offers, in sidebar order: every app Update can do
    /// something for now (`isActionable`), as the sidebar marks them. Work
    /// that waits for a device isn't counted (spec §11.3).
    static func offered(_ plans: [String: UpdatePlanApp], order: [String]) -> [String] {
        order.filter { plans[$0]?.isActionable == true }
    }

    static func updateAllTitle(count: Int) -> String { "Update all (\(count))" }

    // MARK: The confirmation

    static let checking = "Checking each app and its devices…"

    struct ConfirmRow: Equatable, Identifiable {
        let app: String
        let title: String
        /// The version and each tweak.
        let changes: [String]
        /// "also used by …" for each shared tweak.
        let alsoUsed: [String]
        /// Steps that won't run, with why.
        let skipped: [String]
        /// A line per device it installs on, waits for, or is blocked on
        /// (spec §11.3), in the plan's order.
        var targets: [TargetLine] = []
        /// The app's own block, said only when no device says why.
        let blocked: String?
        /// What the plan says about the phone, for information
        /// (`readinessNote`).
        var readinessNote: String? = nil
        /// Each tweak update whose source isn't verified: shown with why,
        /// and run only once its "Trust this source" is on (2.3.1 A1).
        var trust: [TrustLine] = []
        /// Each change whose source couldn't be asked now, kept from the
        /// last check (2.4 F1): never among `changes`, as this update won't
        /// get it (`carriedLines`).
        var carried: [String] = []
        var id: String { app }
    }

    /// A tweak update the person has to confirm: "A Tweak 1.0 → 1.1 from
    /// repo.example.com", why it isn't verified, and its toggle's name for
    /// VoiceOver.
    struct TrustLine: Equatable, Identifiable {
        let filename: String
        let line: String
        let reason: String
        let toggleName: String
        var id: String { filename }
    }

    static let trustTitle = "Trust this source"
    static let trustHelp = "Graft can't verify this download. It updates the tweak only if you turn this on."

    /// Where a tweak comes from, as a row says it: a URL's host, else what
    /// the CLI calls it ("canister repository examplerepo").
    static func sourceName(_ source: String) -> String {
        if let url = URL(string: source), let host = url.host(), !host.isEmpty { return host }
        return source
    }

    /// What a tweak's line adds when its source lists no SHA-256 for it.
    static let noChecksum = "no checksum"

    /// "A Tweak 1.0 → 1.1 from repo.example.com", and "(no checksum)" after it
    /// when its source lists none (2.3.2 S2): confirmed or trusted, its yes
    /// binds only the URL, and the person should know. `checksumNote` false
    /// leaves that to a line that says it already.
    static func tweakLine(_ tweak: UpdatePlanApp.TweakChange, checksumNote: Bool = true) -> String {
        let change = "\(tweak.name ?? tweak.filename) \(tweak.from ?? "?") → \(tweak.to ?? "?")"
        let line = tweak.source.map { "\(change) from \(sourceName($0))" } ?? change
        return checksumNote && tweak.lacksChecksum ? "\(line) (\(noChecksum))" : line
    }

    static func trustLine(_ tweak: UpdatePlanApp.TweakChange) -> TrustLine {
        let source = tweak.source.map(sourceName) ?? "its source"
        let reason = tweak.unverifiedReason ?? "its source isn't known"
        // The CLI's reason names the missing checksum when that's why it
        // isn't verified; said once, not twice.
        return TrustLine(filename: tweak.filename,
                         line: tweakLine(tweak, checksumNote: !reason.contains(noChecksum)),
                         reason: "Not verified (\(reason))",
                         toggleName: "Trust \(source) for \(tweak.name ?? tweak.filename)")
    }

    /// One device of a confirmation's row: "Example+ → iPhone 15 Pro via
    /// LiveContainer", then "Example+ → iPad mini via LiveContainer" (each
    /// line names its app), and what happens there.
    struct TargetLine: Equatable, Identifiable {
        let udid: String
        let line: String
        let status: Status
        /// What a quick plan remembers about this device.
        var note: String? = nil
        var id: String { udid }

        enum Status: Equatable {
            /// It installs here; a LiveContainer install says so on its line.
            case installs
            /// It isn't connected: the CLI's sentence, and Stop updating.
            case waiting(String, stopTitle: String)
            /// It's connected but not ready: why.
            case blocked(String)

            /// Whether its words are something to fix, in warn-orange. A
            /// device that isn't connected is only waiting for it: dim
            /// (2.3.2).
            var isTrouble: Bool {
                if case .blocked = self { return true }
                return false
            }
        }
    }

    /// What an App Store download says: "App Store 1.0 → 2.0".
    static func storeChange(_ app: UpdatePlanApp, to: String) -> String {
        "App Store \(app.store.from ?? "nothing staged") → \(to)"
    }

    /// A change kept from the last check while its source couldn't be asked
    /// (2.4 F1), on a line of its own: a run makes its own plan, and can't
    /// get it until the source answers.
    static func carriedLines(_ app: UpdatePlanApp) -> [String] {
        var lines: [String] = []
        if app.carriedStore, app.getsFromStore, let to = app.store.to {
            lines.append("\(storeChange(app, to: to)): couldn't reach the App Store; Update downloads it when the App Store responds")
        }
        for tweak in app.tweaks where app.carriedTweaks.contains(tweak.filename) && !tweak.unchecked && tweak.to != nil {
            // One that waits for the person's OK waits for canister.me first.
            let then = tweak.confirmed ? "Update downloads it when canister.me responds" : "confirm it when canister.me responds"
            lines.append("\(tweakLine(tweak)): couldn't reach canister.me; \(then)")
        }
        return lines
    }

    /// Why a tweak couldn't be checked, on its row (2.4 F1): canister.me's
    /// unusable answer, or a repo index over a day old.
    static func uncheckedLine(_ tweak: UpdatePlanApp.TweakChange) -> String {
        let name = tweak.name ?? tweak.filename
        if let why = tweak.lookupError { return "\(name): couldn't check: \(why)" }
        if tweak.staleIndex { return "\(name): couldn't check: its repo's index is over a day old" }
        return "\(name): couldn't check"
    }

    /// One row per app with something to update, ready or not.
    static func confirmRows(_ plan: UpdatePlanRecord, names: [String: String]) -> [ConfirmRow] {
        plan.apps.filter(\.hasUpdate).map { app in
            var changes: [String] = []
            // A change kept from the last check isn't part of this update:
            // it's on its own line (`carried`).
            if app.getsFromStore, !app.carriedStore, let to = app.store.to {
                changes.append(storeChange(app, to: to))
            }
            var alsoUsed: [String] = []
            for tweak in app.runnableTweakUpdates {
                changes.append(tweakLine(tweak))
                if let line = alsoUsedLine(tweak, names: names) { alsoUsed.append(line) }
            }
            var skipped: [String] = []
            if !app.getsFromStore, let reason = app.store.skippedReason {
                // A refusal is a sentence that names its version already.
                if reason.hasPrefix(CLIContract.Update.refusedPrefix) {
                    skipped.append(reason)
                } else {
                    skipped.append(app.store.to.map { "App Store \($0): \(reason)" } ?? "App Store: \(reason)")
                }
            }
            for tweak in app.tweaks where tweak.unchecked {
                skipped.append(uncheckedLine(tweak))
            }
            let title = app.displayName ?? names[app.app] ?? app.app
            let targets = targetLines(app, title: title)
            return ConfirmRow(
                app: app.app, title: title, changes: changes, alsoUsed: alsoUsed, skipped: skipped,
                targets: targets, blocked: targets.isEmpty ? app.blockedReason : nil,
                readinessNote: app.readinessNote, trust: app.runnableUnconfirmedTweaks.map(trustLine),
                carried: carriedLines(app)
            )
        }
    }

    /// The devices of one app's row: each it installs on, waits for or is
    /// blocked on, in the plan's order. A device that's current and has
    /// nothing coming isn't listed.
    static func targetLines(_ app: UpdatePlanApp, title: String) -> [TargetLine] {
        let listed = app.targets.filter { $0.isReady ? $0.install : true }
        return listed.map { target in
            let status: TargetLine.Status
            if let waiting = target.waiting {
                status = .waiting(waiting, stopTitle: stopUpdatingTitle(app: title, device: target.deviceName))
            } else if let blocked = target.blockedReason {
                status = .blocked(blocked)
            } else {
                status = .installs
            }
            let via = target.deliversToLiveContainer ? " · import in LiveContainer" : ""
            let line = "\(title) → \(target.deviceName ?? "the device")\(via)"
            return TargetLine(udid: target.udid, line: line, status: status, note: target.readinessNote)
        }
    }

    static func alsoUsedLine(_ tweak: UpdatePlanApp.TweakChange, names: [String: String]) -> String? {
        guard !tweak.alsoAffects.isEmpty else { return nil }
        let who = list(tweak.alsoAffects.map { names[$0] ?? $0 })
        let need = tweak.alsoAffects.count == 1 ? "it will need an install" : "they will need an install"
        return "also used by \(who): \(need) afterward"
    }

    /// Every app outside the run that shares a tweak it updates, once each.
    static func affected(_ plan: UpdatePlanRecord) -> [String] {
        var seen: [String] = []
        for app in plan.apps where app.isActionable {
            for tweak in app.runnableTweakUpdates {
                for name in tweak.alsoAffects where !seen.contains(name) { seen.append(name) }
            }
        }
        return seen
    }

    static func alsoInstallTitle(_ names: [String]) -> String { "Also install \(list(names)) now" }

    /// The confirmation when its full plan finds nothing to update (Try
    /// Again after it was fixed meanwhile, say).
    static let nothingLeft = "No updates remaining"
    static let done = "Done"

    /// Update, Update 3 Apps, or Done when nothing can run.
    static func confirmButton(count: Int) -> String {
        switch count {
        case 0: return done
        case 1: return "Update"
        default: return "Update \(count) apps"
        }
    }

    // MARK: The progress sheet

    static func phaseText(_ phase: UpdatePhase) -> String {
        switch phase {
        case .waiting: return "Waiting"
        case .updatingTweaks: return "Updating tweaks"
        case let .getting(version): return version.map { "Downloading \($0)" } ?? "Downloading from the App Store"
        case .building: return "Building"
        case .installing: return "Installing"
        case .done: return "Done"
        case .failed: return "Failed"
        case .notStarted: return "Not started"
        case .stopped: return "Stopped"
        case .unfinished: return "Didn't finish"
        case let .blocked(reason): return "Can't install: \(reason)"
        case let .skipped(sentence): return sentence
        }
    }

    /// What the sheet says once Stop is pressed.
    static func stoppingText(_ stopping: UpdateStoppingRecord?) -> String {
        guard let stopping else { return "Stopping…" }
        if stopping.step == CLIContract.Update.stepTweaks { return "Finishing the tweak update, then stopping…" }
        return "Finishing the install, then stopping…"
    }

    /// What the quit says while it waits for the step a Stop deferred to
    /// (spec 4.5, `TerminationHold.finishing`). `deviceName`: where the
    /// install goes, when the plan said.
    static func quittingText(_ stopping: UpdateStoppingRecord, deviceName: String?) -> String {
        if stopping.step == CLIContract.Update.stepTweaks { return "Finishing the tweak update, then quitting…" }
        return "Finishing the install\(deviceName.map { " on \($0)" } ?? ""), then quitting…"
    }

    static func phase(for end: UpdateAppEndRecord) -> UpdatePhase {
        if end.ok { return .done }
        if end.stopped { return .stopped }
        if end.error == CLIContract.Update.notStarted { return .notStarted }
        return .failed
    }

    static func leftText(_ left: [String]) -> String? {
        let words = left.map { step -> String in
            switch step {
            case CLIContract.Update.stepTweaks: return "its tweak updates"
            case CLIContract.Update.stepGet: return "the App Store download"
            case CLIContract.Update.stepBuild: return "the build and install"
            case CLIContract.Update.stepInstall: return "the install"
            default: return step
            }
        }
        return words.isEmpty ? nil : "Remaining: \(list(words))."
    }

    /// An app's line once its update has ended. `blocked`: the plan's reason
    /// it couldn't run, which is said in place of a failure.
    static func resultLine(
        _ end: UpdateAppEndRecord, deviceName: String?, liveContainer: Bool, blocked: String? = nil
    ) -> String {
        if end.ok {
            return liveContainer ? "Open LiveContainer on \(deviceName ?? "the device") to import it" : "Installed"
        }
        if let blocked { return phaseText(.blocked(blocked)) }
        let why: String? = end.stopped || end.error == CLIContract.Update.notStarted ? nil : end.error
        // A sentence of its own before "Remaining", whatever the CLI ended it with.
        let said = why.map { $0.hasSuffix(".") ? $0 : $0 + "." }
        return [said, leftText(end.left)].compactMap { $0 }.joined(separator: " ")
    }

    /// An app's own line once its update has ended, beside its devices'
    /// (spec §11.3): what failed that no device says, a get or a build, and
    /// what's left of it. Nil when every device says it all.
    static func appResultLine(_ end: UpdateAppEndRecord) -> String? {
        guard !end.ok else { return nil }
        let why: String? = end.stopped || end.error == CLIContract.Update.notStarted ? nil : end.error
        let own = why.flatMap { error in end.targets.contains { $0.error == error } ? nil : error }
        let said = own.map { $0.hasSuffix(".") ? $0 : $0 + "." }
        let left = leftText(end.left.filter { $0 != CLIContract.Update.stepInstall })
        let line = [said, left].compactMap { $0 }.joined(separator: " ")
        return line.isEmpty ? nil : line
    }

    /// A device's line once its install has ended: where to import it, or
    /// what failed and what's left.
    static func targetResultLine(_ end: UpdateAppEndRecord.Target, deviceName: String?, liveContainer: Bool) -> String? {
        // Waiting for its device: the phase says the sentence already.
        if end.waiting { return nil }
        if end.ok {
            return liveContainer ? "Open LiveContainer on \(deviceName ?? "the device") to import it" : "Installed"
        }
        let said = end.error.map { $0.hasSuffix(".") ? $0 : $0 + "." }
        let line = [said, leftText(end.left)].compactMap { $0 }.joined(separator: " ")
        return line.isEmpty ? nil : line
    }

    /// A device's phase from its result: a device not reached (no error,
    /// its install left: a Stop, or a failure before it) wasn't started.
    /// The same result for one whose install began (`installBegan`: its
    /// `update-step` `install` started and never ended) is one Stop Now
    /// canceled: it was stopped, not "Not started" (2.3.1 §3.3). One that
    /// went away during the run waits for it (review part 2, #9): the
    /// CLI's sentence, with no Try Again, as one not connected from the
    /// start.
    static func targetPhase(_ end: UpdateAppEndRecord.Target, installBegan: Bool = false) -> UpdatePhase {
        if end.waiting { return .skipped(end.error ?? waitingFallback(end.deviceName)) }
        if end.ok { return .done }
        if end.error == nil, end.left.contains(CLIContract.Update.stepInstall) {
            return installBegan ? .stopped : .notStarted
        }
        return .failed
    }

    /// The waiting sentence, for a CLI that sent none.
    static func waitingFallback(_ deviceName: String?) -> String {
        "\(deviceName ?? "The device") isn't connected. Connect it to install this update."
    }

    /// A device's row under its app in the progress sheet.
    static func deviceLabel(_ deviceName: String?) -> String { "→ \(deviceName ?? "the device")" }

    /// The name of a device's own Try Again.
    static func tryAgainName(app: String, device: String?) -> String {
        "Try again: \(app) on \(device ?? "the device")"
    }

    /// The transcript's line for a step, in plain words, with the app by the
    /// name the sidebar shows (`title`, else config.yaml's key) and its
    /// device for an install: "→ Example+: Installing on Example iPad". The
    /// shared tweak step has no app, and is named once: "→ Updating tweaks:
    /// 1 tweak". Never the config key and the CLI's raw step name ("→
    /// example: install"), which the 2.3.2 review found in the log.
    static func logLines(_ step: UpdateStepRecord, title: String? = nil) -> [LogLine] {
        let device = step.deviceName.map { " on \($0)" } ?? ""
        let start: String
        let skipped: String
        if let app = step.app {
            let name = title ?? app
            start = "→ \(name): " + doing(step) + device
            skipped = "  \(name): \(skippedStep(step.step))\(device) skipped"
        } else {
            start = "→ " + doing(step, detailAfterColon: true)
            skipped = "  \(skippedStep(step.step)) skipped"
        }
        let key = "\(step.app ?? "")|\(step.step)|\(step.udid ?? "")"
        switch step.status {
        case CLIContract.Update.statusStart:
            return [LogLine(kind: .arrow, text: start, step: key, detail: step.detail)]
        case CLIContract.Update.statusEnd:
            // An end that succeeded turns its → line into ✓ in place, and one
            // that carries an error turns it into a failure line that keeps
            // the error (`UpdateLog.flush`, which decides: a download's end
            // names the version it staged, which is no error). The text here
            // stands for an end with no → line before it.
            let failed = step.detail.flatMap { $0.isEmpty ? nil : $0 }
            // A device that isn't connected waits, as the sheet's rows say:
            // its install's end, or a build's end with none connected.
            if let sentence = failed,
               step.waiting || (step.step == CLIContract.Update.stepBuild && sentence == CLIContract.Update.noneConnected) {
                let who = step.app.map { "\(title ?? $0): " } ?? ""
                return [LogLine(kind: .dim, text: "  \(who)\(sentence)", step: key, detail: sentence, waiting: true)]
            }
            let named = step.app.map { "\(title ?? $0): \(skippedStep(step.step))\(device)" } ?? skippedStep(step.step)
            return [LogLine(kind: failed == nil ? .ok : .warn, text: failed.map { "✗ \(named): \($0)" } ?? "✓" + start.dropFirst(),
                            step: key, detail: step.detail, failure: failed)]
        case CLIContract.Update.statusSkipped:
            return [LogLine(kind: .dim, text: skipped + (step.detail.map { ": \($0)" } ?? ""))]
        default:
            return []
        }
    }

    /// A step starting, in plain words, with its detail where it reads:
    /// "Downloading 2.0 from the App Store", "Building for Example iPhone",
    /// "Updating tweaks: 1 tweak". A step this copy doesn't know keeps its
    /// own name.
    private static func doing(_ step: UpdateStepRecord, detailAfterColon: Bool = false) -> String {
        let detail = step.detail.flatMap { $0.isEmpty ? nil : $0 }
        switch step.step {
        case CLIContract.Update.stepGet:
            return detail.map { "Downloading \($0) from the App Store" } ?? "Downloading from the App Store"
        case CLIContract.Update.stepBuild:
            // The build's detail is the device it builds for first; an
            // install names its own.
            return "Building" + (detail.map { " for \($0)" } ?? "")
        case CLIContract.Update.stepInstall:
            return "Installing" + (step.deviceName == nil ? (detail.map { " \($0)" } ?? "") : "")
        case CLIContract.Update.stepTweaks:
            return "Updating tweaks" + (detail.map { ": \($0)" } ?? "")
        default:
            return step.step + (detail.map { detailAfterColon ? ": \($0)" : " \($0)" } ?? "")
        }
    }

    /// A skipped step, named: "The install on Example iPad skipped: up to
    /// date".
    private static func skippedStep(_ step: String) -> String {
        switch step {
        case CLIContract.Update.stepGet: return "App Store download"
        case CLIContract.Update.stepBuild: return "Build"
        case CLIContract.Update.stepInstall: return "Install"
        case CLIContract.Update.stepTweaks: return "Tweak updates"
        default: return step
        }
    }

    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + ", and " + items[items.count - 1]
        }
    }
}
