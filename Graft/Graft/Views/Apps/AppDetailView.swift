import SwiftUI
import UniformTypeIdentifiers

private typealias Flag = CLIContract.Flag

struct AppDetailView: View {
    let app: AppRecord
    let runner: CLIRunner
    @ObservedObject var store: ConfigStore
    /// Owned by `ContentView` and shared with the sidebar, so the icon in this
    /// header is the same file the row that opened it drew — not a second
    /// resolve of the same app.
    @ObservedObject var artwork: ArtworkStore
    /// `ContentView`'s polled store, injected rather than built here.
    ///
    /// This view used to own one: `@State private var devicesStore =
    /// DevicesStore(...)`, scanned on first popover open via a guard,
    /// `loadDevicesIfNeeded`. That guard was wrong in both directions at once
    /// — with nothing plugged in, a successful scan left its conditions all
    /// still true, so every reopen re-spawned `--devices`; and once a device
    /// *was* found the guard latched shut forever, because the store survived
    /// app switches as `State(initialValue:)`, so a phone plugged in
    /// afterward could never appear in this pane. The polled store carries no
    /// such guard — it is kept current by `ContentView` on a 5s timer while
    /// the window is key — so injecting it is strictly better, and it also
    /// means this pane and the sidebar can never disagree about what is
    /// connected.
    @ObservedObject var devices: DevicesStore
    /// `ContentView`'s tweak library, injected for the same reasons `devices`
    /// is — and it arrived the same way, by first being built here.
    ///
    /// It was a `@State` store of this view's own with a test-only
    /// `TweaksStore? = nil` seam, which is how the pane came to run its own
    /// `--tweaks` beside the one `ContentView` already owns, and how it acquired
    /// a `tweaks.isEmpty` load gate — the exact result-shaped guard commit
    /// `8c6ac07` had removed from `devices` one commit earlier. Sharing deletes
    /// all three: the second subprocess, the seam (this is ordinary production
    /// API now, passed by `ContentView` and by the tests alike), and the
    /// `State(initialValue:)` latch, which would have silently ignored anything
    /// a production caller passed after the first construction.
    ///
    /// It also settles what a shared instance is *worth*, which the previous
    /// arrangement had to write off: the Tweaks section reloads this store on
    /// every entry, so a tweak updated there — which renames the .deb — now
    /// reaches these rows. Against a private instance it could not, and the rows
    /// fell back to filenames with nothing to say why.
    ///
    /// Named `tweaksStore` rather than `tweaks`, unlike `devices`: `app.tweaks`
    /// is a list of attached *filenames* out of config.yaml and this is the
    /// library those filenames are joined against, and the two are one line
    /// apart in `attachedTweaks`.
    @ObservedObject var tweaksStore: TweaksStore
    /// The store that owns `--install-to-mac`, injected for the same reason
    /// `devices` and `tweaksStore` are: `ContentView` already holds one, and
    /// the Cache pane's Install button is the other caller of the same verb.
    ///
    /// This pane needs it for the second half of "Build for this Mac": the
    /// build produces an archive marked `mac` and the handoff is what puts the
    /// app on this machine. Building the verb's argv here instead would have
    /// been a second place that assembles it, which is the thing
    /// `StagedIPAStore.installArgs` exists to be the only one of.
    @ObservedObject var staged: StagedIPAStore
    /// `ContentView`'s App Store store, shared with Settings: the IPA
    /// section's version line and **Get latest from App Store** read it. A
    /// get's progress is kept per app on the store, not in this view's
    /// `@State`, because a get takes minutes and this view is reused across
    /// app switches.
    @ObservedObject var appStore: AppStoreStore
    /// `ContentView`'s LiveContainer store, for the Edit sheet's LiveContainer
    /// picker (C-LCPIN): it lists the default device's instances from the same
    /// `--lc-status` answers the device pane shows.
    @PassedThrough var liveContainer: LiveContainerStore
    /// `ContentView`'s settings, for the Edit sheet's auto-provisioning
    /// toggle, which needs to know whether an App Store Connect key is set.
    @ObservedObject var settings: SettingsStore
    /// What this page's buttons that open Settings do: in the app, select
    /// the Settings section, scrolled to the row (`SettingsRow`) and the row
    /// highlighted. The Change menu's, Edit App's and the App Store lines'.
    ///
    /// A closure passed in rather than a `Binding<SidebarItem?>` taken from
    /// here — `ContentView` owns `selection`, and this pane has no other reason
    /// to know the sidebar exists. See `BuildTargetBar.onChange` for why Change
    /// navigates instead of showing the picker inline.
    let showSettings: (SettingsRow) -> Void
    /// Open in Builds, under a page with no build log this session: select
    /// the Builds section, where the app's saved logs are.
    let showBuilds: () -> Void
    /// An Apple TV's page, by UDID: the bar's way to the picked TV's
    /// checklist (`BuildTargetBar.onOpenTV`). Nil offers no button for it.
    let showDevice: ((String) -> Void)?
    /// After Edit App's Remove app… removed this app: the window clears its
    /// selection, as the sidebar's Remove does.
    let appRemoved: () -> Void
    /// Whether PlayCover is installed, and the way to its releases page, for
    /// Build options' "This Mac" section (`MacBuildSection`). `ContentView`
    /// passes `GraftApp`'s, which asks LaunchServices and opens the browser.
    let playCover: PlayCover
    /// Updates for your apps: the pane's update line and its button, and Check
    /// for updates now. Nil in a test of something else.
    @ObservedOptionalObject var appUpdates: AppUpdatesStore?
    /// Open Set Up LiveContainer for a device (spec §5c): the build-target
    /// bar's button when the target has no LiveContainer. `ContentView`
    /// presents the sheet over this pane, so Build is one press away once
    /// it's done. Nil, the default, offers no button.
    let setUpLiveContainer: ((String) -> Void)?
    /// Save IPA…'s Save panel and Show in Finder (`StagedIPAFiles`).
    /// `ContentView` passes `GraftApp`'s, which are Finder and the panel; the
    /// default, `inert`, shows nothing and saves nothing.
    let files: StagedIPAFiles
    /// Open with JIT (spec §7): the build card's link or Build options' entry,
    /// the sheet, and the session line under the header. Observed (B5), so
    /// the pane redraws as its checks and its session change. Nil, in a test
    /// of something else, offers no Open with JIT.
    @ObservedOptionalObject var jit: JITStore?
    /// A free Apple ID's Apple TV through Xcode (spec §5.1): an Apple TV
    /// app's Build & Install opens once its setup is ready. Nil, in a test
    /// of something else, keeps the paid-only refusal.
    @ObservedOptionalObject var xcodeTV: XcodeTVStore?
    /// The menu bar's App menu (`MainWindowCommands`): what its items may do
    /// while this page shows, said in a task. Nil, in a test of something
    /// else, says nothing.
    @PassedThrough private var commands: MainWindowCommands?

    /// Whether App Store gets run here: what a missing IPA's wait suggests
    /// (`missingIPA`).
    @Environment(\.macSupport) private var mac

    @State private var buildState: BuildState = .idle
    /// True from a build's good finish until the delivery refresh after it
    /// lands: until then `store.deliveryStates` still holds the record from
    /// before the build, which the status line mustn't read as stale
    /// (`AppStatusRow.moment`).
    @State private var deliveryRefreshPending = false
    @State private var logLines: [LogLine] = []
    @State private var lastBuild: BuildRecord?
    @State private var cachedIPA: CachedIPARecord?
    @State private var ipaError: String?
    @State private var showingAttachSheet: Bool = false
    @State private var tweakError: String?
    /// The first fill has finished here, successfully or not. A failed fill is
    /// not retried on every app switch; see the `.task` that sets it.
    @State private var triedTweakFill = false
    @State private var buildOptions = BuildOptions()
    /// The options the running build launched with (`runBuild`): what the
    /// build card's pills show while it runs, so a pick changed meanwhile, for
    /// the next Build & Install, doesn't relabel the build in flight.
    @State private var launchedOptions: BuildOptions?
    @State private var showingOptions = false
    @State private var showingEditSheet = false
    /// An Apple TV app's build that stopped because its extensions need
    /// more of the week's App IDs than are left: the question, until it's
    /// answered (`extensionsOffer(in:)`).
    @State private var extensionsOffer: ExtensionsOffer?
    /// Get an older version…'s sheet (`AppStoreVersionsSheet`).
    @State private var showingOlderVersions = false
    /// Get again's question, from ⋯ (`AppStoreMoreMenu`).
    @State private var confirmingGetAgain = false
    /// A file dragged over the IPA section.
    @State private var ipaDropTargeted = false
    @State private var deviceCheck: DeviceCheck?
    @State private var pendingCancel: AppRecord?
    /// The app whose unverified decrypt the user is being asked about, while
    /// "Use it anyway…"'s confirmation is up (C-UNVERIFIED).
    @State private var confirmingUnverified: String?
    /// What the last export from this pane wrote, for its confirmation and
    /// Show in Finder. Goes when the next build starts or the app changes.
    @State private var exported: IPAExportedRecord?
    /// Where the last build of this app delivered, for the status line:
    /// gone when the next build starts or another app is shown.
    @State private var delivered: Delivered?
    /// The device the bar named as Build & Install started: where a Sideload
    /// build's status line says it went, since the CLI's install stage names
    /// none.
    @State private var launchedDevice: String?
    /// The app whose Save IPA… is writing, for its spinner. What keeps a
    /// second save from starting is `saveIPAPending`.
    @State private var savingIPA: String?
    /// From Save IPA…'s press until its save ends, the Save panel included:
    /// a second press, on this page or another, starts nothing.
    @State private var saveIPAPending = false
    /// How the last Save IPA… ended, for the app it was for; gone when
    /// another app, or another pin, is shown.
    @State private var saveOutcome: SaveIPA.Outcome?
    /// The folder the last Save IPA… panel chose, where the next one opens;
    /// empty until the first, which is also when the page's note shows.
    /// Written only once a Save panel has answered (`saveIPA`).
    @AppStorage(SaveIPA.folderKey) private var saveIPAFolder = ""

    /// What the last `--reconcile` said about itself, as opposed to what it
    /// changed — which arrives separately, as a re-reported delivery state on
    /// the store. Both halves are needed: a check that reached no device
    /// leaves the states looking exactly like a check that found everything in
    /// order, so without this the button would appear to confirm a delivery it
    /// never looked at.
    private enum DeviceCheck: Equatable {
        /// No warning: the line naming the device it asked
        /// (`ReconcileOutcome.cleanLine`).
        case clean(String)
        case warned([String])
    }

    /// Which app the log panel and `buildState` currently describe. Set from
    /// the per-app reset below, read by `handle(event:owner:)` to drop events
    /// from a build belonging to some other app — see the reset's comment.
    @State private var logOwner: String?

    /// Written out rather than left to the synthesised memberwise initializer,
    /// which is what this file already did. The one thing worth noticing here
    /// is what is *absent*: no parameter has a default. `tweaksStore` used to
    /// have one — `= nil`, falling back to a store built on the spot — and a
    /// dependency a view can be constructed without is a dependency it will
    /// quietly hold a second copy of.
    init(
        app: AppRecord,
        runner: CLIRunner,
        store: ConfigStore,
        artwork: ArtworkStore,
        devices: DevicesStore,
        tweaksStore: TweaksStore,
        staged: StagedIPAStore,
        appStore: AppStoreStore,
        liveContainer: LiveContainerStore,
        settings: SettingsStore,
        showSettings: @escaping (SettingsRow) -> Void,
        showBuilds: @escaping () -> Void = {},
        showDevice: ((String) -> Void)? = nil,
        appRemoved: @escaping () -> Void = {},
        playCover: PlayCover,
        appUpdates: AppUpdatesStore? = nil,
        setUpLiveContainer: ((String) -> Void)? = nil,
        files: StagedIPAFiles = .inert,
        jit: JITStore? = nil,
        xcodeTV: XcodeTVStore? = nil,
        commands: MainWindowCommands? = nil
    ) {
        self.app = app
        self.runner = runner
        self._store = ObservedObject(wrappedValue: store)
        self.artwork = artwork
        self.devices = devices
        self.tweaksStore = tweaksStore
        self.staged = staged
        self.appStore = appStore
        self.liveContainer = liveContainer
        self.settings = settings
        self.showSettings = showSettings
        self.showBuilds = showBuilds
        self.showDevice = showDevice
        self.appRemoved = appRemoved
        self.playCover = playCover
        self._appUpdates = ObservedOptionalObject(wrappedValue: appUpdates)
        self.setUpLiveContainer = setUpLiveContainer
        self.files = files
        self._jit = ObservedOptionalObject(wrappedValue: jit)
        self._xcodeTV = ObservedOptionalObject(wrappedValue: xcodeTV)
        self._commands = PassedThrough(wrappedValue: commands)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
                .padding(.horizontal, Metrics.paneGutter).padding(.vertical, Metrics.sectionGap)
            // A hidden Open with JIT session of this app: one line, with
            // Show and Stop (spec §7.2).
            if let jit, let s = jit.session, s.key.app == app.name, s.hidden {
                JITSessionLine(store: jit, session: s)
                    .padding(.horizontal, Metrics.paneGutter).padding(.bottom, Metrics.innerPadding)
            }
            Divider().background(Palette.line)

            // The build card is the column's first part, in the scroll view
            // with the rest: the device line sits beside the button it
            // describes, and what wraps in the card (a long device name, an
            // out-of-date app's reasons) takes the scroll view's height, never
            // the header's place.
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                    ForEach(Self.column, id: \.self) { part in
                        columnPart(part)
                    }
                }
                .padding(.horizontal, Metrics.paneGutter).padding(.vertical, Metrics.sectionGap)
            }
        }
        .background(Palette.bg)
        // The window keeps the app's name (the Window menu, Mission Control),
        // and the toolbar stops repeating the header's (D§6.1 item 8), where
        // SwiftUI can remove it: macOS 15 and later.
        .navigationTitle(app.shownName)
        .modifier(HidesToolbarTitle())
        .task(id: app.id) {
            await refreshLastBuild()
        }
        // Open with JIT's readiness for this app on the device a build would
        // go to: again when the app, that device, or its cable changes (a
        // device that moves between the cable and Wi-Fi keeps its udid).
        .task(id: "\(app.name)|\(jitDevice?.udid ?? "")|\(jitDevice?.connectionType.rawValue ?? "")") {
            if let jit, let udid = jitDevice?.udid { await jit.refresh(app: app.name, udid: udid) }
        }
        // And once a build ends, so a Build & Install that just finished is
        // seen (S5); not as one starts, which a check has nothing to learn
        // from (the release review).
        .onChange(of: store.buildingApp == nil) { idle in
            guard idle, let jit, let udid = jitDevice?.udid else { return }
            Task { await jit.refresh(app: app.name, udid: udid) }
        }
        // The sheet, over this pane, for the device the store kept (B7): a
        // pulled cable empties the live list as the session ends. Its
        // dismissal hides only a sheet the store still has open; one the
        // store closed (Stop's question, Done, Hide) is already closed.
        .sheet(isPresented: Binding(
            get: { jit?.sheetFor?.app == app.name },
            set: { if !$0, jit?.sheetFor?.app == app.name { jit?.hide() } }
        )) {
            if let jit, let device = jit.sheetDevice {
                OpenWithJITSheet(store: jit, app: app, device: device,
                                 check: jit.check(app: app.name, udid: device.udid))
            }
        }
        // Every piece of per-app state resets together on a selection change.
        // ContentView builds us without an `.id(app.id)`, so SwiftUI reuses
        // this view across app switches and *all* @State survives — which we
        // can't fix from here, only compensate for. Missing `buildState` and
        // `logLines` from this list was the actual defect: `buildOptions` was
        // cleared, so the pills describing the running build vanished, while
        // `isBuilding` (derived from the leaked `buildState`) stayed true and
        // froze the pills and the options chevron for an app with no build
        // running at all, its log still filling the pane.
        //
        // Trade-off, stated plainly: a build started for app A and then
        // navigated away from loses its visible log — switching back shows an
        // empty panel, not A's output. That is the lesser evil versus
        // attributing A's log and A's frozen controls to app B. The build
        // itself is deliberately NOT canceled here: it is a real subprocess
        // that will finish signing and installing, and killing it on a stray
        // sidebar click would be worse than losing the transcript. It stays
        // visible where it matters instead — `store.buildingApp` keeps the
        // sidebar's Remove disabled until it finishes (see `runBuild`).
        .task(id: app.id) {
            logOwner = app.id
            ipaError = nil
            tweakError = nil
            buildOptions = BuildOptions()
            buildState = .idle
            deliveryRefreshPending = false
            logLines = []
            exported = nil
            delivered = nil
            confirmingGetAgain = false
            // The note belongs to the app it was run for, so it goes. The
            // *spinner* deliberately does not live here any more: it is
            // `store.checkingApp`, because a view-local flag reset on every
            // selection change told the user a check had finished merely
            // because they clicked away and back — re-enabling the button and
            // letting a second `--reconcile` race the first on log.sqlite.
            deviceCheck = nil
        }
        // Get (free)'s confirmation lives in the store, by app, so it isn't
        // reset with the rest. Leaving an app gives up its confirmation and
        // any status read still running for one: otherwise that dialog
        // opened by itself on coming back, maybe hours later, naming an
        // Apple ID read back then (the try14 delta audit's D14-APP-1).
        .onChangeWithPrevious(of: app.id) { left, _ in
            appStore.cancelClaim(app: left)
        }
        // Keyed on the version pin as well as the app, because the IPA
        // section answers "which IPA will the next build use", and `preferred_version`
        // is exactly what decides that. `app.id` is `app.name`, which an options
        // edit can never change, so a `latest` → `20.1` edit used to leave the
        // card confidently naming the IPA resolved for the old pin — directly
        // under the field that had just invalidated it, and the difference
        // between a cached build and re-downloading 134 MB. One key covers both
        // triggers, so first appearance still fetches exactly once.
        .task(id: "\(app.id)\u{0}\(app.preferredVersion)") {
            cachedIPA = nil  // don't show the old app's / old pin's answer while re-resolving
            saveOutcome = nil
            await refreshCachedIPA()
            // Same key, for the same reason: `cached_version` is the file the
            // pin selects. After the cache read, so the CLI's two answers about
            // the cache are never from different moments.
            await appStore.checkVersion(app: app.name, context: versionContext)
            // What Get waits for (B5): the check above read the setup from
            // files; with no answer from it, status, once.
            await appStore.checkSetupIfUnknown()
        }
        // A drop or get for this app staged a new file: the card is now stale.
        // Artwork is `ContentView`'s, which watches every app's completions so
        // an icon refreshes even when its pane is not the one open.
        .onChange(of: appStore.completions[app.name]) { _ in
            Task { await refreshCachedIPA() }
        }
        // An update of this app staged a new IPA and built it, without going
        // through `appStore`: the cached-IPA card and the last build are stale.
        .onChange(of: appUpdates?.lastFinished) { finished in
            guard let finished, finished.apps.contains(app.name) else { return }
            Task {
                await refreshCachedIPA()
                await refreshLastBuild()
            }
        }
        // The tweak library, which is where the attached rows get a name and a
        // version instead of a filename.
        //
        // Loaded here even though the store is `ContentView`'s, because nothing
        // else fills it in time: `ContentView` loads it on entering the Tweaks
        // *section*, and the app the window opens on is selected before the user
        // has been anywhere. A user who never visits Tweaks would see filenames
        // for the whole session and then watch them improve the moment they
        // happened to open the Attach sheet, which loads this same store.
        //
        // Its own `.task` rather than a line added to one above, because
        // neither wants to wait on the other: `refreshLastBuild` is a
        // `--builds` subprocess and this is a `--tweaks` one, and in sequence
        // the names would land after the build history rather than beside it.
        // The pane does not wait for either — every row is already correct with
        // the filename it has always shown, and the metadata arrives on top.
        //
        // **Gated on `hasRead` and on its own attempt, never on the list being
        // empty.** This view is
        // built without an `.id(app.id)`, so it is reused across app switches
        // and this task re-runs on every sidebar click; the store outlives all
        // of them. `tweaks.isEmpty` cannot tell "not loaded yet" from "the load
        // failed" or "the library really is empty", and both of those are
        // states this app reaches — `--tweaks` off PATH is documented, and a
        // moved `tweaks_dir` under a config.yaml that still lists tweaks is the
        // other. Either one turns a result-shaped guard into a doomed
        // subprocess per navigation, plus a re-raised banner per navigation
        // because the reset task above nils `tweakError` on each app change.
        // That is the defect `8c6ac07` fixed for `devices` in this same file;
        // an explicit load flag is the same answer. `hasRead` is set only by a
        // successful read, so a silent read that failed in Canister or Repos
        // does not count as the fill; `triedTweakFill` stops this view's own
        // failed fill from repeating on each click.
        //
        // The gate costs almost nothing in staleness now that the store is
        // shared. Everything that changes what a .deb is *called* lives in the
        // Tweaks section — Update renames the file, Delete removes it — and
        // `ContentView` reloads this store on every entry there; the Attach
        // sheet, the only way to add a row, reloads it on open. What is left is
        // a .deb replaced outside the app between two loads, which shows one
        // stale name until the next visit to either — and which showed a
        // filename before any of this existed.
        .task(id: app.id) {
            // An app with nothing attached has no row to name, so it does not
            // pay for the library: the Attach sheet loads this same store when
            // it opens, which is the only place an app in that state can get a
            // tweak from.
            guard !app.tweaks.isEmpty, !tweaksStore.hasRead, !triedTweakFill else { return }
            do {
                _ = try await tweaksStore.loadTweaks()
                triedTweakFill = true
            } catch {
                // A canceled load is not a failed one — `ContentView`'s
                // stance, and it holds here for the same reason: leaving the
                // pane cancels this task, `CLIRunner` reports the SIGTERM'd
                // child as an ordinary non-zero exit, and the error that comes
                // back is indistinguishable from a real failure. Clicking
                // another row in the merged sidebar is an ordinary gesture and
                // must not leave a banner behind.
                guard !Task.isCancelled else { return }
                triedTweakFill = true
                // Said rather than swallowed, because the failure is otherwise
                // invisible: the rows degrade to exactly what they used to
                // show, so the user sees filenames here and full names one
                // click away in the Tweaks section with nothing to explain it.
                tweakError = "Couldn't read your tweak library, so these rows show "
                    + "filenames: \(CLIFailure.afterLabel(error))"
            }
        }
        // Deliberately no `.onDisappear { buildTask?.cancel() }`. It read as
        // tidy-up and was a kill switch: this view is removed from the
        // hierarchy on any sidebar-section change (ContentView.sectionContent
        // switches this whole branch out), so clicking "Devices"
        // during a livecontainer build SIGTERM'd the CLI and SIGKILL'd it two
        // seconds later, mid-`set_file_contents`. That leaves LiveContainer
        // holding a truncated .ipa, skips `_build_one`'s `finally:
        // shutil.rmtree(tmp_root)` so a multi-hundred-MB temp dir leaks, and
        // writes no delivery row — so the app then says "Not sent to a
        // device yet" over a corrupt file sitting on the phone. A navigation
        // gesture is the least deliberate input in the app and that was the most
        // destructive thing it can do, with no confirmation and no undo.
        //
        // The Task it canceled is safe to outlive us. Every write it makes to
        // this view's state goes through the `logOwner == owner` guard, so it
        // repaints nothing; `store.endBuild(appName:)` only releases the slot
        // it claimed; and `store` is a reference the Task legitimately
        // co-owns — it is where an in-flight build is *supposed* to be visible
        // once this view is gone (`SidebarView` reads `buildingApp` to keep
        // Remove disabled). `runBuild`'s tail refreshes the delivery badges on
        // the store unconditionally for the same reason: a build that finishes
        // while the user is in another section must still update them.
        .sheet(isPresented: $showingEditSheet) {
            EditAppSheet(
                app: app, store: store, liveContainer: liveContainer, devices: devices,
                settings: settings,
                stagedVersion: cachedIPA.flatMap { $0.exists ? $0.version : nil },
                // The bundle id's artwork, not `image(for: app)`: it's the
                // app's own icon, which Remove previews, never the custom one.
                appIcon: artwork.image(for: app.bundleId),
                onClose: { showingEditSheet = false },
                // The way the page's other Settings buttons go: the sheet
                // closes, and the window shows the Settings page at the App
                // Store Connect key. The sheet asks first while its changes
                // aren't saved.
                onOpenSettings: {
                    showingEditSheet = false
                    showSettings(.appStoreConnectKey)
                },
                onRemoved: appRemoved
            )
        }
        // Confirmed rather than immediate, because what a cancel costs depends
        // on where the build has got to and the user cannot see that from the
        // button. Shared with the sidebar's copy so the two cannot drift.
        .stopBuildConfirmation(
            presenting: $pendingCancel,
            name: \.shownName,
            consequence: { store.cancelConsequence },
            waitingForPlayCover: store.waitingForPlayCover != nil
        ) { store.cancelBuild(appName: $0.name) }
        // An Apple TV app's extensions need more of the week's App IDs than
        // are left: the same build again, for the same TV, without them, or
        // nothing. The message is the build's own. The value is passed to
        // the button rather than re-read: dismissing clears the binding.
        .confirmationDialog(
            XcodeTVText.extensionsOfferTitle,
            isPresented: Binding(
                get: { extensionsOffer?.app == app.name },
                set: { if !$0 { extensionsOffer = nil } }
            ),
            titleVisibility: .visible,
            presenting: extensionsOffer
        ) { offer in
            Button(XcodeTVText.installWithoutExtensions) { installWithoutExtensions(offer) }
                .defaultButton()
            Button(XcodeTVText.cancel, role: .cancel) {}
        } message: { offer in
            Text(offer.message)
        }
        // An Apple TV app on a free Apple ID: Build & Install waits for
        // Xcode's setup for the TV it goes to, so ask it as the page appears,
        // not only when Settings or a TV's page shows (at most once every
        // 5 s), and again when the pick changes.
        .task(id: xcodeTVsAsked) {
            for tv in xcodeTVsAsked { await xcodeTV?.refresh(tv: tv) }
        }
    }

    /// The extensions offer's answer: the build that stopped, with the same
    /// options (its TV, if one was picked), plus `--no-extensions`. Stop's
    /// question and the status line name that build's TV (`offer.deviceName`),
    /// not whatever the bar names by the time the offer is answered.
    private func installWithoutExtensions(_ offer: ExtensionsOffer) {
        guard jitWait == nil, offer.app == app.name else { return }
        let options = offer.options
        launchedDevice = offer.deviceName
        store.launchBuild(
            appName: app.name,
            delivery: options.effectiveDelivery(for: app.delivery),
            clearingDevicePick: options.usesDevicePick,
            deviceName: launchedDevice
        ) { await runBuild(options: options) }
    }

    /// The header: the app's icon, name and bundle ID, and Edit App… at its
    /// right end. Building is the build card's, under it (`buildCard`).
    private var head: some View {
        HStack(spacing: 12) {
            AppIcon(displayName: app.shownName, size: 44, image: artwork.image(for: app))

            VStack(alignment: .leading, spacing: 2) {
                // One line, like the bundle id below it. Edit App… beside
                // it holds priority, so this column is where a narrow
                // header's shortfall lands.
                Text(app.shownName)
                    .tightTitle()
                    .lineLimit(1)
                    .truncationMode(.tail)
                // The header's shock absorber. Everything to the right of the
                // Spacer is pinned to its intrinsic width, so this is what
                // gives when the window narrows — and a truncated bundle id is
                // the cheapest thing on this row to lose, from the middle.
                Text(Self.identityLine(app))
                    .font(AppFont.mono)
                    .foregroundStyle(Palette.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: Metrics.controlGap)

            EditAppButton { showingEditSheet = true }
                // Satisfied before the name and bundle id beside it, so a
                // narrow header cuts those rather than "Edit App…" to "E…".
                .layoutPriority(1)
        }
        // The sidebar's Edit App… for this app: it selects this page and
        // asks for the sheet (`ConfigStore.editAppRequest`), here whether
        // the page was showing or not.
        .task(id: "\(app.id)\u{0}\(store.editAppRequest ?? "")") {
            guard store.editAppRequest == app.name else { return }
            store.editAppRequest = nil
            showingEditSheet = true
        }
        // The sidebar's Update chip for this app, the same way
        // (`ConfigStore.updateRequest`): the update opens when the update
        // line's Update… would, with the same checks. Otherwise the click
        // only showed this page, as a click on the row does.
        .task(id: "\(app.id)\u{0}\(store.updateRequest ?? "")") {
            guard store.updateRequest == app.name else { return }
            store.updateRequest = nil
            if updateOpens { openUpdate() }
        }
        // The App menu's Build & Install for this app, the same way
        // (`ConfigStore.buildRequest`): the build starts when the page's
        // Build & Install would start it.
        .task(id: "\(app.id)\u{0}\(store.buildRequest ?? "")") {
            guard store.buildRequest == app.name else { return }
            store.buildRequest = nil
            if !buildWaits { startBuild() }
        }
        // What the App menu's items may do, while this page shows and says
        // it: taken back as the page goes or says something else.
        .task(id: menuCommands) {
            guard let commands else { return }
            let shown = commands.show(menuCommands)
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)) }
            commands.hide(shown)
        }
    }

    /// The build card (D§6.1 set 2): the device line with Change and Build &
    /// Install's buttons on one row, the status under it, then the option
    /// pills and the links.
    private var buildCard: some View {
        BuildCard {
            buildTargetBar
        } build: {
            buildButtons
        } status: {
            statusRow
        } options: {
            optionPills
        } links: {
            buildLinks
        }
    }

    /// A pill for each option the build carries (`BuildOptionPills`), named
    /// as `label(for:)` names it; they wait while this app builds.
    private var optionPills: some View {
        BuildOptionPills(
            pills: headerOptions.activeOptions.map { BuildOptionPills.Pill(option: $0, label: label(for: $0)) },
            isDisabled: isBuilding,
            onClear: { clear($0) }
        )
    }

    /// Build & Install, Stop while this app builds and ⌄ for Build options:
    /// the right end of the build card's device row, which places each one
    /// (`DeviceRowLayout`). While this app doesn't build, Stop's room takes
    /// Stop's place: the row counts it, so the buttons sit where they will
    /// while it builds. Beside the device line, Stop shows left of Build &
    /// Install, in that room; under the line, right after Build & Install.
    ///
    /// Two sizes on this row, and only two: the primary action at its own
    /// size, every secondary control at `.small`. A chevron at Build &
    /// Install's 30pt would be a secondary affordance drawn at the primary's
    /// height.
    private var buildButtons: some View {
        // A group, not a stack: each button is the row's to place.
        Group {
            // Gated on the *shared* flag, not the local `buildState`: after
            // an app switch `buildState` is reset (see the per-app task) so
            // this button would otherwise happily start a second concurrent
            // build, and there is exactly one `buildingApp` slot and one log
            // panel to hold it.
            // Launched through the store, not a local `Task {}`, so
            // something other than this pane can stop it: the pane is torn
            // down by any sidebar-section change, and a build that wedges
            // after the user clicks away would otherwise be unstoppable short
            // of quitting the app. See `ConfigStore.launchBuild`.
            // Its label stays "Build & Install" whatever the last build
            // did; the status line says how that went (D§6.1 item 1).
            buildAndInstall
                .disabled(buildWaits)
                .help(buildButtonHelp)

            if store.buildingApp == app.name {
                stopButton { pendingCancel = app }
                    .deviceRowStop()
            } else {
                stopButton {}
                    .deviceRowReserve()
            }

            Button {
                showingOptions = true
            } label: {
                Symbols.buildOptions.image(size: 10)
            }
            .controlSize(.small)
            .help("Build options")
            // The glyph's own name is "Go Down", which is what VoiceOver
            // read for this button; `.help` is a tooltip, not a name.
            .accessibilityLabel("Build options")
            .disabled(isBuilding)
            .popover(isPresented: $showingOptions, arrowEdge: .bottom) {
                buildOptionsPopover
            }
        }
    }

    /// Build & Install: the page's filled button, or bordered while the app
    /// has no IPA (`filledButton`), so the page has one filled button at a
    /// time, or none.
    @ViewBuilder
    private var buildAndInstall: some View {
        if filled == .buildAndInstall {
            BuildButton(title: Self.buildLabel, state: buildState) {
                startBuild()
            }
        } else {
            Button(Self.buildLabel) { startBuild() }
                .buttonStyle(Self.waitingBuildStyle)
        }
    }

    static let buildLabel = "Build & Install"

    /// Whether Build & Install waits: what disables the page's button, and
    /// the App menu's Build & Install with it (`menuCommands`).
    ///
    /// While anything holds the busy slot (`ConfigStore.buildSlotTaken`): a
    /// build, a device check, a re-sign, a Reinstall… or an update of any
    /// app (the slot is one, spec 4.5). `launchBuild` refuses a press while
    /// the slot is held, so the button waits rather than look ready and do
    /// nothing. Its tooltip says what holds the slot (`Busy.explanation`).
    /// Nor while this app's source IPA is being replaced: a build started
    /// mid-get would read whichever file happened to sit at the canonical
    /// name.
    /// And while the bar waits for a pick, or the target has no
    /// LiveContainer (spec §5b): the build could only fail. And while the
    /// cache has said there's no IPA (B3).
    /// Nor while this app is open with JIT (S6): the install would close
    /// it. `startBuild` refuses it too.
    /// `BuildButton` also waits on its own while `buildState` is `.running`.
    /// The two can't split: every build that runs holds the build slot, so
    /// `store.buildingApp != nil` covers it here, and the App menu with it.
    private var buildWaits: Bool {
        store.buildSlotTaken || appStore.isBusy(app.name)
            || buildRefusal != nil || barTarget.blocksBuild || ipaWait != nil
            || jitWait != nil
    }

    /// What the App menu's items may do while this page shows
    /// (`MainWindowCommands`): Build & Install as the page's own waits
    /// (`buildWaits`), and Update… as the update line's, which shows only
    /// when the line offers it (`updateOpens`).
    private var menuCommands: AppPageCommands {
        AppPageCommands(app: app.name, canBuild: !buildWaits, canUpdate: updateOpens)
    }

    /// Build & Install while it isn't the filled button: bordered, not
    /// prominent. A value, so a test can say which.
    static let waitingBuildStyle = BorderedButtonStyle()

    /// The page's one filled button, or none: Build & Install, or the App
    /// Store row's Get latest from App Store or Get (free).
    enum FilledButton: Equatable {
        case buildAndInstall, getLatest, getFree, none

        /// The App Store row's button this is, for the row to fill
        /// (`AppStoreSourceRow.filled`), or nil when it isn't one of the
        /// row's.
        var rowButton: AppStoreSourceRow.GetButton? {
            switch self {
            case .getLatest: return .getLatest
            case .getFree: return .getFree
            case .buildAndInstall, .none: return nil
            }
        }
    }

    /// Which button is filled: Build & Install while the app has an IPA.
    /// While the cache has said there's none (`missingIPA`), whatever else
    /// Build & Install waits for, the button the App Store row shows for
    /// getting the app (`rowButton`, `AppStoreSourceRow.getButton`), when
    /// it's the next step: Get latest from App Store, or Get (free) for a
    /// free app the Apple ID doesn't have yet. Open in App Store is never
    /// filled: Graft doesn't steer anyone toward buying. With it, or with no
    /// App Store row on the page (an Apple TV app), no button is filled.
    /// Build & Install is bordered whenever it isn't the one.
    static func filledButton(missingIPA: String?, rowButton: AppStoreSourceRow.GetButton?) -> FilledButton {
        guard missingIPA != nil else { return .buildAndInstall }
        switch rowButton {
        case .getLatest?: return .getLatest
        case .getFree?: return .getFree
        case .openInStore?, nil: return .none
        }
    }

    /// `filledButton` for this page: what Build & Install and the App Store
    /// row both read.
    private var filled: FilledButton {
        Self.filledButton(missingIPA: ipaWait, rowButton: rowGetButton)
    }

    /// Stop, beside Build & Install while this app builds. The rest of the
    /// time the device row keeps its room (`buildButtons`).
    private func stopButton(_ action: @escaping () -> Void) -> some View {
        Button("Stop", action: action)
            .controlSize(.small)
            .help("Stop this build")
    }

    /// The links at the foot of the build card (`BuildLinks`), each waiting
    /// for what it waits for where else it's offered.
    private var buildLinks: some View {
        BuildLinks(
            // Build without installing: one build with Skip install (D§6.1
            // item 9). It waits for what Build & Install waits for, a device
            // aside.
            withoutInstalling: BuildLinks.Entry(
                isDisabled: store.buildSlotTaken || appStore.isBusy(app.name)
                    || buildRefusal != nil || ipaWait != nil || jitWait != nil,
                help: jitWait ?? buildRefusal ?? store.busy?.explanation ?? ipaWait ?? NoDeviceLine.buildHelp,
                action: { startBuild(installing: false) }
            ),
            // Where Build options offers it, with Build options' gate and
            // tooltip (`MacBuildSection` there).
            macBuild: Self.offersMacBuild(app.platform)
                ? BuildLinks.Entry(
                    isDisabled: macBuildDisabled,
                    help: macBuildTip,
                    action: { startMacBuild() }
                )
                : nil,
            playCover: playCover,
            openWithJIT: jitLink
        )
    }

    /// Open with JIT… in the link row, under the rule the header's button
    /// had (`BuildLinks.offersOpenWithJIT`); nil where it had none.
    private var jitLink: BuildLinks.Entry? {
        guard let jit, let device = jitDevice, let check = jitCheck, BuildLinks.offersOpenWithJIT(check) else {
            return nil
        }
        let why = jitDisabled(check: check, device: device, jit: jit)
        return BuildLinks.Entry(isDisabled: why != nil, help: why ?? JITStore.buttonHelp(appName: app.shownName),
                               action: { openWithJIT(jit, device: device) })
    }

    /// The page's column under the header, top to bottom (D§6.1 set 2): the
    /// build card, then what's said about the build (the update line, then
    /// the problem cards), then the IPA card and the Tweaks card under it,
    /// each the column's full width, then the build log. A value, so a test
    /// reads the order.
    enum ColumnPart: Hashable {
        case buildCard, updateLine, cards, ipa, tweaks, log
    }

    static let column: [ColumnPart] = [.buildCard, .updateLine, .cards, .ipa, .tweaks, .log]

    @ViewBuilder
    private func columnPart(_ part: ColumnPart) -> some View {
        switch part {
        case .buildCard:
            buildCard
        case .updateLine:
            updateLine
        case .cards:
            encryptedBinariesCard
            lastBuildFailureCard
            nextStepCard
            exportedCard
        case .ipa:
            // The drop on the card, so all of it takes a dropped IPA, not
            // only the part the section's content covers. The card is as
            // tall as what it holds, however long the tweaks under it run.
            ipaSection.droppableInputCard(isTargeted: $ipaDropTargeted) { providers in
                IPADrop.accept(providers, onPick: { stageIPA($0) }, onError: { ipaError = $0 })
            }
        case .tweaks:
            // A long list grows down the column.
            tweaksSection.inputCard()
        case .log:
            logSection
        }
    }

    /// The header's second line: the bundle ID, and nothing else (D§6.1 item
    /// 7). The delivery mode is the bar's ("Delivers to LiveContainer on …")
    /// and Edit App…'s; the version builds use is the IPA line's, with a "Held at
    /// 1.2.0" chip when the app is held. "latest" meant nothing to a new user.
    ///
    /// A static function taking the record: a test can read what this line
    /// says without hosting the pane.
    static func identityLine(_ app: AppRecord) -> String {
        app.bundleId
    }

    /// Where Build & Install would send this app, resolved from the polled
    /// device list on every draw.
    ///
    /// Read straight off `devices` rather than cached in `@State`: the store is
    /// `ContentView`'s, kept current on a 5s timer while the window is key, so
    /// a phone plugged in or unplugged moves this line within a tick. A cached
    /// copy would be exactly the stale one-shot answer this pane was just
    /// rescued from — see `devices`'s doc comment.
    ///
    /// Everything passed here is a fact this view already holds, handed over
    /// undigested. The bar's own resolver makes every decision about what they
    /// mean together, so its tests can see all of them.
    ///
    /// The app's device pick (`ConfigStore.devicePick(for:)`, set by the bar's
    /// Change menu and by Build options' Device picker) is passed in because
    /// it is what Build & Install actually does: it goes onto the invocation
    /// as `--device <udid>` (see `BuildOptions.Option.cliArgs`), and
    /// `installer.resolve_target` then installs there and nowhere else — the
    /// pick *replaces* the default. Without it this bar named the default
    /// phone while the header showed a `device: <other phone>` pill forty
    /// points away, and one of the two was lying on every build with a pick.
    /// `remembered` names an unplugged default (`device-seen`).
    ///
    /// `deviceErrors` and `hasLoaded` are the two facts that decide whether an
    /// empty `devices` array means anything. Both are already read elsewhere in
    /// this app for exactly that purpose — the popover below shows the first,
    /// `SidebarView` gates its empty state on the pair — and the bar was the
    /// one surface that took `devices.isEmpty` at face value.
    ///
    /// `notDelivering` is `runOptions.deliverySuppressor`, the typed half of
    /// the same question `launchBuild` asks with these options a few hundred
    /// lines down via `effectiveDelivery(for:)`. Reading `app.delivery` raw here
    /// is what made this bar promise an install for a run with Dry run ticked.
    ///
    /// The *option* rather than the reason string that call's answer carries,
    /// and that is the difference between two sentences on this bar: Dry run and
    /// Install skipped suppress delivery identically and treat the phone
    /// completely differently, and a `String?` cannot tell the resolver which
    /// one it is holding. See `BuildOptions.Option.stillResolvesDevice`.
    private var buildTargetBar: some View {
        BuildTargetBar(
            target: barTarget,
            devices: appDevices,
            delivery: app.delivery,
            pick: store.devicePick(for: app.name),
            onPick: { udid in store.pickDevice(udid, for: app.name, name: deviceName(udid)) },
            onMakeDefault: { udid in
                Task { app.platform == .tvos ? await makeDefaultTV(udid) : await makeDefault(udid) }
            },
            onSetUpLiveContainer: setUpLiveContainer,
            onChange: { showSettings(BuildTargetBar.settingsRow(platform: app.platform)) },
            onOpenTV: showDevice,
            platform: app.platform,
            // Names the LiveContainer button as the device's page does.
            account: store.account,
            unreachable: BuildTargetBar.unreachableNote(
                target: barTarget, devices: appDevices, pick: store.devicePick(for: app.name)
            ),
            // Every device listed, not `appDevices`: the note is about the
            // ones Change leaves out.
            otherPlatformNote: BuildTargetBar.otherPlatformNote(
                target: barTarget, platform: app.platform, devices: devices.devices
            ),
            // Under the device (D§6.1 item 11): devices the CLI couldn't read,
            // beside readable ones.
            moreUnreadable: BuildTargetBar.moreUnreadableNote(
                target: barTarget, devices: appDevices, errors: appDeviceErrors.count
            ),
            // Build without installing is in the card's links, with or
            // without a device (`buildLinks`), so the line names none.
            buildWithoutInstalling: nil,
            inCard: true,
            deliverySwitch: deliverySwitch
        )
    }

    /// The device line's Switch to LiveContainer or Switch to Sideload
    /// (`BuildTargetBar.switchOffer`), where Edit App could make the same
    /// change (`EditAppSheet.deliverySwitch`); nil where the line has none.
    /// It waits while it runs and while this app builds or updates.
    private var deliverySwitch: BuildTargetBar.DeliverySwitch? {
        guard let delivery = BuildTargetBar.switchOffer(barTarget, platform: app.platform),
              EditAppSheet.deliverySwitch(app, to: delivery, account: store.account) != nil
        else { return nil }
        let wait = store.deliverySwitchWait(app.name)
        let record = app
        return BuildTargetBar.DeliverySwitch(
            delivery: delivery,
            isDisabled: wait != nil || store.switchingDelivery.contains(app.name),
            help: wait,
            failure: store.deliverySwitchFailures[app.name]?.message,
            // Not tied to this page: a switch outlives a click elsewhere,
            // as a build does, and its failure waits on the store.
            action: { [store] in Task { await store.switchDelivery(of: record, to: delivery) } }
        )
    }

    /// Build & Install's press, and through `installOffered` the offered
    /// Build & Install's (spec §11.1), which picks its device first. The
    /// store claims the slot synchronously and refuses a second launch, so a
    /// double-click cannot start two builds.
    ///
    /// Never while this app is open with JIT (S6, the release review's J3):
    /// the install would close it and end the session. Both buttons wait
    /// for it already; this refuses whatever press reaches here anyway (one
    /// that came before the pane redrew), and makes no pick.
    ///
    /// `installing` false is Build without installing (D§6.1 item 9): one
    /// build with Skip install on, set on a copy, so Build options' switch
    /// stays as it was.
    private func startBuild(picking offered: AppUpdateText.PaneLine.Offered? = nil, installing: Bool = true) {
        guard jitWait == nil else { return }
        if let offered {
            store.pickDevice(offered.udid, for: app.name, name: deviceName(offered.udid) ?? offered.deviceName)
        }
        let options = installing ? runOptions : runOptions.installSkipped()
        launchedDevice = barTarget.deliveryDevice
        store.launchBuild(
            appName: app.name,
            delivery: options.effectiveDelivery(for: app.delivery),
            // The pick was for this build: it goes when it ends.
            clearingDevicePick: options.usesDevicePick,
            // Stop's question names it.
            deviceName: launchedDevice
        ) { await runBuild(options: options) }
    }

    /// The update line under the build card (spec 4.2, D§6.1 set 2), or,
    /// with the switch off and nothing checked yet, Check for updates now
    /// (spec §11.4). The column's gutters and spacing are its own.
    @ViewBuilder
    private var updateLine: some View {
        if let appUpdates, let plan = appUpdates.plans[app.name],
           let line = AppUpdateText.paneLine(plan, title: app.shownName, mac: mac) {
            AppUpdateLine(
                line: line, isBusy: updateIsBusy,
                help: jitWait ?? (updateWaitsForSetUp ? appStore.setUpReason : AppUpdateText.buttonHelp(plan)),
                failure: appUpdates.dropFailure.flatMap { $0.app == app.name ? $0.message : nil },
                stopUpdatingDisabled: appUpdates.isUpdating || appUpdates.dropping != nil,
                onStopUpdating: { udid in Task { await appUpdates.dropTarget(app: app.name, udid: udid) } },
                offeredBlock: { udid in
                    jitWait ?? offeredInstallBlock(udid, name: line.offered.first { $0.udid == udid }?.deviceName)
                },
                onInstallOffered: installOffered,
                onOpenSettings: { showSettings(.appStoreGroup) },
                hasPick: store.devicePick(for: app.name) != nil,
                onUpdate: openUpdate
            )
        } else if let appUpdates, !appUpdates.checkApps {
            HStack {
                Spacer()
                // How it went (B10), beside the button that asked.
                if let result = appUpdates.checkResult, result.apps == [app.name] {
                    Text(result.message)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(result.failed ? Palette.warn : Palette.textDim)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(result.message)
                }
                Button(AppUpdateText.checkNow) { Task { await appUpdates.checkNow(apps: [app.name]) } }
                    .controlSize(.small)
                    .disabled(appUpdates.isChecking)
            }
        }
    }

    /// Whether the IPA section's message is the free app's offer, which the
    /// section says as plain text rather than in an error banner: a get
    /// refused because the Apple ID doesn't have a free app, with Get
    /// (free) on offer (`NeedsLicense.freeMessage`).
    static func isFreeOffer(_ message: String, license: AppStoreStore.LicenseNeed?) -> Bool {
        message == NeedsLicense.freeMessage && license?.offersClaim == true
    }

    /// Update…: the confirmation for this app.
    private func openUpdate() {
        appUpdates?.openConfirmation(apps: [app.name])
    }

    /// Whether Update… is on the update line and doesn't wait
    /// (`updateIsBusy`): what the sidebar's Update chip checks before it
    /// opens the update (`ConfigStore.updateRequest`).
    private var updateOpens: Bool {
        guard let appUpdates, let plan = appUpdates.plans[app.name],
              AppUpdateText.paneLine(plan, title: app.shownName, mac: mac)?.action != nil else { return false }
        return !updateIsBusy
    }

    /// An offered install's press (spec §11.1): pick its device for the
    /// next Build & Install, then start it, so it installs on the device its
    /// line names rather than the bar's. The pick lasts as any pick does
    /// (spec §11.5).
    private func installOffered(_ offered: AppUpdateText.PaneLine.Offered) {
        startBuild(picking: offered)
    }

    /// Why an offered install on `udid` can't run now, or nil: a Build &
    /// Install picked for that device, as the bar would read it, waits. One
    /// not connected waits rather than going to another device (review
    /// part 2, 3B): a pick never falls back.
    private func offeredInstallBlock(_ udid: String, name: String?) -> String? {
        let target = BuildTargetBar.target(
            devices: appDevices,
            delivery: app.delivery,
            overrideUDID: udid,
            deviceErrors: appDeviceErrors,
            hasLoaded: devices.hasLoaded,
            notDelivering: runOptions.deliverySuppressor,
            account: store.account,
            remembered: appRemembered,
            overrideName: name
        )
        return Self.offeredBlock(target, device: name, account: store.account)
    }

    /// `offeredInstallBlock`'s words: a device that isn't connected says so;
    /// anything else that stops a build says what the bar would.
    static func offeredBlock(_ target: BuildTarget, device: String?, account: AccountMode? = nil) -> String? {
        guard target.blocksBuild else { return nil }
        if case .overrideMissing = target {
            return "\(device ?? "That device") isn't connected. Connect it to install the update there."
        }
        return BuildTargetBar.explanation(for: target, account: account)
    }

    /// The update line's button waits (review S9): for the busy slot (a
    /// build, a device check, an update), and for what stands in this app's
    /// own way: its Get, an update of a tweak it uses, a build refusal, and
    /// a session that has it open with JIT (J3), whose words its tooltip
    /// gives (`jitWait`).
    private var updateIsBusy: Bool {
        Self.updateIsBusy(
            busy: store.busy != nil || appUpdates?.isUpdating == true,
            getting: appStore.isBusy(app.name),
            updatingTweak: tweaksStore.updatingFilename.map { app.tweaks.contains($0) } ?? false,
            refused: buildRefusal != nil,
            setUp: updateWaitsForSetUp,
            openWithJIT: jitWait != nil
        )
    }

    /// `setUp`: the update gets from the App Store, and status says the App
    /// Store isn't set up (B5), so the get would fail. `openWithJIT`: the
    /// app is open with JIT, and the install would close it.
    static func updateIsBusy(busy: Bool, getting: Bool, updatingTweak: Bool, refused: Bool,
                             setUp: Bool = false, openWithJIT: Bool = false) -> Bool {
        busy || getting || updatingTweak || refused || setUp || openWithJIT
    }

    /// This app's plan gets from the App Store and status says the App Store
    /// isn't set up (B5): Update & Install waits, saying so. The plan already
    /// skips the get for what files can tell (`update_plan.setup_missing`);
    /// status knows the rest, another ipatool's sign-in among it.
    private var updateWaitsForSetUp: Bool {
        appUpdates?.plans[app.name]?.getsFromStore == true && appStore.setUpReason != nil
    }

    /// Why a build waits for an IPA, or nil (B3): only once the cache has said
    /// there's none. Nil while the read runs, or when it failed, which are no
    /// answer. `use`: the button on the App Store row that gets the app, by
    /// its label, as the row shows it (`AppStoreSourceRow.GetButton
    /// .namedByIPAWait`): Get latest from App Store, or Get (free) for a free
    /// app the Apple ID doesn't have yet. Nil names none: Open in App Store
    /// (Graft never buys; that button says the rest), and no App Store on
    /// this page.
    static func missingIPA(_ cached: CachedIPARecord?, use: String?) -> String? {
        guard cached?.exists == false else { return nil }
        guard let use else { return "Add a decrypted IPA first: drop one on the IPA section below." }
        return "Add a decrypted IPA first: drop one on the IPA section below, or use \(use)."
    }

    /// `missingIPA` for this pane's app, on this Mac, naming the button the
    /// App Store row shows (`ipaWaitNames`).
    private var ipaWait: String? {
        Self.missingIPA(cachedIPA, use: ipaWaitNames)
    }

    /// The button every wait for a missing IPA names, from the App Store
    /// row's own choice (`getButton`): the status line, Build & Install's
    /// tooltip and the popover's waits all say this one.
    private var ipaWaitNames: String? {
        Self.ipaWaitNames(getButton, getBlocked: appStore.getBlockedReason, claimBlocked: appStore.claimBlockedReason)
    }

    /// The name of a get button, only while it can run: a Get latest that
    /// waits (for sign-in, an account that's busy, or the App Store being set
    /// up), or a Get (free) whose claim waits, isn't one to use, and
    /// the App Store row under the line says why it waits.
    static func ipaWaitNames(_ button: AppStoreSourceRow.GetButton?, getBlocked: String?,
                             claimBlocked: String?) -> String? {
        switch button {
        case .getLatest where getBlocked != nil, .getFree where claimBlocked != nil: return nil
        default: return button?.namedByIPAWait
        }
    }

    /// The button the App Store row shows for getting this app, as the row
    /// chooses it (`AppStoreSourceRow.getButton`, with the same facts the row
    /// is given), or nil where this page has no App Store: an Apple TV app,
    /// or a Mac where App Store gets don't run (`getsFromAppStore`).
    private var getButton: AppStoreSourceRow.GetButton? {
        guard getsFromAppStore else { return nil }
        return rowGetButton
    }

    /// The button the App Store row draws for getting this app
    /// (`AppStoreSourceRow.getButton`), or nil where the page has no App
    /// Store row: an Apple TV app. On a Mac without Apple silicon the row
    /// still draws Get latest from App Store, disabled, which `getButton`
    /// leaves out: no wait names a get that can't run there.
    private var rowGetButton: AppStoreSourceRow.GetButton? {
        guard app.platform != .tvos else { return nil }
        return AppStoreSourceRow.getButton(
            license: appStore.licenseNeeded[app.name], version: appStore.versions[app.name],
            showsGetLatest: showsGetLatest
        )
    }

    /// Whether the App Store row shows Get latest from App Store as a
    /// button (`AppStoreSourceRow.showsGetLatest`): the row's and the
    /// waits' one answer.
    private var showsGetLatest: Bool {
        AppStoreSourceRow.showsGetLatest(
            license: appStore.licenseNeeded[app.name], version: appStore.versions[app.name],
            downloaded: cachedIPA?.exists == true, updateLine: updateLineShows
        )
    }

    /// This page offers Get latest from App Store: not for an Apple TV app,
    /// and not on a Mac without Apple silicon (`MacSupport.unavailableLine`).
    private var getsFromAppStore: Bool {
        mac.unavailableLine == nil && app.platform != .tvos
    }

    /// The two actions that build without installing (`popoverWait`): Build
    /// for this Mac, in Build options, and Export IPA…, on the IPA line.
    enum PopoverAction { case macBuild, export }

    /// Why Build for this Mac or Export IPA… waits, beyond the build slot, or
    /// nil (the re-verify of B3: both ran with no IPA, and failed with flag
    /// hints). A refusal of every build of the app (`buildRefusal`) stops the
    /// Mac build, never an export, which signs nothing; a missing IPA stops
    /// both.
    static func popoverWait(_ action: PopoverAction, refusal: String?, cached: CachedIPARecord?,
                            use: String?, platform: AppPlatform = .ios) -> String? {
        if action == .macBuild, platform == .tvos { return tvosNotOnMac }
        return (action == .macBuild ? refusal : nil) ?? missingIPA(cached, use: use)
    }

    /// Why an Apple TV app has no Mac build (2.6): the CLI's own refusal
    /// (`TVOS_NOT_ON_MAC`), as a sentence.
    static let tvosNotOnMac = "An Apple TV app doesn't run on a Mac: PlayCover runs iPhone and iPad apps only."

    /// Why Attach… is off, or nil: tweaks don't load in an Apple TV app
    /// (2.6, the CLI's `TWEAKS_NOT_ON_TVOS`).
    static func attachRefusal(_ platform: AppPlatform) -> String? {
        platform == .tvos ? tweaksNotOnTVOS : nil
    }

    static let tweaksNotOnTVOS = "Tweaks are built for iPhone and iPad; they don't load in an Apple TV app."

    /// Where the next Build & Install goes, from the facts the CLI's table
    /// reads. Read by the bar and by Build & Install, which waits while it
    /// `blocksBuild`.
    private var barTarget: BuildTarget {
        BuildTargetBar.target(
            devices: appDevices,
            delivery: app.delivery,
            overrideUDID: store.devicePick(for: app.name),
            deviceErrors: appDeviceErrors,
            hasLoaded: devices.hasLoaded,
            notDelivering: runOptions.deliverySuppressor,
            account: store.account,
            remembered: appRemembered,
            overrideName: store.devicePickName(for: app.name),
            xcodeTV: tvReady
        )
    }

    /// The devices this app builds for (2.6): Apple TVs for an Apple TV app,
    /// iPhones and iPads for every other. The bar, Build options' picker and
    /// an offered install see only these.
    private var appDevices: [DeviceRecord] {
        DevicePlatformFilter.devices(devices.devices, for: app.platform)
    }

    /// usbmux's undescribable devices are iPhones and iPads, never a TV.
    private var appDeviceErrors: [DeviceErrorRecord] {
        app.platform == .tvos ? [] : devices.deviceErrors
    }

    /// Remembered (unplugged) devices are iPhones and iPads: a paired Apple
    /// TV is always listed, reachable or not.
    private var appRemembered: [SeenDeviceRecord] {
        app.platform == .tvos ? [] : devices.remembered
    }

    /// "Make … the default": write it, drop a pick of that device (it is now
    /// just the default), and rescan so every `is_default` reads the new one.
    @MainActor
    private func makeDefault(_ udid: String) async {
        do {
            try await settings.makeDefaultDevice(udid)
        } catch {
            store.lastError = error.localizedDescription
            return
        }
        if store.devicePick(for: app.name) == udid { store.pickDevice(nil, for: app.name) }
        _ = try? await devices.load()
    }

    /// `makeDefault` for an Apple TV (2.6): `default_tv_udid`.
    @MainActor
    private func makeDefaultTV(_ udid: String) async {
        do {
            try await Self.makeDefaultTV(udid, settings: settings, xcodeTV: xcodeTV, account: store.account)
        } catch {
            store.lastError = error.localizedDescription
            return
        }
        if store.devicePick(for: app.name) == udid { store.pickDevice(nil, for: app.name) }
        _ = try? await devices.load()
    }

    /// Write `udid` as the Default Apple TV, then, on a free Apple ID, check
    /// Xcode's setup for the default again at once, past its 5 s, as Settings'
    /// picker does (`AppleTVSettingsSection.rechecksXcodeTV`): the last answer
    /// for the default was the old default's. The check runs on its own, so
    /// the pick and the device list don't wait for it. Settings › Apple TV
    /// isn't on screen while this page is, so the default is checked once.
    @MainActor
    static func makeDefaultTV(_ udid: String, settings: SettingsStore, xcodeTV: XcodeTVStore?,
                              account: AccountMode?) async throws {
        try await settings.makeDefaultTV(udid)
        guard account.isFree, let xcodeTV else { return }
        Task { await xcodeTV.refresh(tv: nil, force: true) }
    }

    /// `popoverWait` for this pane's app, on this Mac, naming the button
    /// `ipaWait` names.
    private func popoverWait(_ action: PopoverAction) -> String? {
        Self.popoverWait(action, refusal: buildRefusal, cached: cachedIPA,
                         use: ipaWaitNames, platform: app.platform)
    }

    /// Why a build or an install of this app waits while it's open with
    /// JIT (S6), or nil: Build & Install, the update line, and `startBuild`.
    private var jitWait: String? {
        JITStore.buildWait(appName: app.shownName, running: jit?.isRunning(app: app.name) == true)
    }

    /// Build for this Mac's gate, the entry's and Build options' alike: the
    /// whole busy slot (`ConfigStore.buildSlotTaken`), since a device check,
    /// a re-sign, a Reinstall… or an update would have `launchBuild` refuse
    /// a press.
    private var macBuildDisabled: Bool {
        Self.macBuildDisabled(slotTaken: store.buildSlotTaken, ipaBusy: appStore.isBusy(app.name),
                              wait: popoverWait(.macBuild))
    }

    private var macBuildTip: String {
        Self.macBuildTip(wait: popoverWait(.macBuild), busy: store.busy?.explanation)
    }

    static func macBuildDisabled(slotTaken: Bool, ipaBusy: Bool, wait: String?) -> Bool {
        slotTaken || ipaBusy || wait != nil
    }

    /// Why Build for this Mac waits, else what it does.
    static func macBuildTip(wait: String?, busy: String?) -> String {
        wait ?? busy ?? macBuildHelp
    }

    /// Build & Install's tooltip: why it waits, in the status line's order
    /// (`AppStatusLine.wait`), an IPA being added in the line's own words,
    /// or what it does.
    private var buildButtonHelp: String {
        jitWait ?? buildRefusal ?? store.busy?.explanation
            ?? (appStore.isBusy(app.name) ? AppStatusLine.text(.addingIPA) : nil) ?? ipaWait
            ?? (barTarget.blocksBuild ? BuildTargetBar.explanation(for: barTarget, account: store.account) : nil)
            ?? "Build and install \(app.shownName)"
    }

    /// The device Open with JIT is for: the one a build of this app goes to,
    /// as the build bar picks it (`JITStore.device`), from the devices the
    /// bar sees. Never an Apple TV: Open with JIT is for an iPhone or iPad on
    /// the cable, so an Apple TV app has none.
    private var jitDevice: DeviceRecord? {
        JITStore.device(pick: store.devicePick(for: app.name), devices: appDevices.filter { !$0.isAppleTV })
    }

    /// The CLI's readiness for this app on `jitDevice`, once asked.
    private var jitCheck: JITCheckRecord? {
        jitDevice.flatMap { jit?.check(app: app.name, udid: $0.udid) }
    }

    /// Why Open with JIT waits: the check's reason (with the device list's
    /// cable for a check that couldn't say), a session already running (one
    /// at a time), Remove on this device, or this app's build.
    private func jitDisabled(check: JITCheckRecord, device: DeviceRecord, jit: JITStore) -> String? {
        JITStore.disabledReason(check: check, appName: app.shownName, deviceName: device.name,
                                connectionType: device.connectionType,
                                livecontainer: app.delivery == .livecontainer,
                                running: jit.isRunning ? jit.session : nil,
                                removing: jit.removing == device.udid,
                                building: store.buildingApp == app.name)
    }

    private func openWithJIT(_ jit: JITStore, device: DeviceRecord) {
        jit.open(app: app.name, appName: app.shownName, device: device,
                 livecontainer: app.delivery == .livecontainer)
    }

    /// Why no build of this app can run on this account, or nil when one can.
    ///
    /// A `delivery: sideload` app left in a config for a free Apple ID —
    /// added while the account was paid, or by hand. The CLI refuses every
    /// build of it (`PaidAccountRequiredError`), so Build & Install and Build
    /// for this Mac are disabled with this as their tooltip, and the build
    /// target bar beneath says the same, rather than offering a press that
    /// can only fail. The way out is the bar's Switch to LiveContainer, or
    /// Edit App…, whose picker stays live for it; an Apple TV app has none.
    ///
    /// An Apple TV app on a free Apple ID builds through the person's own
    /// Xcode once its setup is ready (spec §5.1), and says how until then
    /// (`PaidOnly.xcodeTVSetup`).
    private var buildRefusal: String? {
        Self.buildRefusal(delivery: app.delivery, account: store.account, platform: app.platform,
                          xcodeTV: tvReady, tv: pickedTVName)
    }

    /// The paired Apple TV the bar's pick names, by name: a wait for its
    /// Xcode setup points at its page (`PaidOnly.xcodeTVSetup(for:)`). Nil
    /// with no pick.
    private var pickedTVName: String? {
        guard let tv = Self.buildTV(pick: store.devicePick(for: app.name)) else { return nil }
        return appDevices.first { $0.udid == tv && $0.isAppleTV }?.name
    }

    /// Where Xcode's setup stands for the TV a build goes to, for an Apple TV
    /// app's gates; nil for an iPhone or iPad app, and with no Xcode route
    /// here.
    private var tvReady: XcodeTVReadiness? {
        xcodeTV.flatMap {
            Self.tvReadiness(platform: app.platform, xcodeTV: $0, pick: store.devicePick(for: app.name),
                             devices: appDevices)
        }
    }

    /// `readiness` for an Apple TV app; nil for an iPhone or iPad app, whose
    /// gates never ask.
    static func tvReadiness(platform: AppPlatform, _ readiness: XcodeTVReadiness) -> XcodeTVReadiness? {
        platform == .tvos ? readiness : nil
    }

    /// `tvReadiness` for the Apple TV a build goes to (S3): the bar's
    /// `pick`, else the default, never another TV's answer. Only a pick
    /// paired in Graft (one of `devices`) is judged by its own checklist. One
    /// that isn't (forgotten since it was picked) has none: its answer would
    /// ask to add it, which Settings › Apple TV, Ready for the default, can't
    /// fix. It's judged by the rows about Xcode and its Apple ID alone
    /// (`XcodeTVStore.accountReadiness`), so the bar says it isn't paired
    /// (`BuildTarget.overrideMissing`).
    static func tvReadiness(platform: AppPlatform, xcodeTV: XcodeTVStore, pick: String?,
                            devices: [DeviceRecord]) -> XcodeTVReadiness? {
        guard let tv = buildTV(pick: pick) else { return tvReadiness(platform: platform, xcodeTV.readiness(for: nil)) }
        return tvReadiness(platform: platform, isPairedTV(tv, devices: devices) ? xcodeTV.readiness(for: tv)
                                                                                 : xcodeTV.accountReadiness)
    }

    /// Whether `tv` is an Apple TV paired in Graft, one of `devices`.
    static func isPairedTV(_ tv: String, devices: [DeviceRecord]) -> Bool {
        devices.contains { $0.udid == tv && $0.isAppleTV }
    }

    /// The Apple TV whose Xcode setup is asked for a build's gate: the bar's
    /// `pick` when it's paired in Graft (one of `devices`), else nil, the
    /// default, whose answer has the rows about Xcode and its Apple ID that a
    /// pick that isn't paired is judged by (`tvReadiness`).
    static func checkedTV(pick: String?, devices: [DeviceRecord]) -> String? {
        buildTV(pick: pick).flatMap { isPairedTV($0, devices: devices) ? $0 : nil }
    }

    /// The Apple TV a build goes to, for Xcode's setup: the bar's pick, else
    /// nil, the default. An empty pick is none, as the bar reads it.
    static func buildTV(pick: String?) -> String? {
        guard let pick, !pick.isEmpty else { return nil }
        return pick
    }

    /// The Apple TVs whose Xcode setup this page asks as it appears: the one
    /// a build goes to, when it's paired (`checkedTV`), or none
    /// (`asksXcodeTV`).
    private var xcodeTVsAsked: [String?] {
        asksXcodeTV ? [Self.checkedTV(pick: store.devicePick(for: app.name), devices: appDevices)] : []
    }

    /// Whether this page asks Xcode's setup as it appears: an Apple TV app
    /// on a free Apple ID, whose Build & Install waits for the answer.
    private var asksXcodeTV: Bool {
        app.platform == .tvos && store.account.isFree && xcodeTV != nil
    }

    /// `xcodeTV`: Xcode's setup, for an Apple TV app (nil for no Xcode
    /// route: the paid-only refusal). `tv`: the picked TV's name, whose page
    /// explains a wait for its setup.
    static func buildRefusal(
        delivery: DeliveryMode, account: AccountMode?, platform: AppPlatform, xcodeTV: XcodeTVReadiness? = nil,
        tv: String? = nil
    ) -> String? {
        guard account.isFree, delivery == .sideload else { return nil }
        guard platform == .tvos else { return PaidOnly.sideloadRefusal(platform) }
        return PaidOnly.appleTV(account, xcodeTV: xcodeTV, otherwise: PaidOnly.sideloadTVApp, tv: tv)
    }

    /// The offer when an Apple TV app's build stopped because its extensions
    /// need more of the week's App IDs than are left: the build's own
    /// message, and the options to build again with, without them.
    struct ExtensionsOffer: Equatable {
        let app: String
        let message: String
        let options: BuildOptions
        /// The TV the stopped build went to, by name, as the bar named it
        /// when that build started (`launchedDevice`): the one `options`
        /// sends the answer's build to.
        let deviceName: String?
    }

    /// `build-end`'s `error`, when it stopped at `extensions-over-limit`;
    /// nil for any other end.
    static func extensionsOffer(in events: [BuildEvent]) -> String? {
        for event in events.reversed() {
            if case let .buildEnd(_, ok, error, _, _, _, nextStep) = event {
                guard !ok, nextStep == CLIContract.NextStep.extensionsOverLimit else { return nil }
                return error ?? ""
            }
        }
        return nil
    }

    /// Pills and the options chevron freeze while a build runs, so the build
    /// card never describes a build other than the one in flight — clearing a
    /// pill mid-build would otherwise make a running --dry-run look like a
    /// normal build to anyone glancing at the card.
    private var isBuilding: Bool {
        if case .running = buildState { return true }
        return false
    }

    /// The pane's options with this app's device pick, which lives on the
    /// store so it outlives this view and goes when its build ends
    /// (`ConfigStore.devicePicks`). Everything that builds an argv or
    /// describes the next build reads this, not `buildOptions`.
    private var runOptions: BuildOptions {
        buildOptions.picking(store.devicePick(for: app.name))
    }

    /// What the build card's pills describe: the running build's options while
    /// it runs, else the next one's.
    private var headerOptions: BuildOptions {
        isBuilding ? (launchedOptions ?? runOptions) : runOptions
    }

    /// What a connected device is called, for a pick of it.
    private func deviceName(_ udid: String?) -> String? {
        devices.devices.first(where: { $0.udid == udid })?.name
    }

    private var buildOptionsPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Build options")
                .labelCaps()

            Toggle("Dry run", isOn: $buildOptions.dryRun)
                .controlFill()
                .help("Show the build's commands and the IPA's destination without running them")
            // Not "build and sign": a LiveContainer build signs nothing —
            // LiveContainer signs the app when it is imported. On for every
            // build of the app until it's cleared; the bar's Build without
            // installing is one build with it on.
            Toggle("Skip install", isOn: $buildOptions.skipInstall)
                .controlFill()
                .help("Build the IPA without installing it on a device, for every build until it's turned off")
            Toggle("Skip decryption check", isOn: $buildOptions.skipDecryptCheck)
                .controlFill()
                .help(Self.skipDecryptCheckHelp)

            // The device is the bar's Change, not a second picker here, and
            // the devices it couldn't read are a line on the bar (D§6.1
            // item 11).
            if Self.offersMacBuild(app.platform) {
                Divider().background(Palette.line)

                // Behind a rule of its own, because it is not one of the
                // options above. They *modify* the build the card's primary
                // action starts; this **is** an action, and what it makes only
                // this Mac can run.
                //
                // Not a checkbox: one left ticked would turn the next Build &
                // Install into a build for the wrong machine, with
                // `--skip-install` implied, so nothing would reach the phone
                // and nothing would say why. `startMacBuild` sets the flag on
                // a copy for one launch, which keeps that impossible.
                //
                // Not for an Apple TV app (2.6): PlayCover runs iPhone and
                // iPad apps only.
                MacBuildSection(
                    playCover: playCover,
                    // The same gate as Build & Install, and for the same
                    // reason: there is one build slot. Not `isBuilding`, which
                    // is this pane's own state and says nothing about a build
                    // running for another app. Also not while this app's
                    // source IPA is being replaced, as Build & Install.
                    isBuildDisabled: macBuildDisabled,
                    // A Mac build of a sideload app is refused too: the
                    // refusal is the build's first step, whatever its target.
                    // And it waits for an IPA, as Build & Install does (B3).
                    buildHelp: macBuildTip,
                    onBuild: { startMacBuild() }
                )
            }

            // Open with JIT for an app with no reason yet to think it can
            // use JIT here (Decided 2: the universal protocol alone is here
            // until its phone test passes). Export IPA… isn't here: it's on
            // the IPA line in the IPA section, beside Save IPA….
            if let jit, let device = jitDevice, let check = jitCheck,
               JITStore.placement(check: check) == .buildOptions {
                Divider().background(Palette.line)
                let why = jitDisabled(check: check, device: device, jit: jit)
                Button(JITStore.menuLabel) { showingOptions = false; openWithJIT(jit, device: device) }
                    .controlSize(.small)
                    .disabled(why != nil)
                    .help(why ?? JITStore.buttonHelp(appName: app.shownName))
            }
        }
        .font(AppFont.body)
        .toggleStyle(.switch)
        // `popoverGutter`, not `paneGutter`. This is padded *before* the 300pt
        // frame, so a pane-sized inset takes the usable width down to 260 —
        // enough to give the device-error warning an extra line and truncate
        // the device Picker's label earlier. A 300pt popover is not a pane.
        .padding(Metrics.popoverGutter)
        .frame(width: 300)
    }

    /// Build for this Mac's tooltip (D§7.18): what it does, and what to
    /// expect of any app under PlayCover.
    static let macBuildHelp = "Builds a copy and installs it on this Mac with PlayCover. Nothing is "
        + "installed on a device. Some apps don't run under PlayCover: if one fails, try it without "
        + "tweaks (Install on Mac… in IPAs)."

    /// Skip decryption check's tooltip (D§7.18).
    static let skipDecryptCheckHelp = "Use only when the decryption check is wrong. An encrypted app with "
        + "tweaks won't open."

    /// Whether Build options offers Build for this Mac: never for an Apple
    /// TV app, which PlayCover can't run.
    static func offersMacBuild(_ platform: AppPlatform) -> Bool { platform != .tvos }

    /// Under a drop builds won't use (`AppStoreStore.Staged.holdOffer`):
    /// what they use instead, and why. `pin` is the app's
    /// `preferred_version`: the CLI names the held version when the app is
    /// held at another (`version_used_instead`), else the newer copy.
    static func olderDropLine(_ offer: AppStoreStore.Staged.HoldOffer, pin: String, app: String) -> String {
        pin == offer.instead
            ? "Builds still use \(offer.instead), the version \(app) is held at, not this one."
            : "Builds still use \(offer.instead), the newer copy staged, not this one."
    }

    /// The staged line to show, or nil once a build has started since it
    /// landed — whichever button started it. See `ConfigStore.buildStartedAt`.
    static func stagedConfirmation(
        _ staged: AppStoreStore.Staged?, buildStartedAt: ContinuousClock.Instant?
    ) -> AppStoreStore.Staged? {
        guard let staged else { return nil }
        if let buildStartedAt, buildStartedAt >= staged.at { return nil }
        return staged
    }

    /// Build this app for this Mac, then hand the result to PlayCover.
    ///
    /// **The flag goes on a copy.** `buildOptions` is the pane's state and
    /// survives until the app selection changes; setting `forPlaycover` there
    /// would turn a one-press action into a mode, and the next Build & Install
    /// would build for the wrong machine with `--skip-install` implied — a
    /// press that reaches no phone and says nothing about why. The copy also
    /// keeps the build card's pills honest: they iterate
    /// `buildOptions.activeOptions`, which never contains this.
    ///
    /// Everything else the user set still applies. A Mac build with the
    /// decrypt check skipped is a coherent request; only the target changes.
    ///
    /// Started through `store.launchBuild` like the primary action, not a local
    /// `Task {}`: there is one build slot, one Stop button and one log panel,
    /// and a second path to starting a build is a second path that has to
    /// remember all three.
    private func startMacBuild() {
        showingOptions = false
        var options = runOptions
        options.forPlaycover = true
        store.launchBuild(
            appName: app.name,
            // The options this run will actually carry, not the pane's — which
            // is the difference between "Built for this Mac" and a banner
            // promising a LiveContainer import that is never going to happen.
            delivery: options.effectiveDelivery(for: app.delivery)
        ) { await runBuild(options: options) }
    }

    /// The IPA section's title: A's section and B's card alike (D§5.3).
    static let ipaTitle = "IPA"

    static let exportLabel = "Export IPA…"
    static let exportBlurb = "The IPA with its tweaks injected, unsigned, for an on-device "
        + "signer or TrollStore. For your own devices."
    /// Export IPA…'s tooltip (D§6.1 item 3): what the file holds, and what
    /// to do with it. The warning not to share it is on the page.
    static let exportHelp = "Adds your tweaks and Edit App options, unsigned. Sign it on your device, "
        + "or install it with TrollStore."
    static let exportedNote = "Unsigned, with its tweaks injected. Sign it on your device "
        + "with an on-device signer, or install it with TrollStore."

    /// The Export blurb, by how this app's export options will have cyan sign
    /// the file (`IPAExportedRecord.signing`): "unsigned" only when they sign
    /// nothing.
    static func exportBlurb(fakesigned: Bool, withEntitlements: Bool) -> String {
        let signing = IPAExportedRecord.signing(fakesigned: fakesigned, withEntitlements: withEntitlements)
        guard signing != "unsigned" else { return exportBlurb }
        return "The IPA with its tweaks injected and \(signing), for TrollStore or an on-device "
            + "signer. For your own devices."
    }

    /// Export's tooltip, by the same options.
    static func exportHelp(fakesigned: Bool, withEntitlements: Bool) -> String {
        let signing = IPAExportedRecord.signing(fakesigned: fakesigned, withEntitlements: withEntitlements)
        guard signing != "unsigned" else { return exportHelp }
        return "Adds your tweaks and Edit App options, \(signing) as this app's export options ask. "
            + "Install it with TrollStore, or sign it on your device."
    }
    static let showInFinderLabel = "Show in Finder"

    /// The card's note under an export, by how the CLI signed it: never
    /// "unsigned" once the app's export options fakesigned it or put
    /// entitlements in.
    static func exportedNote(for record: IPAExportedRecord) -> String {
        let signing = record.signing
        guard signing != "unsigned" else { return exportedNote }
        return "Its tweaks injected and \(signing). Install it with TrollStore, or sign it on your "
            + "device with an on-device signer."
    }

    /// Ask where to save the export, then start it there: Export IPA… on
    /// the IPA line.
    ///
    /// A Save panel and nothing else: no share sheet, no upload, nothing that
    /// sends the file anywhere. Where it goes from the folder is the user's.
    ///
    /// On the next turn of the run loop, with Build options closed: a sheet
    /// attached while the popover is up lands on the popover's window.
    private func chooseExportDestination() {
        showingOptions = false
        // Graft's own folders, which `startExport` refuses: read now, while
        // the user picks a place, if nothing has read them yet.
        if settings.paths == nil {
            Task { _ = try? await settings.loadSettings() }
        }
        let filename = Self.exportFilename(
            name: app.shownName,
            version: cachedIPA.flatMap { $0.exists ? $0.version : nil }
        )
        DispatchQueue.main.async {
            let panel = NSSavePanel()
            panel.title = "Export IPA"
            panel.message = Self.exportBlurb(
                // The CLI never fakesigns an Apple TV app's export.
                fakesigned: app.exportFakesign && app.platform != .tvos,
                withEntitlements: !app.exportEntitlements.isEmpty
            )
            panel.prompt = "Export"
            panel.nameFieldStringValue = filename
            panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .data]
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            let chosen = { (response: NSApplication.ModalResponse) in
                guard response == .OK, let url = panel.url else { return }
                startExport(to: url)
            }
            // A sheet on Graft's window. Right after the popover closes there
            // may be no main window yet, so the frontmost one that can be.
            if let window = Self.sheetParent(
                main: NSApp.mainWindow, frontToBack: NSApp.orderedWindows,
                usable: { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
            ) {
                panel.beginSheetModal(for: window, completionHandler: chosen)
            } else {
                chosen(panel.runModal())
            }
        }
    }

    /// The window Export IPA's Save panel attaches to as a sheet: the main
    /// window, or, while there is none (a popover or panel has just closed),
    /// the frontmost usable one. Nil only when no window can take
    /// it, and then the panel runs on its own.
    static func sheetParent<Window>(
        main: Window?, frontToBack: [Window], usable: (Window) -> Bool
    ) -> Window? {
        main ?? frontToBack.first(where: usable)
    }

    /// Export this app to `url`: the build as far as cyan, written unsigned
    /// unless its export options sign it (`--export-ipa`) into a staging
    /// folder of its own, then moved to `url`
    /// by the app, which holds the Save panel's grant (`ExportStaging`).
    /// Started through `store.launchExport`, which is `launchBuild` for their
    /// reason (one build slot, one Stop, one log) and removes the staging
    /// folder however the run ends.
    ///
    /// On a copy of the pane's options, as `startMacBuild` does: Dry run and
    /// the decryption check carry over, and `activeOptions` drops the device
    /// options an export can't take.
    ///
    /// Whatever stops it here is said (`store.lastError`): Graft's own folder,
    /// no staging folder to be had, or the build slot taken while the Save
    /// panel was up. Export IPA… used to do nothing at all for the last.
    private func startExport(to url: URL) {
        // The panel's answer, read as it closes: it returns a file that's
        // already there only once the user has chosen Replace. A file that
        // turns up later, while the build runs, is left alone.
        let replacing = FileManager.default.fileExists(atPath: url.path)
        Task { @MainActor in
            // Graft's own folders, which an export won't save in: read them
            // first if nothing has, and refuse without them.
            if settings.paths == nil {
                _ = try? await settings.loadSettings()
            }
            if let refusal = ExportStaging.refusal(for: url, paths: settings.paths) {
                store.lastError = refusal
                return
            }
            beginExport(to: url, replacing: replacing)
        }
    }

    private func beginExport(to url: URL, replacing: Bool) {
        if buildOptions.dryRun {
            // A dry run writes nothing anywhere, a staging folder included:
            // the CLI previews the user's own path, told whether the user
            // chose Replace.
            let options = buildOptions.exporting(to: url.path, replacing: replacing)
            store.launchExport(
                appName: app.name,
                delivery: options.effectiveDelivery(for: app.delivery),
                staging: nil
            ) { await runBuild(options: options) }
            return
        }
        let staging: ExportStaging
        do {
            staging = try ExportStaging.prepare(for: url, replacing: replacing)
        } catch {
            store.lastError = error.localizedDescription
            return
        }
        // Never `--overwrite`: the staging folder is new, and the replacing
        // is the app's (`ExportStaging.place`).
        let options = buildOptions.exporting(to: staging.stagedFile.path, replacing: false)
        store.launchExport(
            appName: app.name,
            delivery: options.effectiveDelivery(for: app.delivery),
            staging: staging
        ) { await runBuild(options: options, placing: staging) }
    }

    /// The Save panel's suggested name: the app's name and the version the
    /// export will build from, as an .ipa — "Example 1.2.3.ipa".
    ///
    /// `/` and `:` are path separators to Finder and the file system, so they
    /// become `-`; leading dots would hide the file.
    static func exportFilename(name: String, version: String?) -> String {
        func safe(_ text: String) -> String {
            var cleaned = text.replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            while cleaned.hasPrefix(".") { cleaned.removeFirst() }
            return cleaned
        }
        let base = safe(name).isEmpty ? "App" : safe(name)
        guard let version = version.map(safe), !version.isEmpty else { return "\(base).ipa" }
        return "\(base) \(version).ipa"
    }

    /// The file a finished export wrote, off its stream, or nil — for a dry
    /// run, which wrote nothing, as for a run that never got that far.
    static func exportedRecord(in events: [BuildEvent]) -> IPAExportedRecord? {
        events.compactMap { event -> IPAExportedRecord? in
            if case let .ipaExported(record) = event, !record.dryRun { return record }
            return nil
        }.last
    }

    static func exportedTitle(_ record: IPAExportedRecord) -> String {
        "Exported \(record.filename)"
    }

    /// A LiveContainer push a build finished (2.3.1 B9): where it went, off
    /// the `lc-push` stage's end, and the file it left in Documents.
    struct LiveContainerSent: Equatable {
        let udid: String?
        /// What Graft last saw the device called, or nil when it never was.
        let deviceName: String?
        let filename: String?
    }

    /// The push a finished build made, off its stream, or nil: a dry run, a
    /// sideload, or a build that pushed nothing. Only a push the CLI says
    /// went (`dry_run` false) counts.
    static func liveContainerSent(in events: [BuildEvent]) -> LiveContainerSent? {
        events.compactMap { event -> LiveContainerSent? in
            guard case let .stage(name, status, fields) = event,
                  name == CLIContract.Stage.liveContainerPush, status == "end",
                  (fields["dry_run"] as? Bool) == false
            else { return nil }
            return LiveContainerSent(
                udid: fields["udid"] as? String,
                deviceName: fields["device_name"] as? String,
                filename: (fields["documents_path"] as? String).map { ($0 as NSString).lastPathComponent }
            )
        }.last
    }

    /// Where a finished build delivered, off its stream, or nil: a
    /// LiveContainer push the CLI says went (`liveContainerSent(in:)`), or a
    /// Sideload install of a build that installs (`deliverySuppressor` nil),
    /// which the bar named as it started (`device`). A dry run, a skipped
    /// install, an export and a Mac build delivered nothing.
    static func delivery(in events: [BuildEvent], options: BuildOptions, device: String?) -> Delivered? {
        if let sent = liveContainerSent(in: events) { return .intoLiveContainer(sent) }
        guard options.deliverySuppressor == nil else { return nil }
        let installed = events.contains { event in
            if case let .stage(name, status, _) = event {
                return name == CLIContract.Stage.sideloadInstall && status == "end"
            }
            return false
        }
        return installed ? .sideload(device: device) : nil
    }

    /// What the last build of this app delivered (`delivery(in:)`).
    enum Delivered: Equatable {
        /// Named apart from the `liveContainer` store, which a scan of
        /// what the page reads while drawing looks for (`ObservableStoresTests`).
        case intoLiveContainer(LiveContainerSent)
        /// The device the bar named as the build started, or nil.
        case sideload(device: String?)
    }

    /// The device's name: the push's own, else the device list's for its
    /// udid, else the remembered one's. Never the udid itself.
    static func sentDeviceName(
        _ sent: LiveContainerSent, devices: [DeviceRecord], remembered: [SeenDeviceRecord]
    ) -> String? {
        if let name = sent.deviceName, !name.isEmpty { return name }
        guard let udid = sent.udid else { return nil }
        return devices.first { $0.udid == udid }?.name ?? remembered.first { $0.udid == udid }?.name
    }

    /// Prefer the device's friendly name over the raw UDID when we have it —
    /// the picker two inches away shows the name, so the pill should match.
    private func label(for option: BuildOptions.Option) -> String {
        if case let .device(udid) = option,
           let match = devices.devices.first(where: { $0.udid == udid }) {
            return "device: \(match.name)"
        }
        return option.defaultLabel
    }

    /// Exhaustive over BuildOptions.Option, so adding a sixth option is a
    /// compile error here rather than a pill that silently clears the device.
    ///
    /// `.forPlaycover` draws no pill today and so cannot be pressed: the pills
    /// iterate `buildOptions.activeOptions`, and `startMacBuild` sets that flag
    /// on a copy. The branch is the correct clearing action for the option all
    /// the same, which is the answer this switch asks each case for.
    private func clear(_ option: BuildOptions.Option) {
        switch option {
        case .dryRun: buildOptions.dryRun = false
        case .forPlaycover: buildOptions.forPlaycover = false
        case .skipInstall: buildOptions.skipInstall = false
        case .skipDecryptCheck: buildOptions.skipDecryptCheck = false
        case .device: store.pickDevice(nil, for: app.name)
        // Never drawn either: `startExport` sets it on a copy.
        case .exportIPA: buildOptions.exportPath = nil
        // A pill only on the running build the extensions offer started,
        // which waits while it runs: the offer sets it on a copy.
        case .noExtensions: buildOptions.noExtensions = false
        }
    }

    /// The status, said once (D§6.1 item 1): `AppStatusRow`, from what the
    /// page and the store hold. See `AppStatusRow.moment` for the order.
    private var statusRow: some View {
        let state = store.deliveryStates[app.name]
        let moment = AppStatusRow.moment(
            stage: store.buildingApp == app.name ? (store.buildStage ?? "starting") : nil,
            updating: store.isUpdating(app.name),
            delivered: deliveredMoment, refreshPending: deliveryRefreshPending,
            failed: failureCard.reason != nil, lastBuild: lastBuild, delivery: state,
            overtaken: deliveryOvertaken
        )
        var help: String?
        if case .builtLiveContainer = moment, case let .intoLiveContainer(sent)? = delivered,
           let filename = sent.filename {
            help = AppStatusRow.fileHelp(filename)
        }
        return AppStatusRow(
            moment: moment,
            reasons: state?.kind.needsAttention == true ? state?.reasonLine : nil,
            profile: Self.profileShown(app, account: store.account),
            help: help,
            wait: buildWait,
            // A Sideload app has nothing on the device to look for, so it has
            // no Check device.
            checkDevice: app.delivery == .livecontainer
                ? AppStatusRow.CheckDevice(
                    isChecking: store.checkingApp == app.name,
                    isDisabled: store.busy != nil,
                    help: Self.checkDeviceHelp(busy: store.busy?.explanation),
                    action: { Task { await checkDevice() } }
                )
                : nil,
            notes: deviceCheckNotes
        )
    }

    /// Whether something has overtaken an up to date delivery, so the status
    /// line says when it was delivered and never Up to date
    /// (`AppStatusRow.moment`): the update line has an update to name, or
    /// the bar's device hasn't the LiveContainer this app is delivered into
    /// (the bar says "LiveContainer isn't on …").
    private var deliveryOvertaken: Bool {
        if appUpdates?.plans[app.name]?.hasUpdate == true { return true }
        if case .liveContainerMissing = barTarget { return true }
        return false
    }

    /// Why Build & Install waits, for the status line to say in place of the
    /// status (`AppStatusLine.wait`), from what disables the button.
    private var buildWait: AppStatusLine.Wait? {
        AppStatusLine.wait(
            app: app.name, appName: app.shownName,
            building: store.buildingApp.map { (app: $0, name: store.shownName(of: $0)) },
            updating: store.updatingApps,
            resigning: store.resigningApp.map(store.shownName(of:)),
            reinstalling: store.reinstallingApp.map(store.shownName(of:)),
            openWithJIT: jitWait != nil,
            addingIPA: appStore.isBusy(app.name),
            missingIPA: ipaWait != nil,
            use: ipaWaitNames
        )
    }

    /// The status line's moment for this session's delivery, if any.
    private var deliveredMoment: AppStatusLine.Moment? {
        let someDevice = app.platform == .tvos ? "your Apple TV" : "your iPhone or iPad"
        switch delivered {
        case let .intoLiveContainer(sent)?:
            return .builtLiveContainer(app: app.shownName, device: sentDeviceName(sent) ?? someDevice)
        case let .sideload(device)?:
            return .builtSideload(device: device ?? someDevice)
        case nil:
            return nil
        }
    }

    /// The profile a Sideload build signs with, beside the status, or nil:
    /// a LiveContainer app, and any app on a free Apple ID, signs with none
    /// Graft chooses.
    static func profileShown(_ app: AppRecord, account: AccountMode?) -> String? {
        guard app.delivery == .sideload, !account.isFree else { return nil }
        return profileValue(app, account: account)
    }

    /// The profile's value. A free Apple ID has no provisioning profile
    /// at all (LiveContainer signs the app on import), and a LiveContainer
    /// app on a paid one is never signed by Graft either, so "manual" or
    /// "auto" there would name a setting that does nothing.
    /// An app with its own `profile:` signs with that file whatever
    /// `auto_profile` says, so it reads as that file's name, not "auto".
    static func profileValue(_ app: AppRecord, account: AccountMode?) -> String {
        if account.isFree || app.delivery == .livecontainer { return "not used" }
        if let override = app.profileOverride, !override.isEmpty {
            return (override as NSString).lastPathComponent
        }
        return app.autoProfile ? "auto" : "manual"
    }

    /// The build succeeded and produced an app that will not launch.
    ///
    /// First in the column, above even the failed-build card, because it is
    /// the only thing here that contradicts what the rest of the pane says: a
    /// green `Done` in the header, `✓ done in 84.3s` at the foot of the log.
    /// A build that *fails* is already unmistakable; this one isn't, and the
    /// user's next move is to open LiveContainer and import an IPA that
    /// crashes.
    ///
    /// Card vocabulary, and non-dismissible, for the same reason as the two
    /// cards below it: this is a standing property of the artifact, not an
    /// event in this session. An X would make it go away without making the
    /// IPA any more decrypted. Danger dot rather than the delivery card's
    /// amber, because "out of date" still runs and this does not.
    ///
    /// The header's `BuildState` is deliberately left `.ok`. Flipping it to
    /// `.failed` would paint a red "Retry" over a build the CLI reports as a
    /// success — it signs, it installs, `--skip-decrypt-check` exists — and it
    /// would silence `report(unexplained:)`, which bails when the state is
    /// already `.failed` and is the only path that puts a later non-zero
    /// exit's stderr into the log.
    @ViewBuilder
    private var encryptedBinariesCard: some View {
        if let record = store.encryptedBinaries[app.name] {
            HStack(alignment: .top, spacing: 10) {
                Circle().fill(Palette.danger).frame(width: 9, height: 9).padding(.top, 5)
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.summary(appName: app.shownName))
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(record.advice)
                        .font(AppFont.body)
                        .foregroundStyle(Palette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    if let paths = record.pathLine {
                        Text(paths)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.warn)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                // The advice's first half as an action (D§6.1 item 13), on
                // a Mac that gets from the App Store. Never for an Apple TV
                // app, which has no App Store steps.
                if app.platform != .tvos, mac.unavailableLine == nil {
                    let blocked = appStore.getBlockedReason
                    Button(AppStoreSourceRow.getLatestButton) { appStore.startGet(app: app.name) }
                        .controlSize(.small)
                        .disabled(appStore.isBusy(app.name) || store.buildingApp == app.name || blocked != nil)
                        .help(blocked ?? AppStoreSourceRow.getLatestHelp(held: appStore.versions[app.name]?.heldVersion))
                }
            }
            .padding(Metrics.cardPadding)
            .cardStyle()
        }
    }

    /// Why the last build of this app failed — this session's, if there was
    /// one, otherwise whatever the build log remembers.
    ///
    /// The store's copy wins because it covers the failures the log doesn't
    /// have: a CLI that raised before `build-start` writes no row, and so does
    /// a subprocess that never launched. It also survives this view being torn
    /// down and rebuilt, which `refreshLastBuild()` alone does not — a build
    /// finishing after a sidebar-section switch lands in `@State` that has
    /// already been deallocated.
    ///
    /// `beginBuild` clears the store's entry and a `build-end` with `ok: true`
    /// clears it again, so a success can never leave a stale red card behind.
    /// What the failure card should say, and whose failure it is.
    ///
    /// An enum rather than a `String?` because the distinction has to reach the
    /// *title*. Returning a prefixed string left the card rendering its literal
    /// "Last build failed" header above "An earlier build failed: cyan failed…"
    /// — the two halves disagreeing inside one card.
    enum FailureCard: Equatable {
        case none
        case thisBuild(reason: String)
        /// A failure from before the build the user just stopped. A killed CLI
        /// writes no history row, so anything `lastBuild` holds is necessarily
        /// older — worth showing, but not worth attributing to this run.
        case earlierBuild(reason: String)

        var reason: String? {
            switch self {
            case .none: return nil
            case let .thisBuild(reason), let .earlierBuild(reason): return reason
            }
        }

        var title: String {
            switch self {
            case .none, .thisBuild: return "Last build failed"
            case .earlierBuild: return "An earlier build failed"
            }
        }
    }

    /// Which failure card the pane shows. Static and pure, so a test pins it
    /// without hosting the pane.
    ///
    /// A build that stopped at the person's step (D1) is no failure, whether
    /// this session saw it or the history row says so: `nextStepCard` says
    /// what to do, and while the next run goes (`running`) nothing does. Not
    /// read off `nextStep`, which is nil while running, so the row's red
    /// card came back for the very rebuild the neutral card asked for. And
    /// while the app builds or updates, the history row is the build before
    /// it: a new build supersedes that failure (`ConfigStore.beginBuild`).
    static func failureCard(
        sessionFailure: String?, sessionStep: BuildNextStep?, lastBuild: BuildRecord?,
        lastStop: Date?, running: Bool = false
    ) -> FailureCard {
        if let recorded = sessionFailure { return .thisBuild(reason: recorded) }
        if sessionStep != nil || lastBuild?.stoppedAtNextStep == true { return .none }
        guard !running, let lb = lastBuild, !lb.success else { return .none }
        let reason = lb.error ?? "no error message recorded"
        // Only compare when a stop was actually recorded — `lastStop` is a
        // dictionary read, where parsing the timestamp costs ~26 µs and is
        // discarded in every session where nothing was stopped.
        guard let stopped = lastStop else { return .thisBuild(reason: reason) }
        guard let built = lb.date else { return .earlierBuild(reason: reason) }
        return built < stopped ? .earlierBuild(reason: reason) : .thisBuild(reason: reason)
    }

    private var failureCard: FailureCard {
        Self.failureCard(
            sessionFailure: store.buildFailures[app.name], sessionStep: store.buildNextSteps[app.name],
            lastBuild: lastBuild, lastStop: store.lastStop(of: app.name),
            running: store.buildingApp == app.name || store.isUpdating(app.name)
        )
    }

    /// Deliberately *not* an `ErrorBanner`. Every red banner in the app reports
    /// something that just went wrong, in this session, with an action the user
    /// can retry — and each is dismissible because dismissing it is honest once
    /// it's been read. This is a record of how the last build ended: it is a
    /// property of that build rather than of anything the view did, and an X
    /// that made it go away would be a lie the next build immediately redecides.
    /// The card vocabulary says "state" where the red strip says "event".
    @ViewBuilder
    private var lastBuildFailureCard: some View {
        let card = failureCard
        if let message = card.reason {
            HStack(alignment: .top, spacing: 10) {
                Circle().fill(Palette.danger).frame(width: 9, height: 9).padding(.top, 5)
                VStack(alignment: .leading, spacing: 4) {
                    Text(card.title)
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(Palette.text)
                    Text(message)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.warn)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button("Copy error") {
                    Pasteboard.copy(message)
                }
                .controlSize(.small)
            }
            .padding(Metrics.cardPadding)
            .cardStyle()
        }
    }

    /// The step the last build stopped at, for the person to take (D1), or
    /// nil: this session's (`ConfigStore.buildNextSteps`), else the history
    /// row's, when no failure of this session's stands over it. None while a
    /// build or an update of the app runs: that run is the "again" the card
    /// asks for, and the history row isn't read until it ends. Nor the row's
    /// once it's older than `since` (`ConfigStore.latestRunOrStop`): that
    /// row is the build before this session's latest run of the app, one
    /// that was stopped (a stop writes no row) or one whose own row isn't
    /// read yet, and its step came back as that run ended (2.3.2 release
    /// review). Static and pure, so a test
    /// pins which card shows without hosting the pane.
    static func nextStep(
        session: BuildNextStep?, sessionFailure: String?, lastBuild: BuildRecord?, running: Bool = false,
        since: Date? = nil
    ) -> BuildNextStep? {
        guard !running else { return nil }
        if let session { return session }
        guard sessionFailure == nil, let lastBuild, !lastBuild.success else { return nil }
        // A row whose time can't be read counts as older, as `failureCard`'s does.
        if let since, (lastBuild.date ?? .distantPast) < since { return nil }
        return BuildNextStep(kind: lastBuild.nextStep, said: lastBuild.error)
    }

    private var nextStep: BuildNextStep? {
        Self.nextStep(session: store.buildNextSteps[app.name], sessionFailure: store.buildFailures[app.name],
                      lastBuild: lastBuild,
                      running: store.buildingApp == app.name || store.isUpdating(app.name),
                      since: store.latestRunOrStop(of: app.name))
    }

    /// The problem card for Developer Mode, the one place the page says it is
    /// off (D§6.1 item 1): what the last build left for the person to do
    /// (D1), or, before a build stops on it, what Graft last read on the
    /// device the build would go to (`developerModeDevice`). A step, not a
    /// failure: no red dot, no amber text, no "failed" and no Copy error,
    /// which the failure card above has. It goes when the next build or
    /// update of the app starts (`nextStep`'s `running`, and
    /// `ConfigStore.beginUpdate`), or once the device reads on.
    @ViewBuilder
    private var nextStepCard: some View {
        if let step = nextStep {
            stepCard(title: step.title, lines: step.lines)
        } else if let device = developerModeDevice, store.buildingApp != app.name {
            stepCard(title: BuildNextStep.developerModeTitle, lines: Self.developerModeLines(device: device))
        }
    }

    private func stepCard(title: String, lines: [String]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Symbols.advisory.image(size: 14)
                .foregroundStyle(Palette.accent)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(AppFont.bodyMedium)
                    .foregroundStyle(Palette.text)
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(AppFont.body)
                        .foregroundStyle(Palette.textMuted)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Metrics.cardPadding)
        .cardStyle()
    }

    /// The device the next Build & Install goes to, by name, when Graft's
    /// last reading of it has Developer Mode off and this app needs it
    /// (`BuildTargetBar.developerModeNote`); nil otherwise.
    private var developerModeDevice: String? {
        BuildTargetBar.developerModeNote(
            target: barTarget, devices: appDevices, pick: store.devicePick(for: app.name),
            needsDeveloperMode: app.needsDeveloperMode
        )
    }

    /// The card's lines before a build stops on it: the fact, then where the
    /// switch is. iOS shows the switch only once a development app was
    /// installed, and a build refused for it does that.
    static func developerModeLines(device: String) -> [String] {
        ["Developer Mode is off on \(device).", BuildNextStep.turnOnDeveloperMode,
         "If it isn't listed, click Build & Install once to show it."]
    }

    /// An export's short confirmation, and the way to the file.
    ///
    /// A card, like the failure card above it, because it says how the last
    /// run ended; it goes when the next one starts. Show in Finder selects the
    /// file and does nothing else with it.
    @ViewBuilder
    private var exportedCard: some View {
        if let exported {
            HStack(alignment: .top, spacing: 10) {
                Symbols.ok.image(size: 14)
                    .foregroundStyle(Palette.success)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.exportedTitle(exported))
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(Palette.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(Self.exportedNote(for: exported))
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(Self.showInFinderLabel) {
                    NSWorkspace.shared.activateFileViewerSelecting(
                        [URL(fileURLWithPath: exported.path)]
                    )
                }
                .controlSize(.small)
                .help(exported.path)
            }
            .padding(Metrics.cardPadding)
            .cardStyle()
        }
    }

    private func sentDeviceName(_ sent: LiveContainerSent) -> String? {
        Self.sentDeviceName(sent, devices: devices.devices, remembered: devices.remembered)
    }

    /// The Check device tooltip. No internal tool names: it says what happens.
    static func checkDeviceHelp(busy: String?) -> String {
        busy ?? "Look on the connected device for the file this app last delivered"
    }

    /// What the last check had to say, beyond whatever it changed in the
    /// status, under the status line.
    ///
    /// The all-clear is worded as weakly as it is on purpose. `--reconcile`
    /// demotes only on evidence, and it returns without a word when nothing
    /// on the device was consulted (a delivery row written before the
    /// feature, or one pushed to a different phone), so "the file is there"
    /// would be false exactly when the user most needs it not to be. A check
    /// that did ask a device names it (`reconcile-checked`), and says so when
    /// the file was gone (2.3.1 §3.5, `ReconcileOutcome.cleanLine`). While
    /// the check waits on the phone, what it is waiting for, in the color of
    /// information: "tap Trust" is an instruction, not a fault.
    private var deviceCheckNotes: [AppStatusRow.Note] {
        if store.checkingApp == app.name, let live = store.deviceCheckStatus {
            return [AppStatusRow.Note(text: live, warns: false)]
        }
        switch deviceCheck {
        case nil: return []
        case let .clean(line)?: return [AppStatusRow.Note(text: line, warns: false)]
        case let .warned(lines)?: return lines.map { AppStatusRow.Note(text: $0, warns: true) }
        }
    }

    /// Run the check, and record what it said about itself.
    ///
    /// The states it re-reports land on the store unconditionally (inside
    /// `reconcile`) because the sidebar's badges are shared and a demote is
    /// worth having whatever pane is open by the time it arrives. Only the
    /// note is guarded by `logOwner` — it is this pane's `@State`, and an
    /// answer about example must not appear under delta.
    @MainActor
    private func checkDevice() async {
        let owner = app.name
        guard store.beginDeviceCheck(appName: owner) else { return }
        defer { store.endDeviceCheck(appName: owner) }
        // No scan to kick off here any more: `devices` is `ContentView`'s
        // polled store, current whether or not the popover below has ever
        // been opened, so resolving a target just reads it.
        // Cleared before the round-trip, not after it. Left standing, the
        // previous run's amber "no device checked: no iOS devices connected"
        // sat under a "Checking…" spinner for the whole of the next check —
        // the screen asserting a failure about a check that was at that moment
        // succeeding, which a user who walks away carries off as the verdict.
        deviceCheck = nil
        do {
            // No `--device`: the CLI checks the device this app was last
            // delivered to, and says so when it can't (not connected, or a
            // delivery that recorded none). Not the pick, which is the next
            // Build & Install's: a check aimed at another device skipped the
            // row and said "the record still stands" about hardware it never
            // asked.
            let outcome = try await store.reconcile(appName: owner)
            guard canApplyCheck(owner) else { return }
            let warnings = outcome.warnings
            // The window's name for the device, for one the CLI has none for.
            let known = outcome.checked.flatMap { checked in
                devices.devices.first { $0.udid == checked.udid }?.name
            }
            deviceCheck = warnings.isEmpty ? .clean(outcome.cleanLine(knownName: known)) : .warned(warnings)
        } catch {
            // A non-zero exit, or a subprocess that never launched. Same
            // channel as the CLI's own warnings: this is the check reporting
            // that it couldn't do its job, and the distinction between "the
            // CLI said no device" and "the CLI didn't run" is not one the user
            // acts on differently.
            guard canApplyCheck(owner) else { return }
            deviceCheck = .warned([error.localizedDescription])
        }
    }

    /// Whether a finished check may still write its verdict.
    ///
    /// The pane must still be showing that app — and no build may have started
    /// meanwhile. A check launched before Build & Install returns *after* the
    /// build has begun replacing the very delivery it inspected, and
    /// `runBuildProcess` clearing the note at line one cannot help: the check
    /// simply re-arms it a second later, so "Checked — the record still
    /// stands." reappears under a build that is making it untrue.
    private func canApplyCheck(_ owner: String) -> Bool {
        logOwner == owner && store.buildingApp == nil
    }

    /// What this pane is showing about the app's cache, so a reused App Store
    /// answer is never one about a different pin or a file since deleted.
    private var versionContext: AppStoreStore.VersionContext {
        .init(
            pin: app.preferredVersion,
            cachedVersion: cachedIPA?.exists == true ? cachedIPA?.version : nil
        )
    }

    /// Whether staging an IPA on this pane builds the app again: an Apple TV
    /// app's Replace IPA… and drop do (spec §2.5), since its newer version
    /// comes no other way. An iPhone app's drop stages only.
    static func rebuildsAfterReplace(_ platform: AppPlatform) -> Bool { platform == .tvos }

    private func chooseReplacementIPA() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .data]
        panel.message = "Choose a decrypted IPA of \(app.shownName)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        stageIPA(url)
    }

    /// Stage `url` for this app; for an Apple TV app, then Build & Install.
    private func stageIPA(_ url: URL) {
        var then: (@MainActor () -> Void)?
        if Self.rebuildsAfterReplace(app.platform) { then = { startBuild() } }
        appStore.startProvide(app: app.name, fileURL: url, config: store, then: then)
    }

    /// Whether the update line has an update to offer: Get latest from App
    /// Store then waits in ⋯ (D§6.1 item 4), since Update… gets it too.
    private var updateLineShows: Bool {
        guard let appUpdates, let plan = appUpdates.plans[app.name] else { return false }
        return AppUpdateText.paneLine(plan, title: app.shownName, mac: mac)?.headline != nil
    }

    /// The Source IPA section (D§6.1 items 2–4, set 2): the IPA in B's card
    /// (`IPACard`, over the facts `IPALine` is given), the App Store's part
    /// of it, and how the last get, drop or save went. The whole section
    /// takes a dropped IPA.
    @ViewBuilder
    private var ipaSection: some View {
        let downloaded = cachedIPA?.exists == true
        let record = appStore.versions[app.name]
        let license = appStore.licenseNeeded[app.name]
        let isTV = app.platform == .tvos
        VStack(alignment: .leading, spacing: Metrics.titleGap) {
            SectionTitle(text: Self.ipaTitle)
            // Drops and gets both run on `appStore`, keyed by app, rather than
            // in this view: the view is reused across sidebar clicks and a get
            // takes minutes, so an outcome held here landed on whichever app was
            // open when it finished. Read for `app.name`, they cannot. One slot
            // per app, too — a drop and a get stage the same cache file, so the
            // line reads busy while a get runs and the other way round.
            IPACard(line: IPALine(
                cached: cachedIPA,
                // An Apple TV app (2.6): no App Store part and no ⋯. Its newer
                // version comes as a decrypted IPA, dropped or chosen; the CLI
                // checks it's the same bundle id and platform.
                storePart: isTV ? nil : AppStoreSourceRow.storePart(record),
                heldChip: isTV ? nil : AppStoreSourceRow.heldChip(record),
                storeDetail: isTV ? nil : AppStoreSourceRow.storeDetail(record),
                platform: app.platform,
                isBusy: appStore.isBusy(app.name),
                progress: appStore.activity[app.name] == .providing
                    ? (appStore.stages[app.name]?.label ?? "Staging…") : nil,
                onPick: { url in stageIPA(url) },
                onReplace: chooseReplacementIPA,
                replaceDisabled: store.buildingApp == app.name,
                // An action, not an option: a toggle left on would turn the
                // next Build & Install into a file on disk. It waits for the
                // build slot, as Build for this Mac does (there is one), for a
                // get or a drop replacing the file, and for an IPA (B3). Not
                // gated on `buildRefusal`: an export uses no certificate
                // (fakesigning and an ad hoc signature need none), so a
                // sideload app on a free Apple ID can still have one.
                onExport: downloaded ? { chooseExportDestination() } : nil,
                exportDisabled: store.buildingApp != nil || appStore.isBusy(app.name)
                    || popoverWait(.export) != nil,
                exportHelp: popoverWait(.export) ?? Self.exportHelp(
                    // The CLI never fakesigns an Apple TV app's export.
                    fakesigned: app.exportFakesign && app.platform != .tvos,
                    withEntitlements: !app.exportEntitlements.isEmpty
                ),
                // For the file builds would use, and only from a CLI that can
                // save it (`SaveIPA.offers`).
                onSave: SaveIPA.offers(cachedIPA) ? { saveIPA() } : nil,
                isSaving: savingIPA == app.name,
                // A get or a drop is about to replace the file, or a save is
                // under way (`SaveIPA.isDisabled`).
                saveDisabled: SaveIPA.isDisabled(appBusy: appStore.isBusy(app.name), saving: saveIPAPending),
                more: isTV ? nil : moreMenu(record: record, license: license, downloaded: downloaded),
                appStore: isTV ? nil : appStoreRow(record: record, license: license, downloaded: downloaded)
            ))
            saveIPALines
            // What the last get or drop staged, until the next action — a
            // drop that worked used to look exactly like one that did nothing.
            if let staged = Self.stagedConfirmation(
                appStore.staged[app.name], buildStartedAt: store.buildStartedAt[app.name]
            ) {
                Text(staged.message)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.success)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                // The CLI's own warning, after "Use it anyway…": the decrypt
                // that was staged was never verified, and that stays said for
                // as long as the confirmation does.
                ForEach(staged.warnings, id: \.self) { warning in
                    Text("warning: \(warning)")
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.warn)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // A drop builds won't use (an older version than one staged,
                // or not the held one): said, with Add App's hold (the 2.6
                // hands-on's F1). It staged with only the line above.
                if let offer = staged.holdOffer {
                    Text(Self.olderDropLine(offer, pin: app.preferredVersion, app: app.shownName))
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.warn)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(FromIPAText.hold(app.shownName, at: offer.version)) {
                        appStore.holdDrop(app: app.name, config: store)
                    }
                    .controlSize(.small)
                    .disabled(appStore.isBusy(app.name) || store.buildingApp == app.name)
                    Text(FromIPAText.whileHeld)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let ipaError {
                ErrorBanner(message: ipaError, onDismiss: { self.ipaError = nil })
            }
            if let failed = appStore.errors[app.name] {
                if Self.isFreeOffer(failed, license: license) {
                    // The usual way to a free app, and no failure: said
                    // plainly, under Get (free), the filled button.
                    Text(failed)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ErrorBanner(message: failed, onDismiss: { appStore.dismissError(app: app.name) })
                    if appStore.unverifiedRetry[app.name] != nil {
                        Button(UnverifiedDecrypt.offerButton) { confirmingUnverified = app.name }
                            .controlSize(.small)
                            .disabled(appStore.isBusy(app.name) || store.buildingApp == app.name)
                    }
                }
            }
        }
        // The whole section takes a dropped IPA (D§6.1 item 2): the card
        // around it does, padding and all (`columnPart(.ipa)`).
        // Asked first: what it stages is a decrypt nothing could check, and
        // the sentence says what that can cost. The value is passed to the
        // button rather than re-read, for the reason `stopBuildConfirmation`
        // gives — dismissing clears the binding.
        .alert(
            UnverifiedDecrypt.confirmTitle,
            isPresented: $confirmingUnverified.isPresent(),
            presenting: confirmingUnverified
        ) { name in
            Button("Cancel", role: .cancel) {}
            Button(UnverifiedDecrypt.confirmButton) {
                appStore.useUnverified(app: name, config: store)
            }
        } message: { _ in
            Text(UnverifiedDecrypt.confirmMessage)
        }
        .sheet(isPresented: $showingOlderVersions) {
            AppStoreVersionsSheet(
                app: app.name,
                held: appStore.versions[app.name]?.heldVersion,
                heldId: appStore.versions[app.name]?.heldVersionId,
                displayName: app.shownName,
                store: appStore.olderVersions,
                getBlockedReason: Self.olderVersionBlockedReason(
                    accountBusy: appStore.getBlockedReason,
                    busy: appStore.isBusy(app.name) || store.buildingApp == app.name
                ),
                onGet: { appStore.startGet(app: app.name, versionId: $0.externalId) }
            )
        }
    }

    /// ⋯ on the IPA line (D§6.1 item 4): Get an older version…, Get again
    /// and Check the App Store, and Get latest from App Store when it isn't a
    /// visible button.
    private func moreMenu(
        record: AppStoreVersionRecord?, license: AppStoreStore.LicenseNeed?, downloaded: Bool
    ) -> AppStoreMoreMenu {
        AppStoreMoreMenu(
            items: AppStoreSourceRow.moreItems(
                license: license, version: record, downloaded: downloaded, updateLine: updateLineShows
            ),
            // While a get, a claim, a drop or a build owns the file.
            isDisabled: appStore.isGetting(app.name) || appStore.isClaiming(app.name)
                || appStore.activity[app.name] == .providing
                || store.buildingApp == app.name || store.isUpdating(app.name),
            getBlocked: AppStoreSourceRow.blockedReason(
                unavailable: mac.unavailableLine, running: appStore.getBlockedReason
            ),
            appName: app.shownName,
            storeVersion: record?.storeVersion,
            held: record?.heldVersion,
            onGetLatest: { appStore.startGet(app: app.name) },
            onOlderVersions: { showingOlderVersions = true },
            onGetAgain: { appStore.startGet(app: app.name, again: true) },
            onCheck: {
                Task { await appStore.checkVersion(app: app.name, context: versionContext, force: true) }
            },
            confirmingGetAgain: $confirmingGetAgain
        )
    }

    /// The App Store's row under the IPA line: Get latest from App Store
    /// when it's a visible button, Get (free) or Open in App Store, a get or
    /// a claim in progress, and why a get can't run here.
    private func appStoreRow(
        record: AppStoreVersionRecord?, license: AppStoreStore.LicenseNeed?, downloaded: Bool
    ) -> AppStoreSourceRow {
        AppStoreSourceRow(
            version: record,
            isGetting: appStore.isGetting(app.name),
            stage: appStore.stages[app.name],
            isBlocked: appStore.activity[app.name] == .providing
                || store.buildingApp == app.name || store.isUpdating(app.name),
            onGet: { appStore.startGet(app: app.name) },
            onStop: { appStore.stopGet(app: app.name) },
            // The waits' answer too (`getButton`).
            showsGetLatest: showsGetLatest,
            // Build & Install's answer too (`filledButton`).
            filled: filled.rowButton,
            // With no IPA line above it, the row names the App Store's version.
            versionText: downloaded ? nil : AppStoreSourceRow.storePart(record),
            license: license,
            isClaiming: appStore.isClaiming(app.name),
            isCheckingClaim: appStore.checkingClaim.contains(app.name),
            claimConfirmation: appStore.claimConfirmations[app.name],
            onCheckClaim: { Task { await appStore.checkBeforeClaim(app: app.name) } },
            onClaim: { appStore.startClaim(app: app.name, confirmed: $0) },
            onCancelClaim: { appStore.cancelClaim(app: app.name) },
            onOpenInStore: {
                if let url = appStore.licenseNeeded[app.name]?.storeURL {
                    NSWorkspace.shared.open(url)
                } else {
                    MacAppStore.open()
                }
            },
            appName: app.shownName,
            claimBlockedReason: appStore.claimBlockedReason,
            getBlockedReason: appStore.getBlockedReason,
            setUpReason: appStore.setUpReason,
            onOpenSettings: { showSettings(.appStoreGroup) }
        )
    }

    /// Under the IPA line: how the last save on this page ended ("Saved …"
    /// with Show in Finder, or why it didn't). An export's outcome is its own
    /// card (`exportedCard`).
    @ViewBuilder
    private var saveIPALines: some View {
        if let outcome = saveOutcome, SaveIPA.shows(outcome, for: app.name, cached: cachedIPA) {
            switch outcome {
            case let .saved(_, saved):
                let record = saved.record
                HStack(spacing: 8) {
                    Text(SaveIPA.savedLine(record.filename))
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.success)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button(Self.showInFinderLabel) {
                        files.reveal(URL(fileURLWithPath: record.path))
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .help(record.path)
                    Spacer(minLength: 0)
                }
                // By offset: two warnings with the same words are two lines,
                // and an `id: \.self` would give them one identity.
                ForEach(saved.warnings.indices, id: \.self) { index in
                    Text(saved.warnings[index])
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.warn)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case let .failed(_, message):
                ErrorBanner(message: message, onDismiss: { saveOutcome = nil })
            }
        }
    }

    /// Save IPA…: ask where, suggesting "<sidebar name> <version>.ipa" in
    /// the folder last chosen (Desktop the first time), then save the file
    /// builds would use there (`ConfigStore.saveIPA`). A Cancel saves
    /// nothing. Graft's own folders are refused here, as Export IPA… refuses
    /// them: the CLI only sees the staging folder.
    private func saveIPA() {
        guard SaveIPA.offers(cachedIPA), let cached = cachedIPA, !saveIPAPending else {
            return
        }
        saveIPAPending = true
        let owner = app.name
        let suggested = StagedIPAFiles.suggestedName(appName: app.shownName, version: cached.version)
        let folder = SaveIPA.startFolder(
            last: saveIPAFolder,
            desktop: FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first,
            isFolder: { path in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                    && isDirectory.boolValue
            }
        )
        // Graft's own folders, which a save is refused: read now, while the
        // user picks a place, if nothing has read them yet; awaited, not
        // started again, once the panel answers.
        let settingsRead: Task<Void, Never>? = settings.paths == nil
            ? Task { _ = try? await settings.loadSettings() }
            : nil
        Task { @MainActor in
            defer { saveIPAPending = false }
            saveOutcome = nil
            guard let url = await files.chooseAppIPASaveURL(suggested, folder) else { return }
            // The panel's answer, read as it closes: a file already there
            // only once the user chose Replace.
            let replacing = FileManager.default.fileExists(atPath: url.path)
            savingIPA = owner
            defer { savingIPA = nil }
            await settingsRead?.value
            if settings.paths == nil {
                _ = try? await settings.loadSettings()
            }
            if let refusal = SaveIPA.refusal(for: url, paths: settings.paths) {
                saveOutcome = .failed(app: owner, refusal)
                return
            }
            do {
                let saved = try await store.saveIPA(appName: owner, to: url, replacing: replacing)
                // Only a save that happened moves the next panel's folder.
                saveIPAFolder = url.deletingLastPathComponent().path
                saveOutcome = .saved(app: owner, saved)
            } catch is CancellationError {
                return
            } catch {
                saveOutcome = .failed(app: owner, error.localizedDescription)
            }
        }
    }

    /// Why the older-versions sheet's Get can't start: what blocks Get
    /// latest, or a get, drop or build already running for this app (it
    /// could start one while the sheet is open).
    static func olderVersionBlockedReason(accountBusy: String?, busy: Bool) -> String? {
        if let accountBusy { return accountBusy }
        return busy ? "Wait for this app's download, IPA drop or build to finish." : nil
    }

    /// The Tweaks section (D§6.1 item 10): `TweaksSection`, over the app's
    /// attached filenames joined against the library. The Attach sheet is
    /// this page's.
    private var tweaksSection: some View {
        TweaksSection(
            tweaks: TweaksSection.attachedTweaks(app.tweaks, from: tweaksStore.tweaks),
            refusal: Self.attachRefusal(app.platform),
            error: tweakError,
            onAttach: { showingAttachSheet = true },
            onDetach: { filename in Task { await detachTweak(filename) } },
            onDismissError: { tweakError = nil }
        )
        .sheet(isPresented: $showingAttachSheet) {
            AttachTweaksSheet(store: store, app: app, tweaksStore: tweaksStore)
        }
    }

    /// The build log (D§6.1 item 6): this session's, or one line.
    private var logSection: some View {
        BuildLogSection(lines: logLines, lastBuild: lastBuild, onOpenBuilds: showBuilds)
    }

    /// - Parameter options: the run's own options, passed rather than read off
    ///   `buildOptions` at the moment they are needed. Build & Install hands
    ///   over the pane's own; `startMacBuild` hands over a copy with
    ///   `forPlaycover` set, which is what keeps the Mac target an action
    ///   instead of a state the pane can be left in.
    /// - Parameter placing: a staged export's folder: the CLI writes there,
    ///   and the file is moved to where the user chose once it has
    ///   (`finishExport`).
    @MainActor
    private func runBuild(options: BuildOptions, placing: ExportStaging? = nil) async {
        launchedOptions = options
        // Captured once: `self` is a value copy, so `app` inside the event
        // callback would still name the app that started the build even after
        // the user selects a different one. That's what we want for `owner`,
        // and it's why the "is this still the displayed app" test has to read
        // `logOwner` (@State, shared storage) instead of `app`.
        let owner = app.name
        // The subprocess gets a scope of its own so its `defer` releases
        // `buildingApp` — and with it the Build button and the sidebar's
        // Remove — before the two refreshes below go out. Neither of them is
        // part of the build, and neither should extend how long the app looks
        // like one is running.
        // A Mac build keeps the slot through the handoff and the CLI's wait for
        // PlayCover's install, so the pane shows "Waiting for PlayCover to
        // install …" with Stop available (spec 5d item 7); released below.
        let holding = Self.holdsSlotThroughHandoff(options)
        let events = await runBuildProcess(
            owner: owner, options: options, placing: placing, keepingSlot: holding
        )
        let built = events != nil
        // An export's confirmation, only once it finished cleanly: a stop or a
        // failure after the file went down says so in the pane instead.
        if options.exportPath != nil, logOwner == owner {
            exported = events.flatMap(Self.exportedRecord(in:))
        }
        // Where it delivered, for the status line, only once it finished
        // cleanly. On the page only: VoiceOver has already heard the build
        // end, and its next step, from the store (`ConfigStore.notify`).
        if options.exportPath == nil, logOwner == owner, let events {
            delivered = Self.delivery(in: events, options: options, device: launchedDevice)
        }
        // One read of the build log serving both things that want it: the meta
        // strip, and — for a Mac build — the filename PlayCover is handed. Two
        // `--builds` runs would be two answers about one build, and the second
        // could see a row the first did not.
        //
        // Still skipped when neither wants it, which is what the `logOwner`
        // guard used to say on its own: a build the user navigated away from
        // has no meta strip to fill, and its record would land in the other
        // app's.
        let handingOver = built && options.forPlaycover
        // Read outside this Task when a Stop canceled it: `runOnce` in a
        // canceled Task kills its own child at once, so the read came back
        // nil and "Last build" went from "just now" to "—" over a history the
        // stop had not touched (a stop writes no row). An unstructured Task
        // does not inherit the cancellation.
        let finished: BuildRecord?
        if logOwner == owner || handingOver {
            finished = Task.isCancelled
                ? await Task { await lastBuildRecord(of: owner) }.value
                : await lastBuildRecord(of: owner)
        } else {
            finished = nil
        }
        if logOwner == owner {
            lastBuild = finished
        }
        // Before the delivery refresh below, which is about phones and has
        // nothing to say about this run: the press asked for an app on this
        // Mac, and it should not wait behind a subprocess that cannot affect it.
        if handingOver {
            await handOffToPlayCover(record: finished, owner: owner)
        }
        if holding {
            store.endBuild(appName: owner)
        }
        // Not guarded by `logOwner`, unlike everything above: `deliveryStates`
        // is the store's, read by the sidebar badge and by this pane's warning
        // card for whichever app is showing. A build the user navigated away
        // from is exactly the case that needs it — otherwise the amber
        // "Changed since the last delivery" card outlives the build that made
        // it current, and the user rebuilds to try to clear it.
        //
        // Detached when this Task was canceled, because awaiting it there
        // does nothing at all: `refreshDeliveryStates` checks `Task.isCancelled`
        // and unwinds silently, by design, so a Stop pressed during `lc-push`
        // would leave the badge reading "up to date" over a phone now holding
        // a half-written file. That is the single case where the badge is most
        // wrong and most worth correcting, so it must outlive the cancel that
        // caused it.
        if Task.isCancelled {
            store.refreshDeliveryStatesDetached()
        } else {
            await store.refreshDeliveryStates()
        }
        deliveryRefreshPending = false
    }

    /// Whether the build slot stays claimed after the CLI's build ends, for
    /// the handoff to PlayCover and its wait: a Mac build's. Pure, so the rule
    /// is checkable without hosting the pane.
    static func holdsSlotThroughHandoff(_ options: BuildOptions) -> Bool {
        options.forPlaycover
    }

    /// - Returns: the stream's events when the CLI finished this build
    ///   cleanly — not canceled, no throw, exit 0 — and nil otherwise. The
    ///   three `return nil` sites below are exactly the three that already
    ///   report a failure, so the answer cannot drift from what the pane paints.
    ///
    ///   `runBuild`'s export confirmation reads the events, for the file
    ///   the export wrote. Its PlayCover handoff reads only whether they
    ///   came back, and it has to: after a
    ///   cancel or a failure the newest row in the build log belongs to some
    ///   *earlier* run, which for an app built for this Mac yesterday is a
    ///   perfectly good Mac archive — handing that over would install a
    ///   stale app and look like it worked.
    @MainActor
    @discardableResult
    private func runBuildProcess(
        owner: String, options: BuildOptions, placing: ExportStaging? = nil,
        keepingSlot: Bool = false
    ) async -> [BuildEvent]? {
        logLines = []
        exported = nil
        delivered = nil
        buildState = .running(stage: "starting")
        // The note describes a check of the *previous* delivery, and this build
        // is about to replace it. Leaving "the record still stands" under a
        // freshly pushed file would attach a device check to a delivery no
        // device has seen.
        deviceCheck = nil
        // `store.launchBuild` already claimed the slot, synchronously, before
        // this Task existed — that is what makes a double-click unable to
        // start a second build. This only has to release it, unless the
        // caller keeps it for the handoff (`holdsSlotThroughHandoff`).
        defer { if !keepingSlot { store.endBuild(appName: owner) } }
        do {
            // Options MUST precede the positional app name. The CLI is a Click
            // Group, so option parsing stops at the first positional and every
            // later token is swallowed as another app name — a trailing
            // --dry-run silently became an app called "--dry-run" while the
            // real build ran for real, installing to the device.
            let arguments = [Flag.json] + options.cliArgs + [app.name]
            let exporting = options.exportPath != nil
            let streamed = try await runner.stream(arguments: arguments) { event in
                handle(event: event, owner: owner, exporting: exporting, placing: placing)
            }
            // A staged export's stderr names the staging folder, the only
            // path the CLI knew: said as the user's file instead.
            let result = placing.map { $0.userFacing(streamed) } ?? streamed
            // Ordered on the cancel, not on the exit status. A Stop pressed
            // after the child has already exited 0 — the continuation waits for
            // both drainers to hit EOF, so the slot is still claimed and Stop
            // is still on screen — reaps nothing, so `exitCode` is 0 and the
            // old `if result.exitCode != 0` took neither branch. The queued
            // `.finished` event is meanwhile dropped by `handle`'s canceled
            // guard, so the pane sat painted as a running build forever.
            // A stop the CLI reported counts too (C-STOP), read off the
            // collected events rather than the callback: a stop nobody pressed
            // here — `kill` from Terminal — exits non-zero, and without this it
            // painted a red Retry over a build that only did as it was told.
            // Ahead of the exit status for the same reason as the cancel: a
            // stopped Mac build must never fall through to the PlayCover
            // handoff, which would hand over an *earlier* build's archive.
            if store.wasCancelled(owner) || BuildProgress.stopReported(in: result.events) {
                noteCancelled(result: result, owner: owner)
                return nil
            } else if let step = BuildProgress.nextStepReported(in: result.events) {
                // A step for the person (D1), which the CLI exits 1 for: not
                // the unexplained failure below, whose stderr would put a ✗
                // in the log and a red Retry over it. Said again here for a
                // `build-end` still queued behind the exit.
                store.noteNextStep(appName: owner, step)
                setBuildState(.idle, owner: owner)
                return nil
            } else if result.exitCode != 0 {
                report(unexplained: result, owner: owner)
                // Not only a failure: an Apple TV app's extensions need more
                // of the week's App IDs than are left, and it can install
                // without them. Asked once the failure is said.
                if let message = Self.extensionsOffer(in: result.events), options.exportPath == nil {
                    extensionsOffer = ExtensionsOffer(app: owner, message: message,
                                                      options: options.withoutExtensions(),
                                                      deviceName: launchedDevice)
                }
                return nil
            }
            // Still holding the build slot, so the move is part of the run.
            if let placing {
                return await finishExport(placing, events: result.events, owner: owner)
            }
            return result.events
        } catch {
            // `stream` throws rather than returning only when the Task was
            // already canceled before the child launched — `ProcessHandle`
            // refuses to adopt and resumes with `CancellationError`, so no
            // subprocess is spawned at all. Same reading as the branch above.
            if store.wasCancelled(owner) || error is CancellationError {
                noteCancelled(result: nil, owner: owner)
            } else {
                // Recorded on the store first and unconditionally, for the same
                // reason `handle(event:owner:)` does: this view may no longer
                // exist. `setBuildState` writes to `@State` and is a no-op once
                // the section has been switched away from.
                store.noteBuildFailure(appName: owner, message: error.localizedDescription)
                setBuildState(.failed(message: error.localizedDescription), owner: owner)
            }
            return nil
        }
    }

    /// Move a staged export's file to where the user chose, then say how the
    /// run ended (`ExportStaging.finishRun`): the line naming the file and the
    /// `build-end` the pane held back (`ExportStaging.holdsUntilPlaced`), or a
    /// failure saying why the file isn't there. Through `handle`, so the
    /// store's banner and failure card, the header and the transcript all hear
    /// it the way they hear the CLI. A Stop while the file was being copied
    /// into place is a stop, like one during the build.
    ///
    /// - Returns: the events, with the placed record last for the pane's
    ///   confirmation (`exportedRecord(in:)`), or nil when it wasn't placed.
    @MainActor
    private func finishExport(
        _ staging: ExportStaging, events: [BuildEvent], owner: String
    ) async -> [BuildEvent]? {
        switch await staging.finishRun(events: events, app: owner, say: { handle(event: $0, owner: owner) }) {
        case let .placed(all):
            return all
        case .failed:
            return nil
        case .stopped:
            noteCancelled(result: nil, owner: owner)
            return nil
        }
    }

    /// The archive a finished Mac build should hand to PlayCover, or nil.
    ///
    /// Static and pure, for the reason `identityLine` is: every refusal here is
    /// checkable without hosting the pane or spawning a subprocess, and this is
    /// the one place a phone artifact could reach `--install-to-mac`.
    ///
    /// `isForThisMac` is the load-bearing guard and is read off the **build
    /// log**, not off the options the run was started with. Those two can
    /// disagree — a `graft` predating the `target` column, a row written
    /// by a build that raced this one — and the CLI's record is the side that
    /// knows what the artifact actually is. `--install-to-mac` itself does not
    /// check: it hands whatever file it is named to PlayCover, so a phone
    /// build sent through here installs an app whose tweak still wants the
    /// private framework macOS does not have.
    ///
    /// `success` because a failed build's row carries no `ipa_path` at all
    /// (`cli.py` NULLs it), so this would be a nil unwrap away from the same
    /// answer — but stating it makes the guard survive that changing.
    static func handoffFilename(from record: BuildRecord?) -> String? {
        guard let record, record.success, record.isForThisMac else { return nil }
        guard let path = record.ipaPath else { return nil }
        let filename = (path as NSString).lastPathComponent
        return filename.isEmpty ? nil : filename
    }

    /// What handing a finished Mac build to PlayCover did — and the whole of
    /// what that is allowed to contribute to the pane.
    ///
    /// **A failed handoff is not a failed build**, and this type is where that
    /// stops being a rule somebody has to remember. Its only member is
    /// `logLines`: a handoff can add transcript and nothing else, because
    /// `[LogLine]` has no way to express a failed build. `buildState` and
    /// `store.noteBuildFailure` — the only two things that paint one — are out
    /// of reach from here by construction rather than by care.
    ///
    /// That matters because PlayCover can't run every app, tweaked or not, and
    /// by the time it is asked the archive has been built, signed, prepared
    /// and written to the build log. A row marked failed is one the user
    /// rebuilds for nothing; the retry is that row's own Install on Mac…,
    /// against the file already on disk.
    ///
    /// The handoff and the wait it starts are streamed into the log as they
    /// happen (`MacInstall.streamLines`); this is how it ended.
    enum Handoff: Equatable {
        /// The build finished, but the log has no Mac archive to hand over.
        case noArchive
        /// The CLI's wait ended: installed, not confirmed, or stopped. `app`
        /// names the app when the archive didn't.
        case ended(MacInstall, app: String)
        /// PlayCover would not take it. `complaint` is the CLI's own sentence,
        /// carried rather than composed — the same rule
        /// `StagedIPAStore.DeleteAnswer.inUse` follows.
        case refused(filename: String, complaint: String)

        var logLines: [LogLine] {
            switch self {
            case .noArchive:
                return [LogLine(kind: .warn, text:
                    "The build finished, but Graft recorded no Mac archive to "
                    + "hand over. Check the Builds page.")]
            case let .ended(install, app):
                return install.endingLines(app: app, retry: .buildsRow)
            case let .refused(filename, complaint):
                return [
                    LogLine(kind: .warn, text: "  ✗ \(complaint)"),
                    // Names the file, because the sentence's whole job is to
                    // stop a rebuild: the artifact this run made is still
                    // there, and the row that holds it is where the retry is.
                    LogLine(kind: .warn, text:
                        "The build succeeded and \(filename) is saved. To retry, choose "
                        + "Install on Mac… on its row in Builds."),
                ]
            }
        }

        /// How `install` ended, as a `Handoff`.
        static func of(_ install: MacInstall, filename: String, app: String) -> Handoff {
            install.complaint.map { .refused(filename: filename, complaint: $0) }
                ?? .ended(install, app: app)
        }
    }

    /// Hand the archive a Mac build just produced to PlayCover. See `Handoff`.
    ///
    /// Runs while the build slot is still claimed (`holdsSlotThroughHandoff`):
    /// the CLI waits up to two minutes for PlayCover's install, the log says
    /// "Waiting for PlayCover to install …", and Stop ends the wait — never
    /// the handoff, which PlayCover already has.
    ///
    /// **Two things here are not covered by a test, and both were measured
    /// rather than assumed** — each mutated on its own and the whole suite
    /// re-run, 735 passing either way:
    ///
    ///  - `runBuild`'s `built` gate. Drop it and a *canceled* Mac build hands
    ///    over the previous run's archive, which `handoffFilename` accepts
    ///    quite correctly — it is a successful Mac row — so the app that
    ///    appears is yesterday's and nothing says so.
    ///  - the absence of a `setBuildState(.failed:)` here. `Handoff` puts a
    ///    build failure out of reach of the value this returns, not of the
    ///    function that returns it.
    ///
    /// Both need the pane hosted against a real `graft` build to assert,
    /// which is why they are written down instead of covered.
    @MainActor
    private func handOffToPlayCover(record: BuildRecord?, owner: String) async {
        guard let filename = Self.handoffFilename(from: record) else {
            append(.noArchive, owner: owner)
            return
        }
        // Before the await, so the transcript shows the wait rather than
        // stopping at `✓ done` for however long PlayCover takes to answer.
        // Shaped like the CLI's own stage lines because it is one more step in
        // the same list, even though no `stage` event carries it.
        appendLog(.arrow, "→ playcover", owner: owner)
        let app = store.shownName(of: owner)
        let install = await staged.installToMac(filename: filename) { event in
            if case .handedToPlayCover = event { store.noteWaitingForPlayCover(owner) }
            for line in MacInstall.streamLines(for: event, app: app) {
                appendLog(line.kind, line.text, owner: owner)
            }
        }
        store.noteWaitingForPlayCover(nil)
        append(.of(install, filename: filename, app: app), owner: owner)
    }

    @MainActor
    private func append(_ handoff: Handoff, owner: String) {
        guard logOwner == owner else { return }
        logLines += handoff.logLines
    }

    /// Append one line to this pane's transcript, if the pane still shows the
    /// build it belongs to. The same guard every other write to `logLines`
    /// carries, and for the same reason: a line about example must not appear
    /// under delta.
    @MainActor
    private func appendLog(_ kind: LogLine.Kind, _ text: String, owner: String) {
        guard logOwner == owner else { return }
        logLines.append(LogLine(kind: kind, text: text))
    }

    /// Record a build the user stopped, in both places a build's ending lands.
    ///
    /// The store's half is unguarded and the panel's half isn't, the same
    /// split every other completion path here uses: `buildFailures` is read by
    /// whichever pane is on screen later, `logLines` and `buildState` belong to
    /// this one.
    @MainActor
    private func noteCancelled(result: CLIRunner.RunResult?, owner: String) {
        // Read before the store is told, because `noteBuildCancelled` is what
        // ends the build as far as everything else is concerned.
        let stage = store.buildStage
        // Read before the store is told: this is the exposure as of the kill.
        let aftermath = store.deviceExposure.cancelAftermath
        store.noteBuildCancelled(appName: owner)
        guard logOwner == owner else { return }
        logLines += Self.stopTranscript(stage: stage, aftermath: aftermath, result: result)
        buildState = .cancelled
    }

    /// What a stopped build adds to the log, under whatever the stream had
    /// already put there.
    ///
    /// Static and pure, like `handoffFilename`, so the sentence a Stop leaves
    /// is checkable without hosting the pane or running a build.
    ///
    /// - Parameters:
    ///   - stage: the stage the build was in when it was stopped, read before
    ///     the store was told.
    ///   - aftermath: what the stop left on the phone, from the same folded
    ///     value the confirmation used.
    ///   - result: the subprocess's result, or nil when no subprocess ran.
    static func stopTranscript(
        stage: String?, aftermath: String?, result: CLIRunner.RunResult?
    ) -> [LogLine] {
        // Names the stage it actually died at, which the confirmation could
        // not: that sheet was written when it was presented, and the build
        // went on advancing while the user read it. A cancel that says
        // "Stopped while sending to LiveContainer" is the only version of
        // this the user can act on, because it is the only one taken after
        // the fact.
        var lines = [LogLine(kind: .warn, text: StageName.stoppedLine(stage))]
        // From the same folded value the confirmation used, so the two cannot
        // disagree. Reading `buildStage` here was the bug: it is nil in exactly
        // the window the warning had just described, so the sentence the user
        // was warned about was the one the log then declined to write.
        if let aftermath {
            lines.append(LogLine(kind: .warn, text: aftermath))
        }
        // The CLI's own last words reach the log when they can explain
        // something. Skipping this whole path on a cancel threw away the
        // explanation for a build that had genuinely failed a second before
        // the kill landed — the phone unplugged, the app gone from config.yaml
        // — leaving an empty pane and no hint. It is rendered as transcript,
        // not as a failure: the header says `.cancelled`, and
        // `report(unexplained:)` is still the only thing that paints a build
        // red.
        //
        // **Not when the CLI reported the stop (C-STOP).** Then it ended
        // where it was told to, and its stderr has no `error:` block in it —
        // under `--json` it is the build's own narration, which the CLI sends
        // there to keep stdout for events. Dumping it put "✗ exit 143" under
        // "Stopped during cyan." and then replayed every stage line the panel
        // had already shown. A build that failed before the kill reports
        // `build-end ok: false`, not `stopped: true`, so it still gets here.
        if let result, result.exitCode != 0, !BuildProgress.stopReported(in: result.events) {
            lines += CLIFailure
                .logText(exitCode: result.exitCode, stderr: result.stderr)
                .map { LogLine(kind: .warn, text: $0) }
        }
        return lines
    }

    /// A non-zero exit the event stream never accounted for.
    ///
    /// The CLI can fail before `build-start` — the app gone from config.yaml,
    /// an unplugged phone — in which case `handle(event:)` never fires and the
    /// whole explanation is on stderr, which this view used to throw away in
    /// favour of "exit N" over an empty log panel.
    ///
    /// The log panel is what actually shows it. `BuildState.failed`'s message
    /// is carried but not rendered here — BuildButton turns any failure into
    /// "Retry" — and a hint runs to two lines anyway, which is a log's shape
    /// and not a button's.
    @MainActor
    private func report(unexplained result: CLIRunner.RunResult, owner: String) {
        // Ahead of the ownership guard, like `handle(event:owner:)`'s call to
        // `store.note(_:forBuildOf:)` and for the same reason: a build that
        // failed while the user was in another section has to leave a trace
        // somewhere that still renders. `note` has already recorded a
        // `build-end` failure if there was one; this covers the case there
        // wasn't — the CLI raising before `build-start`, which is the failure
        // this whole method exists for.
        if store.buildFailures[owner] == nil {
            store.noteBuildFailure(appName: owner, message: result.failureSummary)
        }
        guard logOwner == owner else { return }
        // `build-end` already said what went wrong — its message is the CLI's
        // structured one and beats anything stderr has.
        if case .failed = buildState { return }
        logLines += CLIFailure
            .logText(exitCode: result.exitCode, stderr: result.stderr)
            .map { LogLine(kind: .warn, text: $0) }
        buildState = .failed(message: result.failureSummary)
    }

    /// Guard for every write the build path makes to the shared log/state:
    /// the stream callback keeps firing long after a selection change (and
    /// after a cancel — `CLIRunner.stream` blocks in a continuation that only
    /// resumes on process exit), so an unowned event must be dropped rather
    /// than repainting whichever app the user is now looking at.
    private func setBuildState(_ state: BuildState, owner: String) {
        guard logOwner == owner else { return }
        buildState = state
    }

    @MainActor
    private func refreshLastBuild() async {
        lastBuild = await lastBuildRecord(of: app.name)
    }

    /// The newest row `--builds` has for one app, or nil.
    ///
    /// Takes the name rather than reading `app.name`, because `runBuild` calls
    /// it about the build's *owner* — which is the displayed app only until the
    /// user clicks another one mid-build.
    ///
    /// Answers nil where `refreshLastBuild` used to leave `lastBuild` untouched
    /// on a failed subprocess. That difference is real but confined: the one
    /// caller that assigns it does so straight after a build, where a
    /// `--builds` run that could not even start is not evidence the previous
    /// record still describes anything.
    @MainActor
    private func lastBuildRecord(of appName: String) async -> BuildRecord? {
        let result = try? await runner.runOnce(
            arguments: [
                Flag.json, Flag.builds, Flag.buildsApp, appName, Flag.buildsLimit, "1",
            ]
        )
        guard let stdout = result?.stdout else { return nil }
        for event in stdout.buildEvents() {
            if case let .buildRecord(record) = event { return record }
        }
        return nil
    }

    /// Re-read which IPA the next build would use — and keep the answer only
    /// if this pane still shows the app it was asked for.
    ///
    /// `app` is this struct copy's, so it always names the app the read
    /// started for; `logOwner` is shared `@State` storage and names the app on
    /// screen *now* (the distinction `runBuild` draws). Both callers can be
    /// overtaken by a sidebar click: the per-app `.task`, and the completion
    /// watcher a drop or get finishing just after a switch triggers.
    private func refreshCachedIPA() async {
        let owner = app.name
        do {
            let record = try await store.cachedIPA(appName: owner)
            guard logOwner == nil || logOwner == owner else { return }
            cachedIPA = record
        } catch {
            guard logOwner == nil || logOwner == owner else { return }
            ipaError = error.localizedDescription
        }
    }

    private func detachTweak(_ filename: String) async {
        tweakError = nil
        do {
            _ = try await store.detachTweak(appName: app.name, filename: filename)
        } catch {
            tweakError = error.localizedDescription
        }
    }

    /// - Parameter exporting: the run is an export, whose first line says so:
    ///   `→ export: example (unsigned)`. Its `build-start` names no delivery.
    /// - Parameter placing: the export writes into this staging folder, and
    ///   the pane moves the file into place after it: the CLI's
    ///   `ipa-exported` and its successful `build-end` wait for that
    ///   (`finishExport`), and the rest name the user's file rather than the
    ///   staging folder (`ExportStaging.heard`).
    @MainActor
    private func handle(
        event cliEvent: BuildEvent, owner: String, exporting: Bool = false,
        placing: ExportStaging? = nil
    ) {
        var event = cliEvent
        if let placing {
            guard let heard = placing.heard(cliEvent) else { return }
            event = heard
        }
        // Everything outside the build stream is not this panel's business.
        guard let progress = event.progress else { return }
        // Recorded ahead of the ownership guard, and the only line here that
        // is: these records belong to the store, not to the panel, and it is
        // the build the user navigated away from that needs them most — that
        // user is about to import an IPA that crashes, or is looking at a pane
        // with no sign the build failed at all. Same reasoning as `runBuild`'s
        // unguarded `refreshDeliveryStates()`.
        store.note(progress, forBuildOf: owner)
        // Drop everything from a build the pane is no longer showing. Clearing
        // `logLines` on an app switch is not enough on its own: the subprocess
        // is still alive and its events would refill the panel under the new
        // app's name a second later.
        guard logOwner == owner else { return }
        // And everything from a build the user has stopped. `stream`'s
        // continuation resumes on the MainActor while the stdout reader thread
        // may still have decoded events queued as unstructured
        // `Task { @MainActor in onEvent(event) }` jobs — the same ordering
        // `CLIRunner.streamEvents` sidesteps by reading `result.events`. One
        // of those landing after the cancel repaints `buildState` back to
        // `.running(stage:)` and strands the pane showing a live build for a
        // process that is already dead.
        guard !store.wasCancelled(owner) else { return }
        // The header's state machine, which is the only part of this stream
        // that is this panel's own. The transcript below is not: it is the
        // same mapping the re-install sheet and the replayed build log render,
        // and keeping a third copy of it here is what let a failed build read
        // `✗ <error>` in this panel and `✗ <error> (12.4s)` in the sheet that
        // replays the very same build-end off disk.
        switch progress {
        case .stage(let name, "start"):
            buildState = .running(stage: name)
        case .finished(let ok, let error, _):
            buildState = ok ? .ok : .failed(message: error ?? "failed")
            deliveryRefreshPending = ok
        case .nextStep:
            // A step for the person, not a failure (D1): the button offers
            // Build & Install again, for after it, and no red Retry.
            buildState = .idle
        case .stopped:
            // `noteCancelled` writes the transcript line, naming the stage.
            buildState = .cancelled
            return
        default:
            break
        }
        logLines += exporting
            ? BuildLogView.lines(for: event, startVerb: "export", startDetail: IPAExportedRecord.signing(
                // The CLI never fakesigns an Apple TV app's export.
                fakesigned: app.exportFakesign && app.platform != .tvos,
                withEntitlements: !app.exportEntitlements.isEmpty
            ))
            : BuildLogView.lines(for: event)
    }
}

/// Takes the window's title out of the toolbar where SwiftUI can (macOS 15
/// and later): the app page's header already says the name (D§6.1 item 8).
/// The window keeps the title, for the Window menu.
private struct HidesToolbarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}

/// The app page header's Edit App…: a full-size bordered button with the
/// pencil, named for the sheet it opens. Plain: Build & Install is the
/// page's one filled button, and this one isn't the default action, so
/// Return never opens the sheet.
struct EditAppButton: View {
    static let label = "Edit App…"
    /// Bordered, never prominent: a value, so a test can say which.
    static let style = BorderedButtonStyle()

    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Symbols.edit.label(Self.label)
        }
        .buttonStyle(Self.style)
        .labelStyle(.titleAndIcon)
    }
}
