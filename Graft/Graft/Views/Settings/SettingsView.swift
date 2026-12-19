import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    @State private var showPasswordSheet = false
    /// ContentView's, not a second one. A private instance was torn down with
    /// the pane on every section change, so `hasLoaded` reset and `--devices`
    /// was re-spawned on each entry — on top of the `--settings` and `--check`
    /// runs that entry already triggers — and the picker could never be
    /// refreshed from the Devices tab while Settings was open.
    @ObservedObject var devicesStore: DevicesStore
    /// ContentView's, shared with the app pane's "Get latest from App Store".
    @PassedThrough var appStore: AppStoreStore
    /// `ConfigStore.account`, the one answer every pane gates on. Nil until
    /// the app list has loaded, and nil disables nothing (`AccountMode`).
    let account: AccountMode?
    /// Settings › Account's flows. Nil hides the account buttons, which only
    /// tests of other sections do.
    @ObservedOptionalObject var accountSetup: AccountSetupStore? = nil
    /// The apps, for the account sheet's Switch all to LiveContainer, after
    /// a switch to a free Apple ID (`AccountSetupView.config`), which
    /// observes them there. Nil offers no button, which only tests of other
    /// sections do.
    @PassedThrough var config: ConfigStore? = nil
    /// What to re-read once a run that may have changed the account has
    /// finished (`ContentView.afterAccountChange`). Handed to the store
    /// (`onAccountRunFinished`), which outlives this pane, so a run that ends
    /// after the user has left Settings still re-reads.
    var onAccountChanged: () async -> Void = {}
    /// A build is running (`ConfigStore.buildingApp`): it signs with the
    /// account, so the account isn't changed under it.
    var isBuilding: Bool = false
    /// The update switches. Nil hides Updates, which only tests of other
    /// sections do.
    @ObservedOptionalObject var updates: UpdateStore? = nil
    /// The apps' update check's switch, and Check for updates now. Nil hides
    /// them, which only tests of other sections do.
    @ObservedOptionalObject var appUpdates: AppUpdatesStore? = nil
    /// Settings › Apple TV's Add Apple TV…: opens the pairing sheet
    /// (`ContentView.addingAppleTV`). Nil hides the button, which only tests
    /// of other sections do.
    var onAddAppleTV: (() -> Void)? = nil
    /// Settings › Other's Command-line tool row: this app's link, which
    /// `ContentView` passes in a release build (`CommandLineToolSection.isOffered`);
    /// nil hides the row, as a Debug build has no `Contents/Helpers/graft` to
    /// link. A test hands in a context over a fake file system.
    var commandLineTool: CommandLineTool.Context? = nil
    /// The account sheet's Copy UDID and Open developer.apple.com, on its
    /// review (`AccountSetupView`): `ContentView` passes `GraftApp`'s, the
    /// general pasteboard and the browser; the defaults copy and open
    /// nothing.
    var pasteboard: NSPasteboard? = nil
    var openPortal: @MainActor (URL) -> Void = { _ in }
    /// A free Apple ID's Apple TV through Xcode, for Settings › Apple TV
    /// (`AppleTVSettingsSection.xcodeTV`): `ContentView`'s store. Nil, in a
    /// test of something else, keeps that row paid-only, as before. Only
    /// handed on: the row observes it.
    @PassedThrough var xcodeTV: XcodeTVStore? = nil
    @State private var showAccountSheet = false
    @State private var confirmingSwitchToFree = false
    /// The account sheet's Switch all to LiveContainer is running
    /// (`AccountSetupView.onSwitchingAll`).
    @State private var switchingAll = false
    /// Checks' Show: every row, passing ones too. Failing rows always show.
    @State private var showsAllChecks = false
    /// Folders' Show paths.
    @State private var showsPaths = false
    /// The page's laid-out height (`PageHeight`), which keeps a landed-on
    /// row in view while what's above it loads.
    @State private var pageHeight: CGFloat = 0
    /// The row VoiceOver's focus is on, of those a button elsewhere opens
    /// Settings at: set as the page lands on one (`land(on:)`), so the row
    /// that's highlighted is the one VoiceOver reads. A plain navigation
    /// moves nothing.
    @AccessibilityFocusState private var voiceOverRow: SettingsRow?
    /// The row the page gives VoiceOver's focus to, as it lands on it
    /// (`moveVoiceOver(to:)`). `ContentView` passes nothing; a test
    /// listens. With VoiceOver off, as in a test run, SwiftUI keeps no
    /// accessibility focus: the state stays nil after it's set, and only
    /// the window reads as focused (measured 2026-12-10).
    var onVoiceOverFocus: (SettingsRow) -> Void = { _ in }

    /// The groups' titles, in the page's order (D§6.3).
    static let checksTitle = "Checks"
    static let accountTitle = "Account and signing"
    static let buildsTitle = "Builds"
    static let otherTitle = "Other"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // `groupGap`, not `sectionGap`: each group spends ~14pt between
                // its own title and its first card, so at 16 the space separating
                // the groups was no larger than the space inside one.
                VStack(alignment: .leading, spacing: Metrics.groupGap) {
                    if let parseError = store.parseError {
                        parseErrorNotice(parseError)
                    }
                    checksSection
                    accountSection
                    // Its cards show a landing there, its title outside it.
                    AppStoreSettingsSection(store: appStore, highlighted: store.highlightedRow)
                    buildsSection
                    if let updates {
                        UpdatesSection(updates: updates, appUpdates: appUpdates)
                    }
                    otherSection
                    footer
                }
                .padding(Metrics.paneGutter)
                .background(GeometryReader { page in
                    Color.clear.preference(key: PageHeight.self, value: page.size.height)
                })
                // The landing rows' elements that take VoiceOver's focus
                // (`settingsRowFocus`).
                .environment(\.settingsFocus, $voiceOverRow)
            }
            // A row a button elsewhere asked for (`SettingsStore.requestedRow`),
            // whether this page was showing or just opened: scrolled into
            // view, then highlighted for a moment. Taken once.
            .task(id: store.requestedRow) {
                guard let row = store.requestedRow else { return }
                // The rows drawn from the settings read wait for it, for up
                // to a second: while it's out, their group says "Couldn't
                // read your settings.", and the page grows when they come.
                for _ in 0..<20 where store.settings == nil {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                // The page's layout, so the row has a place to go.
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                proxy.scrollTo(row, anchor: Self.landingAnchor)
                store.land(on: row)
                moveVoiceOver(to: row)
            }
            // What loads as the page opens (the settings read, App Store
            // sign-in, the device list) can grow the page above the row:
            // while it's highlighted, it's kept in view.
            .onPreferenceChange(PageHeight.self) { pageHeight = $0 }
            .onChange(of: pageHeight) { _ in
                if let row = store.highlightedRow { proxy.scrollTo(row, anchor: Self.landingAnchor) }
            }
        }
        .background(Palette.bg)
        // Leaving Settings ends a landing, a highlight or a row still asked
        // for: coming back by the sidebar shows none.
        .onDisappear { store.endHighlight() }
        .navigationTitle("Settings")
        // The pane's error channel for what has no line of its own: Check
        // again, the password sheet, the switch to a free Apple ID, and the
        // reads `ContentView` starts. A Save's failure, and a picker's or the
        // stepper's, is a line under its own controls (D§6.3), not this.
        //
        // Titled for the channel, not for the save: the checks and the
        // password sheet report here, and "Couldn't save your settings" over a
        // failed `--check` names an operation the user never started.
        .alert("Settings", isPresented: $store.lastError.isPresent()) {
            Button("OK", role: .cancel) { store.lastError = nil }
        } message: {
            Text(store.lastError ?? "")
        }
        // Reseed when the store re-reads — `reseedDraftIfIdle` is a no-op
        // while the user has edits pending, so a background refresh cannot
        // discard what they were halfway through typing.
        .onChange(of: store.settings) { _ in store.reseedDraftIfIdle() }
        .task {
            accountSetup?.onAccountRunFinished = onAccountChanged
            store.reseedDraftIfIdle()
            // Populates the device picker's names; it renders the saved UDID
            // regardless, so a failed scan costs a label, not the setting.
            if !devicesStore.hasLoaded {
                _ = try? await devicesStore.load()
            }
        }
        .sheet(isPresented: $showPasswordSheet) {
            P12PasswordSheet(isSaving: store.isRunning) { password in
                do {
                    try await store.setP12Password(password)
                    try await store.runChecks()
                } catch {
                    store.lastError = error.localizedDescription
                }
            }
        }
    }

    /// VoiceOver's focus to `row`, which the page has just landed on and
    /// highlighted (`voiceOverRow`), said to `onVoiceOverFocus`.
    private func moveVoiceOver(to row: SettingsRow) {
        voiceOverRow = row
        onVoiceOverFocus(row)
    }

    /// Where a landed-on row sits in the page's visible part: its middle, so
    /// it's whole, with the rows around it in view. A row near either end of
    /// the page stops where the page does, still whole.
    static let landingAnchor = UnitPoint.center

    /// The page's height, as it lays out: `PageHeight` changes when
    /// something loads.
    private struct PageHeight: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
    }

    /// A picker or the stepper changed: show `value`, write it, and re-read
    /// the device list when that changed a default
    /// (`writeAndRescanIfDefaultMoved`). Like `SettingsStore.apply`, it can
    /// return before `value` is written: while another call's writes run,
    /// that call writes it, and re-reads the list.
    func apply(_ value: SettingsStore.AtOnce) async {
        store.change(value)
        await Self.writeAndRescanIfDefaultMoved(store, devicesStore)
    }

    /// Write what the pickers and the stepper asked for
    /// (`SettingsStore.writeWanted`), and re-read the device list when that
    /// changed the default device or the default Apple TV. Every control that
    /// applies at once ends in this, the Apple TV row's included.
    ///
    /// **Why the write is not enough on its own.** The surfaces that name the
    /// default phone don't read `SettingsStore.settings`, which a write
    /// replaces from its own answer: they read `DeviceRecord.isDefault`, from
    /// the `--devices` event, and nothing else re-runs `--devices` when the
    /// setting is written. The write touches `settings` and the preflight and
    /// nothing else, this pane's `.task` is gated on `hasLoaded` so re-entering
    /// Settings does not rescan, and `DevicesStore.hasMoved` escalates the 5s
    /// poll only for a changed udid set or transport — `is_default` is not
    /// compared, so the poll never notices this.
    ///
    /// What that left is a loop closed on itself, through the control the app
    /// pane's build-target bar puts on screen for exactly this: amber "Nothing
    /// is set as the default device", Change, pick a phone, back to the app
    /// pane — same amber sentence, same tooltip telling the user to go to
    /// Settings. It self-healed only on a plug/unplug, the device pane's
    /// Refresh, or the Refresh inside the build-options popover. The device
    /// page's Default chip (`DeviceDetailView` → `DeviceHeader`) reads the
    /// same `isDefault` and had the same gap, which is a regression against
    /// `master`, where `ContentView` passed `settings?.defaultDeviceUDID` into
    /// that pane. The Apple TV's default marks its row too (2.6).
    ///
    /// **Here rather than in `SettingsStore`.** The store would have to hold a
    /// `DevicesStore` to do this, and this pane already holds both; keeping it
    /// in the view leaves the two stores independent of each other.
    ///
    /// **`load()`, not `invalidate()` + `load()`.** `invalidate()` clears
    /// `hasLoaded`, which `SidebarView` renders as `DevicesStore.scanningLine`
    /// in place of its device rows and which `BuildTargetBar.target` answers
    /// with `.scanning` — so clearing it would paint "Looking for devices…"
    /// over a listing that is a second old and correct about everything except
    /// the one phone this write changed, for the ~1s a full `--devices` costs.
    /// `invalidate()` is for the Refresh buttons, which un-latch a load-once
    /// gate before something else decides whether to load; this runs the scan
    /// itself, so it has no gate to un-latch. (The build-options popover's
    /// spinner keys off `isLoading`, which any `load()` sets, so it is not part
    /// of this choice.)
    ///
    /// **Gated on the value actually changing**, read off `settings` before and
    /// after rather than off what the control asked for. A write of Archived
    /// builds kept must not spend ~1s of lockdown handshakes, and neither must
    /// a write that failed — both leave the defaults in `settings` as they
    /// were. While another call's writes run, this one writes nothing itself
    /// (`writeWanted` returns at once), so it compares equal too, and the call
    /// that does the writing rescans once, at its end.
    ///
    /// A failed rescan is swallowed, exactly as the picker's own load in
    /// `.task` swallows its failure. It costs this fix for that one write;
    /// raising it would put an alert titled "Settings" about a device scan the
    /// user did not start over a write that succeeded.
    static func writeAndRescanIfDefaultMoved(_ store: SettingsStore, _ devicesStore: DevicesStore) async {
        let before = store.settings?.defaultDeviceUDID
        let tvBefore = store.settings?.defaultTVUDID
        await store.writeWanted()
        guard store.settings?.defaultDeviceUDID != before || store.settings?.defaultTVUDID != tvBefore else { return }
        _ = try? await devicesStore.load()
    }

    /// The selection a picker or the stepper edits: it reads what the store
    /// shows for that setting (the value being written, else the saved one),
    /// and a change shows at once and is written, with no Save
    /// (`writeAndRescanIfDefaultMoved`).
    static func appliedAtOnce<Value>(
        _ store: SettingsStore, _ devicesStore: DevicesStore,
        shown: @escaping () -> Value, as value: @escaping (Value) -> SettingsStore.AtOnce
    ) -> Binding<Value> {
        Binding(
            get: shown,
            set: { new in
                store.change(value(new))
                Task { await SettingsView.writeAndRescanIfDefaultMoved(store, devicesStore) }
            }
        )
    }

    // MARK: A config.yaml that does not parse

    /// The pane-level notice for a config.yaml the CLI could not parse
    /// (C-SETTINGS' `parse_error`).
    ///
    /// The CLI still answers `--settings` for that file — every setting null,
    /// the default paths — so the pane has something to show, and before this
    /// it showed exactly that with nothing to say why: empty fields that read
    /// as "nothing is set", a Paths section naming directories the config may
    /// not use, and a retention caption saying "saving replaces it" over a
    /// Save that `--set-settings` refuses (exit 2) on a file it cannot parse.
    static func parseErrorLines(_ error: String) -> (title: String, detail: String) {
        (
            "config.yaml can't be read: \(error)",
            "Correct config.yaml in a text editor, then reopen Settings. Until it parses, "
                + "nothing here can be saved, the settings below show as unset, and "
                + "Folders shows the defaults."
        )
    }

    private func parseErrorNotice(_ error: String) -> some View {
        let lines = Self.parseErrorLines(error)
        return HStack(alignment: .top, spacing: 8) {
            Symbols.attention.image(size: 12)
                .foregroundStyle(Palette.warn)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(lines.title)
                    .font(AppFont.bodyMedium)
                    .foregroundStyle(Palette.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text(lines.detail)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                // Nothing here resets or rewrites it: the fix is the user's,
                // in a text editor, and this is the way to the file.
                if let file = Self.configFile(store.paths) {
                    Button(Self.showConfigLabel) {
                        NSWorkspace.shared.activateFileViewerSelecting([file])
                    }
                    .controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Metrics.cardPadding)
        .cardStyle()
    }

    static let showConfigLabel = "Show config.yaml in Finder"

    /// config.yaml, in the config folder `--settings` reported (the app's
    /// config is always the default one).
    static func configFile(_ paths: SettingsPaths?) -> URL? {
        paths.map { URL(fileURLWithPath: $0.configDir).appendingPathComponent("config.yaml") }
    }

    /// The caption beside the retention stepper.
    ///
    /// `archive_keep` null means the CLI could not read the value, and the
    /// stepper shows the default. Which of two things that is depends on why:
    /// a value the CLI refuses (a string, a negative) is one a step
    /// overwrites, as the stepper writes each change, but a file that does not
    /// parse at all is one no write can touch — and "changing the number
    /// replaces it" there would send the user to a write that fails. To keep
    /// the 2 shown, step away and back: two writes, the last of them 2.
    static func archiveKeepNote(parseError: String?, archiveKeep: Int?) -> (text: String, warns: Bool) {
        if parseError != nil { return ("config.yaml doesn't parse — see above", true) }
        if archiveKeep == nil { return (unreadableCountNote, true) }
        return ("per app version; older builds move to the Trash", false)
    }

    /// The caption for an Archived builds kept the CLI can't read.
    static let unreadableCountNote = "config.yaml's value can't be read — changing the number replaces it"

    /// Said under Folders when the paths are the defaults rather than this
    /// config's.
    static let pathsAreDefaultsNote = "These are the defaults: config.yaml doesn't parse, "
        + "so any directories it sets aren't applied here."

    // MARK: Checks

    static let checkAgainLabel = "Check again"
    static let emptyChecksLine = "Click Check again to check this Mac and your devices."

    /// The Checks card's one line (D§6.3): "✓ All 8 checks pass", how many
    /// pass when some don't, or what to click before the first run. Rows
    /// that wait for the person (a locked device, Developer Mode off) count
    /// as not passing; `info` rows (a free Apple ID) count as neither.
    static func checksLine(ok: Int, fail: Int, waiting: Int) -> String {
        let total = ok + fail + waiting
        guard total > 0 else { return emptyChecksLine }
        guard fail + waiting > 0 else {
            return ok == 1 ? "✓ 1 check passes" : "✓ All \(ok) checks pass"
        }
        return "\(ok) of \(total) checks pass"
    }

    /// The rows under the line: the ones that didn't pass, each with its fix
    /// and Copy hint, up front; every row once Show is clicked.
    static func shownChecks(_ checks: [PreflightCheck], all: Bool) -> [PreflightCheck] {
        all ? checks : checks.filter { !$0.ok }
    }

    private var checksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: Self.checksTitle)
            // The card and the rows under it: a landing here is about the
            // checks that failed as much as the line that counts them.
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: Metrics.rowGap) {
                    HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
                        Text(Self.checksLine(ok: store.okCount, fail: store.failCount, waiting: store.waitingCount))
                            .font(AppFont.body)
                            .foregroundStyle(store.checks.isEmpty ? Palette.textDim : Palette.text)
                            .settingsRowFocus(.checks)
                        Spacer(minLength: Metrics.controlGap)
                        if Self.shownChecks(store.checks, all: false).count < store.checks.count {
                            Button(showsAllChecks ? "Hide" : "Show") { showsAllChecks.toggle() }
                                .controlSize(.small)
                        }
                        Button {
                            Task {
                                do { try await store.rerun() }
                                catch { store.lastError = error.localizedDescription }
                            }
                        } label: {
                            if store.isRunning {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Checking…")
                                }
                            } else {
                                Text(Self.checkAgainLabel)
                            }
                        }
                        .controlSize(.small)
                        // `isBusy`, not `isRunning`: a save ends by running the
                        // checks itself, and this button stayed live through it —
                        // two concurrent --check processes then raced, and
                        // whichever finished last won, so the page could settle on
                        // the pre-save scan and show a red row for a path just
                        // fixed.
                        .disabled(store.isBusy)
                    }
                    if store.shellAskedTooRecently {
                        Text(ShellEnvironment.askedTooRecentlyNote)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.warn)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(Metrics.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle()
                ForEach(Self.shownChecks(store.checks, all: showsAllChecks)) { check in
                    PreflightRow(check: check, onAction: actionFor(check))
                }
            }
            .settingsLanding(.checks, highlighted: store.highlightedRow)
        }
    }

    // MARK: Account and signing

    /// The account, the signing paths and the App Store Connect key: one
    /// card. On a free Apple ID the paid-only rows stay shown, grayed, under
    /// one shared line (D§6.3): the CLI refuses `--signing-*` on a config
    /// with no `signing:` section rather than write half of one, and a field
    /// that vanished would leave the user wondering where it went.
    ///
    /// Revert and Save sit under the three fields they act on (D§6.3). Save
    /// sends only the fields that differ from what the CLI reported, and
    /// refuses to claim success for any the CLI didn't apply.
    private var accountSection: some View {
        VStack(alignment: .leading, spacing: Metrics.titleGap) {
            SectionTitle(text: Self.accountTitle)
            VStack(alignment: .leading, spacing: Metrics.rowGap) {
                if let account {
                    accountRow(account)
                }
                if account.isFree {
                    Text(PaidOnly.settings)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if store.settings == nil {
                    Text(Self.unreadLine)
                        .font(AppFont.body)
                        .foregroundStyle(Palette.textDim)
                } else {
                    Group {
                        signingField("Certificate (.p12)", $store.draft.edited.signingCert)
                        signingField("Profile", $store.draft.edited.signingProfile)
                        signingField("Team ID", $store.draft.edited.signingTeamId, mono: false)
                        // The whole action is one call to one named method, so
                        // what Save does is somewhere a test can run it.
                        SettingsDraftButtons(store: store, group: .signing)
                    }
                    .paidOnly(account.isFree ? PaidOnly.settings : nil)
                    // Frozen for the round trip. `save()` reseeds the draft
                    // from what the CLI reports afterward, so anything typed
                    // during those three subprocesses would be silently
                    // thrown away. And frozen while config.yaml does not
                    // parse: an edit there has nowhere to go (the notice at
                    // the top says why).
                    .disabled(store.isSaving || store.parseError != nil)
                }
                AppStoreConnectSection(store: store, account: account)
                    .settingsLanding(.appStoreConnectKey, highlighted: store.highlightedRow)
            }
            .padding(Metrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
        }
    }

    /// In place of the rows a draft edits, with no settings read.
    static let unreadLine = "Couldn't read your settings."

    /// Which account config.yaml is for, what that means, and the way to the
    /// other one. Both ways run `graft --init --account …` (`AccountSetupStore`),
    /// which keeps every app, repo and setting.
    ///
    /// The buttons always show their whole labels: beside the value where
    /// the row has room for both, else on their own line under it, and in a
    /// pane too narrow for the two side by side, one under the other.
    /// Beside it, the value's first line is whole and a free Apple ID's line
    /// under it wraps in what's left.
    private func accountRow(_ account: AccountMode) -> some View {
        settingRow("Account") {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.cardPadding) {
                    accountValue(account, detailWraps: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    accountButtons(account)
                }
                VStack(alignment: .leading, spacing: Metrics.rowGap) {
                    accountValue(account)
                    HStack(alignment: .firstTextBaseline, spacing: Metrics.cardPadding) {
                        accountButtons(account)
                    }
                }
                VStack(alignment: .leading, spacing: Metrics.rowGap) {
                    accountValue(account)
                    accountButtons(account)
                }
            }
        }
        // A switch to a free Apple ID that finished while the user was in
        // another pane: its result, and the free device steps, are shown on
        // the way back rather than lost with the pane that started it.
        .onAppear {
            if let accountSetup, case .done = accountSetup.step { showAccountSheet = true }
        }
        .confirmationDialog(AccountMode.switchToFreeTitle, isPresented: $confirmingSwitchToFree) {
            Button("Switch to a free Apple ID") {
                Task { await switchToFree() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(AccountMode.switchToFreeMessage)
        }
        .sheet(isPresented: $showAccountSheet, onDismiss: accountSheetClosed) {
            if let accountSetup {
                AccountSetupView(
                    store: accountSetup,
                    onFinished: { showAccountSheet = false },
                    onCancel: { showAccountSheet = false },
                    config: config,
                    onSwitchingAll: { switching in
                        switchingAll = switching
                        if switching {
                            store.holdConfigWrites()
                        } else {
                            Task { await store.releaseConfigWrites() }
                        }
                    },
                    // Each switch changes the app list, and ContentView's hook on
                    // it reruns the checks (`ContentView.rerunChecksAfterAppChange`).
                    // The store holds those while Switch all runs and runs the
                    // checks once when it ends (`holdConfigWrites`).
                    pasteboard: pasteboard,
                    openPortal: openPortal,
                    // Closes the sheet, then lands on this page's Apple TV
                    // row, as a button elsewhere does (`requestedRow`).
                    onOpenAppleTVSettings: {
                        showAccountSheet = false
                        store.requestedRow = .appleTV
                    }
                )
                .padding(Metrics.paneGutter)
                .frame(width: 560)
                .background(Palette.bg)
                // Escape and a click outside can't close it while it writes,
                // or while Switch all to LiveContainer runs.
                .interactiveDismissDisabled(
                    Self.accountSheetHeld(writing: accountSetup.isWriting, switchingAll: switchingAll)
                )
            }
        }
    }

    /// The account row's value: the account, and on a free Apple ID what
    /// signs the apps. With `detailWraps`, the line under the account asks
    /// for no width of its own, so the value is as wide as its first line
    /// where the row weighs what fits, and wraps in the width it's given.
    private func accountValue(_ account: AccountMode, detailWraps: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(account.summary)
                .font(AppFont.body)
                .foregroundStyle(Palette.text)
            if let detail = account.detail {
                let line = Text(detail)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                if detailWraps {
                    line.frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                } else {
                    line
                }
            }
        }
    }

    /// The account row's buttons, each at its whole label's width, and what
    /// holds them while a build runs: none without the account flows.
    @ViewBuilder
    private func accountButtons(_ account: AccountMode) -> some View {
        if let accountSetup {
            if isBuilding {
                Text(AccountMode.waitForBuild)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .fixedSize()
            }
            if account == .paid {
                // A development certificate and profile expire every year:
                // the new pair goes in here, with `--replace`. First, as
                // D§6.3 has it: the yearly renewal.
                Button(AccountMode.replaceLabel) {
                    accountSetup.startReplace()
                    showAccountSheet = true
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(accountSetup.isRunning || isBuilding)
                .help(isBuilding ? AccountMode.waitForBuild : "")
            }
            Button(account.changeLabel) {
                switch account {
                case .free:
                    accountSetup.startUpgrade()
                    showAccountSheet = true
                case .paid:
                    confirmingSwitchToFree = true
                }
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(accountSetup.isRunning || isBuilding)
            .help(isBuilding ? AccountMode.waitForBuild : "")
        }
    }

    /// Whether the account sheet stays up against Escape and a click
    /// outside: while a setup writes, which can't stop halfway, and while
    /// Switch all to LiveContainer runs, so its result isn't closed on.
    static func accountSheetHeld(writing: Bool, switchingAll: Bool) -> Bool {
        writing || switchingAll
    }

    /// The switch runs from the confirmation, then shows its result, and for a
    /// free Apple ID the steps on the device, in the sheet. A refusal goes to
    /// the pane's alert.
    private func switchToFree() async {
        guard let accountSetup, !isBuilding else { return }
        await accountSetup.switchToFree()
        if case .done = accountSetup.step {
            showAccountSheet = true
        } else if let error = accountSetup.error {
            store.lastError = error
            accountSetup.cancel()
        }
    }

    /// However the sheet closed: reset the flow for next time. What the run
    /// changed has already been re-read, when it finished, success or not
    /// (`AccountSetupStore.onAccountRunFinished`).
    private func accountSheetClosed() {
        accountSetup?.finish()
    }

    /// The default device's choices: iPhones and iPads. An Apple TV has its
    /// own default (Settings › Apple TV, 2.6), which a tvOS app's build uses.
    static func defaultDeviceChoices(_ devices: [DeviceRecord]) -> [DeviceRecord] {
        devices.filter { !$0.isAppleTV }
    }

    /// The default Apple TV's choices (2.6): the paired TVs.
    static func defaultTVChoices(_ devices: [DeviceRecord]) -> [DeviceRecord] {
        devices.filter(\.isAppleTV)
    }

    /// The Default Apple TV row is shown once a TV is paired, or one is
    /// still set: with neither, it would be a menu of nothing.
    static func showsDefaultTV(devices: [DeviceRecord], saved: String?) -> Bool {
        !defaultTVChoices(devices).isEmpty || !(saved ?? "").isEmpty
    }

    // MARK: Builds

    /// Where builds go when none is chosen, and how many archived builds
    /// are kept. Both apply as soon as they change, with no Save (D§6.3).
    private var buildsSection: some View {
        VStack(alignment: .leading, spacing: Metrics.titleGap) {
            SectionTitle(text: Self.buildsTitle)
            VStack(alignment: .leading, spacing: Metrics.rowGap) {
                // Default device's place, whichever is drawn there.
                if store.settings == nil {
                    Text(Self.unreadLine)
                        .font(AppFont.body)
                        .foregroundStyle(Palette.textDim)
                        .settingsRowFocus(.defaultDevice)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .settingsLanding(.defaultDevice, highlighted: store.highlightedRow)
                } else {
                    // The card's whole width, so a landing outlines the
                    // whole row, as it does every other.
                    devicePicker
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .settingsLanding(.defaultDevice, highlighted: store.highlightedRow)
                    keepStepper
                }
            }
            // Usable while their own writes run, and while a Save runs: the
            // store writes one at a time. Frozen while config.yaml doesn't
            // parse, which no write can change.
            .disabled(store.parseError != nil)
            .padding(Metrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
        }
    }

    /// The persistent counterpart to the per-build device picker. "Ask each
    /// time" is a real choice, so it is a row rather than an absence. A pick
    /// is written at once (`appliedAtOnce`).
    private var devicePicker: some View {
        settingRow("Default device", focus: .defaultDevice) {
            VStack(alignment: .leading, spacing: 4) {
                Picker("", selection: Self.appliedAtOnce(
                    store, devicesStore, shown: { store.shownDefaultDevice }, as: { .defaultDevice($0) }
                )) {
                    Text("Ask each time").tag("")
                    ForEach(Self.defaultDeviceChoices(devicesStore.devices)) { device in
                        Text(device.name).tag(device.udid)
                    }
                    // A configured device that is not plugged in at the moment must
                    // still be selectable, or opening this pane silently rewrites
                    // the setting to whatever happens to be attached.
                    if let saved = store.settings?.defaultDeviceUDID,
                       !saved.isEmpty,
                       !Self.defaultDeviceChoices(devicesStore.devices).contains(where: { $0.udid == saved }) {
                        Text(Self.notConnectedLabel(saved, remembered: devicesStore.remembered))
                            .tag(saved)
                    }
                }
                .controlText()
                .labelsHidden()
                .pickerStyle(.menu)
                AtOnceFailureLine(text: store.atOnceFailure[.defaultDevice])
            }
        }
    }

    /// The picker's row for a default that isn't connected: its last-known
    /// name (`device-seen`, spec §5b), else its UDID.
    static func notConnectedLabel(_ udid: String, remembered: [SeenDeviceRecord]) -> String {
        let name = remembered.first(where: { $0.udid == udid })?.displayName ?? udid
        return "\(name) (not connected)"
    }

    /// The stepper's number, which the note beside it completes: "3" and
    /// "per app version; older builds move to the Trash".
    static func keepCount(_ keep: Int) -> String {
        keep == 0 ? "only the newest" : "\(keep)"
    }

    /// Each step is written at once (`appliedAtOnce`): clicks that come
    /// while a write runs are written together, at their last value, once it
    /// ends (`SettingsStore.writeWanted`).
    private var keepStepper: some View {
        settingRow("Archived builds kept") {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.cardPadding) {
                    // Lower bound 0, and no upper bound, because config
                    // validation accepts any non-negative int. A 1...20 range
                    // could not represent an existing `archive_keep: 0` or
                    // `: 50` — the user could walk 50 down and never back, and
                    // SwiftUI clamping on appearance would write a value
                    // nobody chose the moment the pane rendered.
                    Stepper(value: Self.appliedAtOnce(
                        store, devicesStore, shown: { store.shownArchiveKeep }, as: { .archiveKeep($0) }
                    ), in: 0...Int.max) {
                        Text(Self.keepCount(store.shownArchiveKeep))
                            .font(AppFont.mono)
                            .foregroundStyle(Palette.text)
                            .monospacedDigit()
                    }
                    .controlFill()
                    .fixedSize()
                    // The CLI reports null for a value it refuses to read, which
                    // is not the same as absent — every build fails on that
                    // config. The stepper has to show *something*, so it shows
                    // the default and says so, rather than presenting it as what
                    // is on disk.
                    let note = Self.archiveKeepNote(
                        parseError: store.parseError, archiveKeep: store.settings?.archiveKeep
                    )
                    Text(note.text)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(note.warns ? Palette.warn : Palette.textDim)
                }
                AtOnceFailureLine(text: store.atOnceFailure[.archiveKeep])
            }
        }
    }

    // MARK: Footer

    /// This app's version and the CLI's, on one line: "Graft 1.2 ·
    /// command-line tool 1.1.0". They ship separately, so a bug report wants
    /// both.
    ///
    /// The CLI's comes off `--settings` (`graft_version`), which this page
    /// already reads, rather than a `--version` of its own.
    static func versionLine(app: String?, cli: String?, hasSettings: Bool) -> String {
        let cliPart: String
        if let cli {
            cliPart = "command-line tool \(cli)"
        } else if hasSettings {
            cliPart = "command-line tool: version not reported"
        } else {
            cliPart = "command-line tool: shown once Graft has read your settings"
        }
        guard let app else { return cliPart }
        return "Graft \(app) · \(cliPart)"
    }

    private static var appVersion: String? {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    /// The versions, and beside them the GitHub, Ko-fi and Graft Discord
    /// links (`SupportLinks`), as in the Help menu and About Graft: pages
    /// Graft opens only when they're clicked, in the browser.
    private var footer: some View {
        HStack(spacing: 10) {
            Text(Self.versionLine(
                app: Self.appVersion, cli: store.settings?.cliVersion,
                hasSettings: store.settings != nil
            ))
            .font(AppFont.monoSmall)
            .foregroundStyle(Palette.textDim)
            .textSelection(.enabled)
            ForEach(SupportLinks.all, id: \.title) { link in
                Button(link.title) { NSWorkspace.shared.open(link.url) }
                    .buttonStyle(.link)
                    .linkText()
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Other

    /// The rarely used: Apple TV, jailbreak dumping, the command-line tool
    /// and the folders (D§6.3).
    private var otherSection: some View {
        VStack(alignment: .leading, spacing: Metrics.titleGap) {
            SectionTitle(text: Self.otherTitle)
            VStack(alignment: .leading, spacing: Metrics.rowGap) {
                AppleTVSettingsSection(
                    store: store, devicesStore: devicesStore, account: account, onAddAppleTV: onAddAppleTV,
                    xcodeTV: xcodeTV
                )
                // Its title, the row's own `settingRow`, takes VoiceOver's
                // focus as the page lands here.
                .environment(\.settingsTitleRow, .appleTV)
                .settingsLanding(.appleTV, highlighted: store.highlightedRow)
                Divider()
                JailbreakDumpingSection()
                if let commandLineTool {
                    Divider()
                    CommandLineToolSection(context: commandLineTool)
                }
                Divider()
                foldersRow
            }
            .padding(Metrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
        }
    }

    static let foldersLabel = "Folders"
    static let showPathsLabel = "Show paths"
    static let hidePathsLabel = "Hide paths"

    /// The directories the CLI resolved for this config, not the defaults,
    /// behind Show paths. They come from `--settings`
    /// (`SettingsStore.paths`), so they are whatever a build would use, for
    /// anyone with `XDG_*_HOME` set or a `cache_dir` / `tweaks_dir` of their
    /// own.
    private var foldersRow: some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            settingRow(Self.foldersLabel) {
                if store.paths != nil {
                    Button(showsPaths ? Self.hidePathsLabel : Self.showPathsLabel) { showsPaths.toggle() }
                        .controlSize(.small)
                    Spacer(minLength: 0)
                } else {
                    // Not a guess at the defaults: a wrong path with a Reveal
                    // button is worse than none.
                    Text(store.settings == nil
                         ? "Shown once Graft has read your settings."
                         : "This version of Graft's command-line tool doesn't report its folder locations. "
                            + "Update Graft to see them here.")
                        .font(AppFont.body)
                        .foregroundStyle(Palette.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let paths = store.paths {
                if store.pathsAreDefaults {
                    Text(Self.pathsAreDefaultsNote)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showsPaths {
                    VStack(spacing: Metrics.rowGap) {
                        ForEach(Self.entries(paths), id: \.label) { entry in
                            PathRow(label: entry.label, path: entry.path)
                        }
                    }
                }
            }
        }
    }

    /// One row per directory, in the order a user goes looking: the config
    /// they edit, then the files a build reads and writes, then its records.
    static func entries(_ paths: SettingsPaths) -> [PathEntry] {
        [
            .init(label: "Config", path: paths.configDir),
            .init(label: "Tweaks", path: paths.tweaksDir),
            .init(label: SidebarView.IPAsName, path: paths.cacheDir),
            .init(label: "Built IPAs", path: paths.builtDir),
            .init(label: "State", path: paths.stateDir),
        ]
    }

    private func actionFor(_ check: PreflightCheck) -> PreflightRowAction? {
        guard !check.ok, let key = check.actionKey else { return nil }
        switch key {
        case "set-p12-password" where account.isFree:
            // `--set-p12-password` is refused on a free Apple ID, whose
            // `--check` has no .p12 row to carry this key. Disabled with the
            // reason rather than dropped, should one ever arrive.
            return PreflightRowAction(
                label: Self.setPasswordLabel,
                mark: Marks.signingCertificate,
                disabledReason: PaidOnly.p12Password,
                action: {}
            )
        case "set-p12-password":
            // The .p12 *is* the signing certificate, so this is one of the two
            // places the app genuinely names that noun — the other is the sheet
            // this button opens. The three `signingField` rows above name it
            // too and deliberately go unmarked: their label column is 150pt and
            // "SIGNING CERTIFICATE (.P12)" already measures 173.7pt at
            // `AppFont.label`, so it wraps to two lines today and a mark in
            // front of it would only make that worse.
            return PreflightRowAction(
                label: Self.setPasswordLabel,
                mark: Marks.signingCertificate,
                action: { showPasswordSheet = true }
            )
        default:
            return nil
        }
    }

    /// A failing .p12 password row's action.
    static let setPasswordLabel = "Set password…"

    struct PathEntry: Equatable {
        let label: String
        let path: String
    }
}

/// One settings row: the label column, then whatever edits the value.
///
/// The label stack was written out three times with the same font, color
/// and 150pt column — so the column width lived in three places and the
/// next row would have made it four. At file level, not in `SettingsView`,
/// because Settings' rows in other files (`AppleTVSettingsSection`,
/// `AppStoreConnectSection`, `JailbreakDumpingSection`,
/// `CommandLineToolSection`) draw with it too. On the first line's baseline,
/// so a label stays beside the first line of a row that runs to several.
///
/// `focus`: the landing row this title stands for, so VoiceOver's focus
/// goes to it when the page lands there (`settingsRowFocus`), or nil for
/// the one the environment names (`settingsTitleRow`), if any.
func settingRow<Content: View>(
    _ label: String, focus row: SettingsRow? = nil, @ViewBuilder content: () -> Content
) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Metrics.cardPadding) {
        SettingRowTitle(label: label, row: row)
        content()
            .environment(\.settingsTitleRow, nil)
    }
}

/// `settingRow`'s title, the label column, bound to the page's VoiceOver
/// focus when it stands for a landing row.
private struct SettingRowTitle: View {
    let label: String
    let row: SettingsRow?
    @Environment(\.settingsTitleRow) private var titleRow

    @ViewBuilder
    var body: some View {
        let title = Text(label)
            .font(AppFont.label).labelCaps()
            .foregroundStyle(Palette.textDim)
            .frame(width: 150, alignment: .leading)
        if let landing = row ?? titleRow {
            title.settingsRowFocus(landing)
        } else {
            title
        }
    }
}

/// A path or an id typed into a settings row: the signing fields, and
/// Settings › Apple TV's tvOS profile.
func signingField(
    _ label: String, _ value: Binding<String>, mono: Bool = true
) -> some View {
    settingRow(label) {
        TextField("", text: value)
            .textFieldStyle(.roundedBorder)
            .font(mono ? AppFont.monoSmall : AppFont.body)
    }
}

/// The settings draft's Revert and Save, under the typed fields they act on:
/// Account and signing's under the certificate, profile and Team ID, and the
/// Apple TV row's under the tvOS profile. One view, so whatever enables or
/// disables a Save does so in every group.
///
/// Both always show, at the trailing edge under the last field, and are
/// enabled once a field in their own group differs from what's saved (D§6.3,
/// `SettingsDraft.hasChanges(in:)`). They act on that group alone: Save sends
/// the group's edits (`SettingsStore.saveDraft(_:)`) and Revert puts back the
/// saved values (`SettingsStore.revertDraft(_:)`). Another group's unsaved
/// edits stay pending through both.
///
/// A Save that fails says why on a line under the pair, in the field
/// column, as a picker's failure does under the picker
/// (`SettingsStore.saveFailure`), and the fields keep what was typed. The
/// group's next edit, Revert or Save clears it.
///
/// An enabled Save is the pair's main action, in the prominent style
/// (`saveStyle`); Revert stays plain, and so does a Save that can't be
/// clicked.
struct SettingsDraftButtons: View {
    @ObservedObject var store: SettingsStore
    /// The group whose fields this pair sits under. On a free Apple ID the
    /// group's `paidOnly` disables both, each with the reason as its tooltip.
    let group: SettingsDraft.Group
    /// False when the group around the pair is disabled: `paidOnly`, a save
    /// running, or a config.yaml that doesn't parse.
    @Environment(\.isEnabled) private var isEnabled

    /// Save's style while it can be clicked. A value, so a test can say
    /// which.
    static let saveStyle = FilledButtonStyle()

    var body: some View {
        let changed = store.draft.hasChanges(in: group)
        let canSave = changed && !store.isSaving && store.parseError == nil
        let save = Button(store.savingGroup == group ? "Saving…" : "Save") {
            Task { await store.saveDraft(group) }
        }
            .controlSize(.small)
            .disabled(!canSave)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: Metrics.controlGap) {
                Spacer(minLength: 0)
                // `revertDraft`, not `reseedDraftIfIdle`: the latter is the
                // background path and does nothing while there are edits,
                // which is the only state this button is enabled in.
                Button("Revert") { store.revertDraft(group) }
                    .controlSize(.small)
                    .disabled(!changed || store.isSaving)
                if canSave && isEnabled {
                    save.buttonStyle(Self.saveStyle)
                } else {
                    save
                }
            }
            // In the field column: past the 150 pt label and its gap
            // (`settingRow`).
            AtOnceFailureLine(text: store.saveFailure[group])
                .padding(.leading, 150 + Metrics.cardPadding)
        }
    }
}

/// Why a setting wasn't saved, in the CLI's words, under its control: a
/// picker's or the stepper's (`SettingsStore.atOnceFailure`), or a typed
/// group's Save (`SettingsStore.saveFailure`). Nothing when the last write
/// didn't fail. Wraps to four lines, and its tooltip is the whole of it.
struct AtOnceFailureLine: View {
    let text: String?

    var body: some View {
        if let text {
            Text(text)
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.danger)
                .textSelection(.enabled)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .help(text)
        }
    }
}

/// A row of the Settings page that a button elsewhere opens Settings at,
/// named for it ("Open App Store settings"): the page scrolls the row into
/// view and highlights it for a moment (`SettingsStore.requestedRow`). The
/// label belongs to the row, so two buttons that go to one row say the same
/// thing. In the page's order.
enum SettingsRow: Hashable, CaseIterable {
    /// The Checks card and the failing checks under it: the window's
    /// missing-tools bar.
    case checks
    /// Account and signing's App Store Connect key row: Edit App's and Set
    /// up LiveContainer's line for a missing key.
    case appStoreConnectKey
    /// The App Store group, sign-in and Decrypt downloads: the app page's
    /// lines for an App Store that isn't set up.
    case appStoreGroup
    /// Builds' Default device: an iPhone or iPad app's Change menu.
    case defaultDevice
    /// Other's Apple TV row, with the Default Apple TV inside it: an Apple TV
    /// app's Change menu. The lowest of these on the page.
    case appleTV

    /// Whether this landing is cards of its own, the Checks card and the
    /// failing checks under it or the App Store's rows, rather than a row
    /// inside a card.
    var isCards: Bool { self == .checks || self == .appStoreGroup }

    /// What every button that opens Settings at this row says.
    var openLabel: String {
        switch self {
        case .checks: return "Open checks in Settings"
        case .appStoreConnectKey: return "Open App Store Connect key settings"
        case .appStoreGroup: return "Open App Store settings"
        case .defaultDevice: return "Open default device settings"
        case .appleTV: return "Open Apple TV settings"
        }
    }
}

/// How the row a button opened Settings at shows it's the one
/// (`SettingsStore.highlightedRow`): an outline in `Palette.accent` over a
/// faint fill of it, around the whole row, `inset` inside the edges of the
/// card it's on, that fades in and out. Every landing draws it the same way.
/// With Reduce Motion on, it appears and goes with no animation. Drawn
/// behind the row, so the row's controls, their gates and their tooltips
/// are as they were, a grayed-out row's included. The row's `id` is what
/// the page scrolls to.
struct SettingsRowHighlight: ViewModifier {
    let row: SettingsRow
    let highlighted: SettingsRow?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The highlight's one color, an existing one.
    static let color = Palette.accent
    /// Its fade in and out, in seconds.
    static let fade: Double = 0.3
    /// How far inside the card's edges the outline sits, on every side.
    static let inset: CGFloat = 6

    /// How far the outline reaches past what `row` lands on, on each side:
    /// a row sits `Metrics.cardPadding` inside its card, so the outline
    /// reaches out to `inset` short of the card's edges; a landing that is
    /// cards of its own (`SettingsRow.isCards`) has it `inset` inside them.
    static func outset(for row: SettingsRow) -> CGFloat {
        row.isCards ? -inset : Metrics.cardPadding - inset
    }

    /// The fade, or none with Reduce Motion on.
    static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: fade)
    }

    func body(content: Content) -> some View {
        let on = highlighted == row
        content
            .background(
                RoundedRectangle(cornerRadius: Metrics.radiusInner)
                    .fill(Self.color.opacity(0.08))
                    .overlay(
                        RoundedRectangle(cornerRadius: Metrics.radiusInner)
                            .strokeBorder(Self.color, lineWidth: 1.5)
                    )
                    .padding(-Self.outset(for: row))
                    .opacity(on ? 1 : 0)
                    .animation(Self.animation(reduceMotion: reduceMotion), value: on)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            )
            .id(row)
    }
}

extension View {
    /// This view is the Settings page's `row`: where a button that opens
    /// Settings there lands, and what it highlights (`SettingsRowHighlight`).
    /// VoiceOver's focus goes to one element inside it (`settingsRowFocus`).
    func settingsLanding(_ row: SettingsRow, highlighted: SettingsRow?) -> some View {
        modifier(SettingsRowHighlight(row: row, highlighted: highlighted))
    }

    /// This element is where VoiceOver's focus goes when the page lands on
    /// `row` (`SettingsView.voiceOverRow`): an element the row already has,
    /// its title or its first line, so the row's accessibility is as it was,
    /// with no container added. Nothing outside the Settings page, which
    /// sets the focus state (`settingsFocus`).
    func settingsRowFocus(_ row: SettingsRow) -> some View {
        modifier(SettingsRowFocus(row: row))
    }
}

/// `settingsRowFocus`: the page's VoiceOver focus state, from the
/// environment, bound to this element for `row`.
struct SettingsRowFocus: ViewModifier {
    let row: SettingsRow
    @Environment(\.settingsFocus) private var focus

    @ViewBuilder
    func body(content: Content) -> some View {
        if let focus {
            content.accessibilityFocused(focus, equals: row)
        } else {
            content
        }
    }
}

private struct SettingsFocusKey: EnvironmentKey {
    static let defaultValue: AccessibilityFocusState<SettingsRow?>.Binding? = nil
}

/// Which landing row a `settingRow` title stands for, where the row's own
/// file can't say (`SettingRowTitle`): the Apple TV row's. Each row's
/// content is drawn without it, so only the outer title takes it.
private struct SettingsTitleRowKey: EnvironmentKey {
    static let defaultValue: SettingsRow? = nil
}

extension EnvironmentValues {
    /// The Settings page's VoiceOver focus state (`SettingsView.voiceOverRow`),
    /// for the elements its landing rows bind (`settingsRowFocus`); nil
    /// elsewhere.
    var settingsFocus: AccessibilityFocusState<SettingsRow?>.Binding? {
        get { self[SettingsFocusKey.self] }
        set { self[SettingsFocusKey.self] = newValue }
    }

    /// The landing row the next `settingRow` title stands for, or nil.
    var settingsTitleRow: SettingsRow? {
        get { self[SettingsTitleRowKey.self] }
        set { self[SettingsTitleRowKey.self] = newValue }
    }
}

struct PreflightRowAction {
    let label: String
    /// The noun this action is about, when the app has a mark for it.
    ///
    /// Optional and defaulted, because a preflight row's action is whatever the
    /// CLI's `actionKey` maps to and most of them will never name one of the
    /// four. Declared before `action` so the existing trailing-closure call
    /// sites are untouched.
    var mark: Mark? = nil
    /// Why the button is disabled, shown as its tooltip; nil leaves it live.
    var disabledReason: String? = nil
    let action: () -> Void
}

private struct PreflightRow: View {
    let check: PreflightCheck
    var onAction: PreflightRowAction? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // An `info` row reports a fact, not a pass: no green dot for
            // "you have a free Apple ID", which is neither good nor bad.
            if check.isInfo {
                Symbols.advisory.image(size: 11)
                    .foregroundStyle(Palette.accent)
                    .padding(.top, 4)
                    .accessibilityLabel("Information")
            } else if check.waitsForYou {
                // Amber, not red: nothing failed. The device is locked, or a
                // switch on it is off, and the hint says what to do.
                Circle()
                    .fill(Palette.warn)
                    .frame(width: 9, height: 9)
                    .padding(.top, 6)
                    .accessibilityElement()
                    .accessibilityLabel("Waiting for you")
            } else {
                Circle()
                    .fill(check.ok ? Palette.success : Palette.danger)
                    .frame(width: 9, height: 9)
                    .padding(.top, 6)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(check.name)
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(Palette.text)
                    Spacer()
                    if let onAction {
                        Button(action: onAction.action) {
                            if let mark = onAction.mark {
                                // 11pt: `.controlSize(.small)` draws this
                                // button's label at 11pt, and a mark cannot
                                // inherit that the way a symbol would.
                                mark.label(onAction.label, size: 11)
                            } else {
                                Text(onAction.label)
                            }
                        }
                        .controlSize(.small)
                        .paidOnly(onAction.disabledReason)
                    }
                }
                if let detail = check.detail, !detail.isEmpty {
                    Text(detail)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textMuted)
                        .textSelection(.enabled)
                }
                if !check.ok, let hint = check.hint, !hint.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Text(hint)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.warn)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Copy hint") { Pasteboard.copy(hint) }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                            .foregroundStyle(Palette.accent)
                    }
                    .padding(Metrics.innerPadding)
                    .background(Palette.surface2.opacity(0.5))
                    .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusInner))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Metrics.cardPadding)
        .cardStyle()
    }
}

struct P12PasswordSheet: View {
    let isSaving: Bool
    let onSave: (String) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password: String = ""

    static let note = "Saved in your login keychain. Graft uses it each time it signs a build."
    /// The note's tooltip: the keychain's service name.
    static let noteHelp = "Stored under the service name ‘graft’."

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // The sheet's whole subject is the signing certificate, so it takes
            // the mark — and it is the other half of the pair with the
            // "Set Password…" button that opens it, which carries the same one.
            // No `size:`: `AppFont.bodyMedium` is 13pt, which is
            // `Mark.defaultPointSize`.
            Marks.signingCertificate.label("Set .p12 password")
                .font(AppFont.bodyMedium)
                .foregroundStyle(Palette.text)
            Text(Self.note)
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .help(Self.noteHelp)
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .disabled(isSaving)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Button(isSaving ? "Saving…" : "Save") {
                    Task {
                        await onSave(password)
                        dismiss()
                    }
                }
                .defaultButton()
                .disabled(password.isEmpty || isSaving)
            }
        }
        .padding(Metrics.paneGutter)
        .frame(width: 420)
        .background(Palette.bg)
    }
}

private struct PathRow: View {
    let label: String
    let path: String

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(AppFont.label)
                .labelCaps()
                .foregroundStyle(Palette.textDim)
                .frame(width: 90, alignment: .leading)
            Text(path)
                .font(AppFont.mono)
                .foregroundStyle(Palette.textMuted)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } label: {
                Symbols.revealInFinder.image
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Palette.accent)
            // An icon alone names nothing to VoiceOver; the symbol's own
            // description would be "arrow up right square".
            .accessibilityLabel("Show \(label) in Finder")
            .help("Show in Finder")
        }
        .padding(.horizontal, Metrics.cardPadding).padding(.vertical, Metrics.innerPadding)
        .cardStyle()
    }
}

/// Settings › Updates: the daily check's switch, the automatic update's,
/// and what each does, every privacy fact on the page and the rest in
/// tooltips (D§6.3).
struct UpdatesSection: View {
    @ObservedObject var updates: UpdateStore
    /// The apps' daily check (`AppUpdatesToggle`), or nil.
    @ObservedOptionalObject var appUpdates: AppUpdatesStore? = nil

    static let toggleTitle = "Check for Graft updates automatically"
    static let installToggleTitle = "Download and install updates automatically"
    static let note = "Daily, from GitHub. Sends nothing that identifies you or this Mac."
    static let toggleHelp = "Help › Check for Updates… checks immediately, whether this is on or off."
    static let installNote = "Graft verifies the update's signature and notarization, then installs it "
        + "when you quit. The previous version moves to the Trash."
    static let installHelp = "Or immediately with Restart to Update. When this is off, Update Graft in "
        + "the banner does this on request."
    /// For a copy that can't replace itself (`UpdateStore.canUpdate`).
    static let cannotInstallNote = "This copy of Graft can't update itself: the banner links the "
        + "release page instead."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: "Updates")
            VStack(alignment: .leading, spacing: Metrics.rowGap) {
                Toggle(Self.toggleTitle, isOn: $updates.dailyCheck)
                    .controlFill()
                    .font(AppFont.body)
                    .help(Self.toggleHelp)
                Text(Self.note)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle(Self.installToggleTitle, isOn: $updates.autoInstall)
                    .controlFill()
                    .font(AppFont.body)
                    .disabled(!updates.canUpdate)
                    .help(updates.canUpdate ? Self.installHelp : Self.cannotInstallNote)
                Text(updates.canUpdate ? Self.installNote : Self.cannotInstallNote)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                if let appUpdates {
                    AppUpdatesToggle(store: appUpdates)
                }
            }
            .padding(.horizontal, Metrics.cardPadding).padding(.vertical, Metrics.innerPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
        }
    }
}

/// Settings › Updates' third switch: the daily check of the apps (spec 4.1),
/// on unless turned off, and Check for updates now, which asks whether it is
/// on or off (spec §11.4). The caption keeps the privacy facts on the page
/// (D§6.3); the triggers are on the switch's tooltip.
struct AppUpdatesToggle: View {
    @ObservedObject var store: AppUpdatesStore

    static let title = "Check apps for updates automatically"
    static let note = "Daily and after changes. Sends bundle IDs to Apple and tweak IDs to canister.me, "
        + "never your Apple ID or a Mac ID."
    /// Every trigger. The device clause is what
    /// `AppUpdatesStore.deviceSetChanged(listed:)` does: a device listing
    /// reads the plan only when it holds a device an update waits for, at
    /// most every 10 minutes (review part 1, nits).
    static let help = "Once a day; after each download, build, tweak update, update or change to an "
        + "app's options or tweaks; and when Graft finds a device that an update waits for, at most "
        + "every 10 minutes."

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            Toggle(Self.title, isOn: $store.checkApps)
                .controlFill()
                .font(AppFont.body)
                .help(Self.help)
            Text(Self.note)
                .font(AppFont.body)
                .foregroundStyle(Palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Metrics.controlGap) {
                Button(AppUpdateText.checkNow) { Task { await store.checkNow() } }
                    .controlSize(.small)
                    .disabled(store.isChecking)
                if store.isChecking {
                    ProgressView().controlSize(.small)
                }
            }
            // How it went (B10): pressed, it used to say nothing at all.
            if let result = store.checkResult, result.apps == nil {
                Text(result.message)
                    .font(AppFont.body)
                    .foregroundStyle(result.failed ? Palette.warn : Palette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
