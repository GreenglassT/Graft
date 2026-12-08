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
    /// `ContentView`'s App Store store, shared with Settings: the Source IPA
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
    /// What the build-target bar's Change control does: in the app, select the
    /// Settings section.
    ///
    /// A closure passed in rather than a `Binding<SidebarItem?>` taken from
    /// here — `ContentView` owns `selection`, and this pane has no other reason
    /// to know the sidebar exists. See `BuildTargetBar.onChange` for why Change
    /// navigates instead of showing the picker inline.
    let showSettings: () -> Void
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
    /// Open with JIT (spec §7): the header's button or Build options' entry,
    /// the sheet, and the session line under the header. Observed (B5), so
    /// the pane redraws as its checks and its session change. Nil, in a test
    /// of something else, offers no Open with JIT.
    @ObservedOptionalObject var jit: JITStore?

    /// Whether App Store gets run here: what a missing IPA's wait suggests
    /// (`missingIPA`).
    @Environment(\.macSupport) private var mac

    @State private var buildState: BuildState = .idle
    /// True from a build's good finish until the delivery refresh after it
    /// lands: until then `store.deliveryStates` still holds the record from
    /// before the build, which `headerBuildState` mustn't read as stale.
    @State private var deliveryRefreshPending = false
    @State private var logLines: [LogLine] = []
    @State private var lastBuild: BuildRecord?
    @State private var cachedIPA: CachedIPARecord?
    @State private var ipaError: String?
    @State private var showingAttachSheet: Bool = false
    @State private var tweakError: String?
    @State private var buildOptions = BuildOptions()
    /// The options the running build launched with (`runBuild`): what the
    /// header's pills show while it runs, so a pick changed meanwhile, for
    /// the next Build & Install, doesn't relabel the build in flight.
    @State private var launchedOptions: BuildOptions?
    @State private var showingOptions = false
    @State private var showingEditSheet = false
    /// Get an older version…'s sheet (`AppStoreVersionsSheet`).
    @State private var showingOlderVersions = false
    @State private var deviceCheck: DeviceCheck?
    @State private var pendingCancel: AppRecord?
    /// The app whose unverified decrypt the user is being asked about, while
    /// "Use it anyway…"'s confirmation is up (C-UNVERIFIED).
    @State private var confirmingUnverified: String?
    /// What the last export from this pane wrote, for its confirmation and
    /// Show in Finder. Goes when the next build starts or the app changes.
    @State private var exported: IPAExportedRecord?
    /// The last build's push into LiveContainer, for its next-step card;
    /// gone when the next build starts or another app is shown.
    @State private var sentToLiveContainer: LiveContainerSent?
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
        showSettings: @escaping () -> Void,
        playCover: PlayCover,
        appUpdates: AppUpdatesStore? = nil,
        setUpLiveContainer: ((String) -> Void)? = nil,
        files: StagedIPAFiles = .inert,
        jit: JITStore? = nil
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
        self.playCover = playCover
        self._appUpdates = ObservedOptionalObject(wrappedValue: appUpdates)
        self.setUpLiveContainer = setUpLiveContainer
        self.files = files
        self._jit = ObservedOptionalObject(wrappedValue: jit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
                .padding(.horizontal, Metrics.paneGutter).padding(.vertical, Metrics.sectionGap)
            updateLine
            // A hidden Open with JIT session of this app: one line, with
            // Show and Stop (spec §7.2).
            if let jit, let s = jit.session, s.key.app == app.name, s.hidden {
                JITSessionLine(store: jit, session: s)
                    .padding(.horizontal, Metrics.paneGutter).padding(.bottom, Metrics.innerPadding)
            }
            Divider().background(Palette.line)

            // Above the ScrollView, not inside it, so it stays beside the
            // button it describes: Build & Install is pinned in the header, and
            // a destination label that scrolls out of view answers "where is
            // this going" only until you scroll. What that costs is measured in
            // `BuildTargetBar`'s own comment — an unbounded string on a
            // single-row bar escapes as *width*, not as the height this pane's
            // scrolling sections risk — which is why everything on it is
            // `lineLimit(1)`.
            buildTargetBar
            Divider().background(Palette.line)

            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                    metaStrip
                    encryptedBinariesCard
                    lastBuildFailureCard
                    nextStepCard
                    exportedCard
                    liveContainerSentCard
                    deliverySection
                    ipaSection
                    tweaksSection
                    logSection
                }
                .padding(.horizontal, Metrics.paneGutter).padding(.vertical, Metrics.sectionGap)
            }
        }
        .background(Palette.bg)
        .navigationTitle(app.shownName)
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
            sentToLiveContainer = nil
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
        // Keyed on the version pin as well as the app, because the Source IPA
        // card answers "which IPA will the next build use", and `preferred_version`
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
        // **Gated on `hasLoaded`, never on the list being empty.** This view is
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
        // `TweaksStore.hasLoaded` is the same answer.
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
            guard !app.tweaks.isEmpty, !tweaksStore.hasLoaded else { return }
            do { _ = try await tweaksStore.loadTweaks() }
            catch {
                // A canceled load is not a failed one — `ContentView`'s
                // stance, and it holds here for the same reason: leaving the
                // pane cancels this task, `CLIRunner` reports the SIGTERM'd
                // child as an ordinary non-zero exit, and the error that comes
                // back is indistinguishable from a real failure. Clicking
                // another row in the merged sidebar is an ordinary gesture and
                // must not leave a banner behind.
                guard !Task.isCancelled else { return }
                // Said rather than swallowed, because the failure is otherwise
                // invisible: the rows degrade to exactly what they used to
                // show, so the user sees filenames here and full names one
                // click away in the Tweaks section with nothing to explain it.
                tweakError = "Couldn't read your tweak library, so these rows show "
                    + "filenames: \(error.localizedDescription)"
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
                appIcon: artwork.image(for: app.bundleId)
            ) { showingEditSheet = false }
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
    }

    private var head: some View {
        HStack(spacing: 12) {
            AppIcon(name: app.name, size: 44, image: artwork.image(for: app))

            VStack(alignment: .leading, spacing: 2) {
                // One line, like the bundle id below it. The control cluster to
                // the right holds priority, so this column is where a narrow
                // header's shortfall lands — and the widest that cluster ever
                // gets is mid-build, when the button reads "Sending to
                // LiveContainer…" and a Stop button appears beside it. Unlimited, "Example+"
                // wrapped to "YouT / ube+" for the whole build and the header
                // grew a line while it ran.
                Text(app.shownName)
                    .tightTitle()
                    .lineLimit(1)
                    .truncationMode(.tail)
                // The header's shock absorber. Everything to the right of the
                // Spacer is now pinned to its intrinsic width, so this is what
                // gives when the window narrows — and a truncated bundle id is
                // the cheapest thing on this row to lose. `.middle` is what
                // makes that true, and `identityLine` orders the three tokens
                // around it.
                Text(Self.identityLine(app))
                    .font(AppFont.mono)
                    .foregroundStyle(Palette.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: Metrics.controlGap)

            // Two sizes on this row, and only two: the primary action at its
            // own size, every secondary control at `.small`. It used to be
            // three — Edit… at 20pt beside a 30pt Build & Install and a 30pt
            // options chevron — with the chevron the odd one out, a secondary
            // affordance drawn at the primary's height.
            //
            // Levelling *up* to 30pt was the other option and is worse in both
            // directions: it flattens the hierarchy on the one row where the
            // app has a clear primary, and the extra width pushes the cluster
            // past the pane at 1000pt, truncating "Edit…" to "E…".
            HStack(spacing: Metrics.controlGap) {
                Button("Edit…") { showingEditSheet = true }
                    .controlSize(.small)

                // Open with JIT, when the check gives a reason to think the
                // app can use JIT here (`JITStore.placement`).
                if let jit, let device = jitDevice, let check = jitCheck,
                   JITStore.placement(check: check) == .header {
                    let why = jitDisabled(check: check, device: device, jit: jit)
                    Button(JITStore.buttonLabel) { openWithJIT(jit, device: device) }
                        .controlSize(.small)
                        .disabled(why != nil)
                        .help(why ?? JITStore.buttonHelp(appName: app.shownName))
                        // Below Build & Install, above the option pills (spec §7.1).
                        .layoutPriority(-0.5)
                }

                ForEach(headerOptions.activeOptions, id: \.self) { option in
                    Button {
                        clear(option)
                    } label: {
                        HStack(spacing: 4) {
                            Text(label(for: option)).font(AppFont.monoSmall).lineLimit(1)
                            Symbols.clearOption.image(size: 8)
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Palette.warn.opacity(0.18))
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.warn)
                    .help("Clear \(label(for: option))")
                    .disabled(isBuilding)
                    // Lowest priority in the cluster, so the pills are what
                    // give when the header runs out of room. Up to five of
                    // these can be showing at once — and one of them is named
                    // after the device, so its width is a phone's name — which
                    // is enough to overrun the header at any window size. Left
                    // at the cluster's own priority they took that space from
                    // Build & Install, truncating the primary action to "B…"
                    // while a pill sat beside it at full width. Each pill keeps
                    // `lineLimit(1)` and a `.help` with its full label, so what
                    // it loses is recoverable.
                    .layoutPriority(-1)
                }

                // Gated on the *shared* flag, not the local `buildState`: after
                // an app switch `buildState` is reset (see the per-app task) so
                // this button would otherwise happily start a second concurrent
                // build, and there is exactly one `buildingApp` slot and one log
                // panel to hold it.
                // Launched through the store, not a local `Task {}`, so
                // something other than this pane can stop it: the pane is torn
                // down by any sidebar-section change, and a build that wedges
                // after the user clicks away used to be unstoppable short of
                // quitting the app. See `ConfigStore.launchBuild`.
                BuildButton(
                    title: "Build & Install",
                    state: Self.headerBuildState(
                        buildState, delivery: store.deliveryStates[app.name],
                        refreshPending: deliveryRefreshPending
                    )
                ) {
                    startBuild()
                }
                // Gated on the build slot only, not `isBusy`. A device check
                // has no Stop button, no cancellation handle and no timeout,
                // so a phone wedged in a bad USB state would leave
                // `checkingApp` set forever and disable Build & Install for
                // *every* app with no way to clear it short of quitting. The
                // check is short and read-mostly; letting a build start
                // alongside one is the lesser risk, and `beginDeviceCheck`
                // still refuses the reverse order.
                // Nor while this app's source IPA is being replaced: a build
                // started mid-get would read whichever file happened to sit at
                // the canonical name.
                // Nor while an update runs, for any app: the slot is one
                // (spec 4.5), and its tooltip says so (`Busy.updating`).
                // And while the bar waits for a pick, or the target has no
                // LiveContainer (spec §5b): the build could only fail. And
                // while the cache has said there's no IPA (B3).
                // Nor while this app is open with JIT (S6): the install
                // would close it. `startBuild` refuses it too.
                .disabled(store.buildingApp != nil || store.updatingApps != nil || appStore.isBusy(app.name)
                          || buildRefusal != nil || barTarget.blocksBuild || ipaWait != nil
                          || jitWait != nil)
                .help(buildButtonHelp)

                if store.buildingApp == app.name {
                    Button("Stop") { pendingCancel = app }
                        .controlSize(.small)
                        .help("Stop this build")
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
            // Satisfy this cluster before the name/bundle-id column beside it.
            // Without it SwiftUI splits the shortfall between the two, and the
            // half that lands here truncates the primary action to "B…" while
            // the bundle id above still has room to give. Priority rather than
            // `fixedSize()`: fixing the size makes this HStack rigid, which
            // makes the whole detail pane rigid — the pane's outer VStack takes
            // the header's width — and the pane then overflows its column
            // instead of the label overflowing the button.
            .layoutPriority(1)
        }
    }

    /// The header's second line: how this app is delivered, what it is, and
    /// which version is pinned.
    ///
    /// **The delivery mode is here because it had stopped being anywhere on
    /// this pane.** No single change removed it; three did, each defensible on
    /// its own:
    ///
    ///  1. The meta strip's first cell used to be the mode. It became delivery
    ///     *state*, justified — see `metaStrip` — by the build-target bar four
    ///     points above saying the same thing in a sentence.
    ///  2. That was true when `BuildTarget` had four cases. It has eight, and
    ///     only `.device` renders the mode. `.scanning` is the first second of
    ///     every launch and stays indefinitely after a cmd-tab mid-scan;
    ///     `.notDelivering` is every Dry run and every Skip install, and does
    ///     not print the mode even though it carries the resolved `.device`
    ///     answer inside it.
    ///  3. The sidebar chip's `"LC"` became `Marks.liveContainer`, with the
    ///     word hidden underneath for VoiceOver (`TagChip.content`).
    ///
    /// So for a LiveContainer app in seven of the bar's eight states, the word
    /// appeared nowhere on screen — only in the sidebar chip's tooltip, and in
    /// the Edit… sheet's picker. This line is drawn in every one of those
    /// states, because it is part of the header rather than of anything that
    /// depends on what is plugged in.
    ///
    /// `DeliveryMode.displayName` rather than a fourth spelling: it is the one
    /// the two delivery pickers show, and the one the bar's sentence ends with.
    ///
    /// **The mode leads and the bundle id sits in the middle**, which is the
    /// truncation order rather than a reading order. This `Text` is
    /// `.truncationMode(.middle)` — head and tail survive, the middle is what
    /// goes — and the bundle id is the token this row's own comment calls the
    /// cheapest thing to lose. Trailing the mode instead ("id · version ·
    /// mode") costs two tokens rather than one at the same width: the head
    /// keeps the start of the id and the tail keeps the mode, so the version
    /// disappears *and* the id is cut anyway.
    ///
    /// A static function taking the record, for the reason `deliveryStateValue`
    /// is one: a test can read what this line says without hosting the pane.
    static func identityLine(_ app: AppRecord) -> String {
        "\(app.delivery.displayName) · \(app.bundleId) · \(app.preferredVersion)"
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
            onChange: showSettings,
            developerModeOff: BuildTargetBar.developerModeNote(
                target: barTarget, devices: appDevices, pick: store.devicePick(for: app.name),
                needsDeveloperMode: app.needsDeveloperMode
            ),
            platform: app.platform,
            unreachable: BuildTargetBar.unreachableNote(
                target: barTarget, devices: appDevices, pick: store.devicePick(for: app.name)
            ),
            // Every device listed, not `appDevices`: the note is about the
            // ones Change leaves out.
            otherPlatformNote: BuildTargetBar.otherPlatformNote(
                target: barTarget, platform: app.platform, devices: devices.devices
            )
        )
    }

    /// Build & Install's press, and through `installOffered` the offered
    /// Install Update's (spec §11.1), which picks its device first. The
    /// store claims the slot synchronously and refuses a second launch, so a
    /// double-click cannot start two builds.
    ///
    /// Never while this app is open with JIT (S6, the release review's J3):
    /// the install would close it and end the session. Both buttons wait
    /// for it already; this refuses whatever press reaches here anyway (one
    /// that came before the pane redrew), and makes no pick.
    private func startBuild(picking offered: AppUpdateText.PaneLine.Offered? = nil) {
        guard jitWait == nil else { return }
        if let offered {
            store.pickDevice(offered.udid, for: app.name, name: deviceName(offered.udid) ?? offered.deviceName)
        }
        let options = runOptions
        store.launchBuild(
            appName: app.name,
            delivery: options.effectiveDelivery(for: app.delivery),
            // The pick was for this build: it goes when it ends.
            clearingDevicePick: options.usesDevicePick
        ) { await runBuild(options: options) }
    }

    /// The update line under the header (spec 4.2), or, with the switch off
    /// and nothing checked yet, Check for updates now (spec §11.4).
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
                onOpenSettings: showSettings
            ) {
                appUpdates.openConfirmation(apps: [app.name])
            }
            .padding(.horizontal, Metrics.paneGutter).padding(.bottom, Metrics.innerPadding)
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
            .padding(.horizontal, Metrics.paneGutter).padding(.bottom, Metrics.innerPadding)
        }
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
        return Self.offeredBlock(target, device: name)
    }

    /// `offeredInstallBlock`'s words: a device that isn't connected says so;
    /// anything else that stops a build says what the bar would.
    static func offeredBlock(_ target: BuildTarget, device: String?) -> String? {
        guard target.blocksBuild else { return nil }
        if case .overrideMissing = target {
            return "\(device ?? "That device") isn't connected. Connect it to install the update there."
        }
        return BuildTargetBar.explanation(for: target)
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
    /// answer. `appStore`: App Store gets run here, so Get latest is a way to
    /// one; where they don't (`MacSupport.unavailableLine`), it's disabled,
    /// and the wait doesn't name it.
    static func missingIPA(_ cached: CachedIPARecord?, appStore: Bool = true) -> String? {
        guard cached?.exists == false else { return nil }
        return appStore
            ? "Add a decrypted IPA first: drop one on Source IPA below, or use Get latest from App Store."
            : "Add a decrypted IPA first: drop one on Source IPA below."
    }

    /// `missingIPA` for this pane's app, on this Mac. An Apple TV app's page
    /// has no Get latest from App Store, so its wait doesn't name it.
    private var ipaWait: String? {
        Self.missingIPA(cachedIPA, appStore: mac.unavailableLine == nil && app.platform != .tvos)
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
                            appStore: Bool, platform: AppPlatform = .ios) -> String? {
        if action == .macBuild, platform == .tvos { return tvosNotOnMac }
        return (action == .macBuild ? refusal : nil) ?? missingIPA(cached, appStore: appStore)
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
            overrideName: store.devicePickName(for: app.name)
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
            try await settings.makeDefaultTV(udid)
        } catch {
            store.lastError = error.localizedDescription
            return
        }
        if store.devicePick(for: app.name) == udid { store.pickDevice(nil, for: app.name) }
        _ = try? await devices.load()
    }

    /// `popoverWait` for this pane's app, on this Mac: for an Apple TV app,
    /// without Get latest from App Store, as `ipaWait`.
    private func popoverWait(_ action: PopoverAction) -> String? {
        Self.popoverWait(action, refusal: buildRefusal, cached: cachedIPA,
                         appStore: mac.unavailableLine == nil && app.platform != .tvos,
                         platform: app.platform)
    }

    /// Why a build or an install of this app waits while it's open with
    /// JIT (S6), or nil: Build & Install, the update line, and `startBuild`.
    private var jitWait: String? {
        JITStore.buildWait(appName: app.shownName, running: jit?.isRunning(app: app.name) == true)
    }

    private var buildButtonHelp: String {
        jitWait ?? buildRefusal ?? store.busy?.explanation ?? ipaWait
            ?? (barTarget.blocksBuild ? BuildTargetBar.explanation(for: barTarget) : nil)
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
    /// can only fail. The way out is Edit…, whose picker stays live for it.
    private var buildRefusal: String? {
        Self.buildRefusal(delivery: app.delivery, account: store.account)
    }

    static func buildRefusal(delivery: DeliveryMode, account: AccountMode?) -> String? {
        account.isFree && delivery == .sideload ? PaidOnly.sideloadApp : nil
    }

    /// Pills and the options chevron freeze while a build runs, so the header
    /// never describes a build other than the one in flight — clearing a pill
    /// mid-build would otherwise make a running --dry-run look like a normal
    /// build to anyone glancing at the header.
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

    /// What the header's pills describe: the running build's options while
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
                .help("Show what the build would run and where it would send the "
                      + "IPA, without doing any of it")
            // Not "build and sign": a LiveContainer build signs nothing —
            // LiveContainer signs the app when it is imported.
            Toggle("Skip install", isOn: $buildOptions.skipInstall)
                .help("Build the IPA only — don't send it to the device")
            Toggle("Skip decryption check", isOn: $buildOptions.skipDecryptCheck)
                .help("Skip checking that the IPA is decrypted. Only if the check is "
                      + "wrong about an IPA you know is decrypted: adding tweaks to an "
                      + "encrypted app builds one that won't open on the device.")

            Divider().background(Palette.line)

            // The same pick the bar's Change menu sets, for the next Build &
            // Install (spec §5b).
            Picker("Device", selection: Binding(
                get: { store.devicePick(for: app.name) },
                set: { store.pickDevice($0, for: app.name, name: deviceName($0)) }
            )) {
                // Nothing picked: the default device, as the bar's
                // "· then back to the default device" says.
                Text(BuildTargetBar.noPickLabel).tag(String?.none)
                ForEach(appDevices) { device in
                    Text(device.name).tag(String?.some(device.udid))
                }
            }
            .pickerStyle(.menu)

            if devices.isLoading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(DevicesStore.scanningLine)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                }
            } else if let deviceError = devices.lastError {
                VStack(alignment: .leading, spacing: 4) {
                    Text(deviceError)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.danger)
                        .textSelection(.enabled)
                    refreshDevicesButton(title: "Retry")
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    // The refresh affordance has to exist here, not just in
                    // the error branch: "no devices" is the state you're in
                    // when you open the popover, notice the phone isn't
                    // plugged in, plug it in, and look again. The poll picks
                    // it up on its own within five seconds, but this button is
                    // what makes it not feel like waiting.
                    HStack(spacing: 8) {
                        Text(devices.devices.isEmpty
                             ? "No devices connected."
                             : "\(devices.devices.count) connected")
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.textDim)
                        Spacer(minLength: 0)
                        refreshDevicesButton(title: "Refresh")
                    }
                    // A phone usbmux enumerated but couldn't describe is
                    // missing from the picker above with no other trace: the
                    // scan exits 0, so `lastError` is nil and the branch above
                    // reads "No devices connected" about a plugged-in phone.
                    // The Devices tab carries the detail; this says enough to
                    // stop the user hunting for a cable.
                    //
                    // **The same words the build-target bar uses**, which is
                    // one gesture away on this same pane: "N connected phones
                    // couldn't be read." The two said the same thing in two
                    // vocabularies — this line's own, and the bar's — and they
                    // are read seconds apart. Same `pluralized` helper too,
                    // which is what the hand-written singular branch here was.
                    //
                    // **"more" is the one word that stays, and it carries the
                    // difference in what is being counted.** The bar reaches
                    // its sentence only with `devices` empty, so its N is the
                    // whole bench; this line sits under a count of the phones
                    // that *did* answer, so its N is additive to that. Dropping
                    // "more" would put "2 connected phones couldn't be read"
                    // directly under "3 connected" with nothing saying whether
                    // three is the total or the readable ones.
                    if !devices.deviceErrors.isEmpty {
                        Text("\(pluralized(devices.deviceErrors.count, "more connected device")) "
                             + "couldn't be read — see Devices.")
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.warn)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Reset") {
                    buildOptions = BuildOptions()
                    store.pickDevice(nil, for: app.name)
                }
                .controlSize(.small)
                .disabled(runOptions.isDefault)
            }

            Divider().background(Palette.line)

            // Below everything above and behind a rule of its own, because it
            // is not one of them. The options above *modify* the build the
            // header's primary action starts; this **is** an action, and the
            // artifact it produces is one only this Mac can run — the tweak's
            // dylib is retargeted at a bundled stub Preferences.framework that
            // iOS has for real.
            //
            // The two shapes it is deliberately not:
            //
            //  - a fourth control on the header row. See `head`'s own comment,
            //    "Two sizes on this row, and only two", and the width it
            //    records: the extra control pushes the cluster past the pane
            //    at 1000pt and truncates "Edit…" to "E…".
            //  - a fifth checkbox up there. A checkbox is a modifier the user
            //    can leave ticked, and the next Build & Install would then
            //    quietly build for the wrong machine — with `--skip-install`
            //    implied, so nothing would reach the phone and nothing would
            //    say why. `startMacBuild` sets the flag on a copy for one
            //    launch, which is what keeps that impossible.
            //
            // When PlayCover isn't installed, the section says so above the
            // button and offers Get PlayCover (`MacBuildSection`).
            MacBuildSection(
                playCover: playCover,
                // The same gate as Build & Install, and for the same
                // reason: there is one build slot. Not `isBuilding`, which
                // is this pane's own state and says nothing about a build
                // running for another app. Also not while this app's
                // source IPA is being replaced, as Build & Install.
                isBuildDisabled: store.buildingApp != nil || appStore.isBusy(app.name)
                    || popoverWait(.macBuild) != nil,
                // A Mac build of a sideload app is refused too: the
                // refusal is the build's first step, whatever its target.
                // And it waits for an IPA, as Build & Install does (B3).
                buildHelp: popoverWait(.macBuild) ?? Self.macBuildHelp,
                onBuild: { startMacBuild() }
            )

            // Open with JIT for an app with no reason yet to think it can
            // use JIT here (Decided 2: the universal protocol alone is here
            // until its phone test passes). Export IPA… isn't here: it's on
            // the IPA line under Source IPA, beside Save IPA….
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

    /// Build for this Mac's tooltip: what it does, and what to expect of any
    /// app under PlayCover (spec 5d item 4).
    static let macBuildHelp = "Build with the stub framework PlayCover needs, then hand it to "
        + "PlayCover to install here. Nothing is sent to the device, and the artifact is not "
        + "one an iPhone or iPad can use. " + PlayCover.expectations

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
    /// keeps the header's pills honest: they iterate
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

    static let exportLabel = "Export IPA…"
    static let exportBlurb = "The IPA with its tweaks injected, unsigned, for an on-device "
        + "signer or TrollStore. For your own devices."
    static let exportHelp = "Build as far as injecting the tweaks, then save the IPA, "
        + "unsigned. Nothing is signed or sent to a device."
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
        return "Build as far as injecting the tweaks, then save the IPA \(signing), as this app's "
            + "export options ask. No certificate is used and nothing is sent to a device."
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

    /// The next step, which is the person's: Graft can't see the import. Said
    /// on the pane, since the CLI's own reminder goes to stderr and the
    /// button only says "Done"; VoiceOver hears it from the store as the
    /// build ends (`BuildNotifier.announcement`).
    static func sentLine(device: String?, app: String) -> String {
        "Sent to LiveContainer on \(device ?? "your iPhone or iPad"). Open LiveContainer and import "
            + "\(app) to finish."
    }

    static func sentFileLine(_ filename: String) -> String {
        "It's \(filename) in LiveContainer's Documents."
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

    /// Re-run the full scan directly, the same call the sidebar's own retry
    /// makes on `devices` — there is no "already fetched" guard to clear any
    /// more, because there is no per-popover fetch: the store this reads is
    /// kept current by `ContentView`'s poll regardless of whether this popover
    /// has ever been opened.
    ///
    /// `lastError` is still cleared before the round-trip, not after: `load()`
    /// itself never touches it on a success, only this call site does, and
    /// left standing a stale message from the *previous* attempt would outlive
    /// a Retry that actually worked — the error branch has priority over the
    /// "N connected" branch below, so the popover would keep reporting a
    /// failure the scan had already recovered from.
    private func refreshDevicesButton(title: String) -> some View {
        Button(title) {
            devices.lastError = nil
            Task {
                do {
                    _ = try await devices.load()
                } catch {
                    devices.lastError = error.localizedDescription
                }
            }
        }
        .controlSize(.small)
        .help("Re-scan for connected devices")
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
        }
    }

    /// Four facts about this app, one glance wide.
    ///
    /// The first cell used to be the delivery *mode* — the `livecontainer` /
    /// `sideload` token out of config.yaml. Delivery *state* — what the sidebar
    /// dot and the amber card below are about — had no cell at all, and it is
    /// the fact that changes between visits, so it took the slot.
    ///
    /// **The reason given for evicting the mode has since stopped being true,
    /// and this doc kept asserting it.** It read: `buildTargetBar`, four points
    /// above this strip, now says the same thing in a sentence with the phone's
    /// name in it (then "Installs to iPhone 15 Pro via LiveContainer"), so the cell
    /// was repeating a neighbour. That held while `BuildTarget` had four cases.
    /// It has eight, and only `.device` names the mode — so on any launch
    /// before the first scan lands, and on every build with Dry run or Skip
    /// install ticked, the sentence above says nothing about how this app is
    /// delivered.
    ///
    /// The cell is still delivery state, and the mode is now on the header's
    /// identity line, which is drawn in every bar state — see `identityLine`.
    /// A fifth cell was the other option and is worse: these four are
    /// `frame(maxWidth: .infinity)` and split the row evenly, so a fifth
    /// narrows all of them, and the narrowest cell is already what
    /// `test_the_longest_meta_label_does_not_wrap_at_the_narrowest_cell` pins.
    private var metaStrip: some View {
        HStack(spacing: Metrics.controlGap) {
            MetaCell(
                label: Self.deliveryStateLabel,
                value: Self.deliveryStateValue(store.deliveryStates[app.name])
            )
            MetaCell(label: "Tweaks", value: "\(app.tweaks.count)")
            MetaCell(label: "Profile", value: Self.profileValue(app, account: store.account))
            MetaCell(label: "Last build", value: Self.lastBuildSummary(lastBuild))
        }
    }

    /// The Profile cell's value. A free Apple ID has no provisioning profile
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

    /// What the header's button shows. A finished build reads "Done" only
    /// while the device has what it sent: once an edit makes the delivery
    /// stale, pressing the button builds again, so it says Build & Install.
    /// While the refresh after a build is pending, the record is the one from
    /// before the build, so it doesn't count. Display only: `buildState`
    /// itself, which gates the build slot and the log, is unchanged.
    static func headerBuildState(
        _ state: BuildState, delivery: DeliveryStateRecord?, refreshPending: Bool
    ) -> BuildState {
        if state == .ok, !refreshPending, delivery?.kind == .stale { return .idle }
        return state
    }

    /// The delivery-state cell's value.
    ///
    /// **This is "delivered *anywhere*", not "delivered to the phone the bar
    /// above names."** `ConfigStore.deliveryStates` is `--list`'s unscoped
    /// answer: the CLI compares an inputs digest against its own record of the
    /// last push, and that record names no device. So this cell can read "up to
    /// date" for an app that has never been near the phone in the sentence four
    /// points above it, and that is correct rather than a bug to fix here. The
    /// per-device answer exists — `DeviceDeliveryStore`, scoped by udid — and
    /// belongs to the device pane, which is forbidden from reading this map at
    /// all (`DeviceDeliveryStoreTests` source-scans `Views/Devices/` for the
    /// identifier). The scan does not cover `Views/Apps/`, deliberately: the
    /// unscoped map is the *right* one here, where nothing on screen claims a
    /// phone.
    ///
    /// A static function taking the record rather than a computed property
    /// reading the store, for the same reason `DeviceStatStrip`'s cell values
    /// are: a test can then pin what the cell says without hosting a view, and
    /// a cell quietly reduced to a dash fails something.
    ///
    /// Absent is the em dash the device pane's stat strip uses for a reading it
    /// doesn't have — not "unknown", which is a state the CLI actually reports
    /// and which this cell spells out. Absent means the CLI said nothing at
    /// all; `deliveryState` below words that case in full.
    static func deliveryStateValue(_ state: DeliveryStateRecord?) -> String {
        state?.kind.stateLabel ?? "—"
    }

    /// The delivery-state cell's label: whether the device has this app's
    /// latest build, in words a new user reads without knowing what a
    /// "delivery" is (2.3.2).
    static let deliveryStateLabel = "On device"

    /// The Last build cell's value. Static for `deliveryStateValue`'s reason:
    /// a test pins what the tile says without hosting the pane.
    static func lastBuildSummary(_ lastBuild: BuildRecord?, now: Date = .now) -> String {
        guard let lb = lastBuild else { return "—" }
        // Stopped at the person's step (D1): what it needs, not "failed",
        // beside the card that says it.
        if !lb.success, BuildNextStep(kind: lb.nextStep, said: lb.error) != nil { return Self.needsDeveloperMode }
        let date = lb.date ?? .distantPast
        let rel = DateHelpers.relativeToNow(date, now: now)
        return lb.success ? rel : "failed \(rel)"
    }

    /// The Last build cell for a build that stopped for Developer Mode.
    static let needsDeveloperMode = "needs Developer Mode"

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
                    Text(record.summary)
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

    /// Which failure card the pane shows. Static and pure, for
    /// `deliveryStateValue`'s reason: a test pins it without hosting the pane.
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
    /// review). Static and pure, for `deliveryStateValue`'s reason: a test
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

    /// What the last build left for the person to do (D1): Developer Mode is
    /// off on the device, and the build has made its switch appear. A step,
    /// not a failure: no red dot, no amber text, no "failed" and no Copy
    /// error, which the failure card above has. The CLI's own words, then
    /// what to press after. It goes when the next build or update of the app
    /// starts (`nextStep`'s `running`, and `ConfigStore.beginUpdate`).
    @ViewBuilder
    private var nextStepCard: some View {
        if let step = nextStep {
            HStack(alignment: .top, spacing: 10) {
                Symbols.advisory.image(size: 14)
                    .foregroundStyle(Palette.accent)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(step.title)
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(Palette.text)
                    ForEach(step.lines, id: \.self) { line in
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

    /// A LiveContainer build's next step, which only the person can take on
    /// the device. A card, like the export's, because it says how the last
    /// run ended; it goes when the next one starts.
    @ViewBuilder
    private var liveContainerSentCard: some View {
        if let sent = sentToLiveContainer {
            HStack(alignment: .top, spacing: 10) {
                Symbols.ok.image(size: 14)
                    .foregroundStyle(Palette.success)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.sentLine(device: sentDeviceName(sent), app: app.shownName))
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if let filename = sent.filename {
                        Text(Self.sentFileLine(filename))
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.textDim)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(Metrics.cardPadding)
            .cardStyle()
        }
    }

    /// What we believe about the phone, and the one control that can test it.
    ///
    /// The state line and the Check-device button have to share a section
    /// because they answer the same question from two sources, and because of
    /// where each is needed: the amber card below renders only when the state
    /// `needsAttention`, so a button living inside it would be missing in
    /// precisely the case the check exists for — a confident "Up to date with
    /// the last delivery" that the device would contradict.
    ///
    /// Titled, like Source IPA and Tweaks, rather than a bare card: this now
    /// holds an action, and every other action in the pane sits under a
    /// section title beside it.
    private var deliverySection: some View {
        VStack(alignment: .leading, spacing: Metrics.titleGap) {
            HStack {
                SectionTitle(text: "Delivery")
                Spacer()
                checkDeviceButton
            }
            deliveryState
            deviceCheckNote
        }
    }

    /// Whether a build right now would ship something other than what was last
    /// delivered. Same card vocabulary as the failure above it, for the same
    /// reason: this is a record read back out of the delivery log rather than
    /// anything that happened in this session, so there is no X on it — the
    /// next refresh decides it again from scratch.
    ///
    /// Both lines are the CLI's own words, deliberately not paraphrased. Even
    /// after a device check they are the CLI's: `--reconcile` re-reports the
    /// state through the same `delivery-state` event, so a demote arrives here
    /// already phrased ("Our record says delivered; the file is not on the
    /// device"), and this view never has to describe a phone it cannot see.
    ///
    /// A wide card rather than a third line in `head`: a stale app's reasons
    /// run past a hundred characters ("Changed since the last delivery. …
    /// rebuilt since delivery; app version changed: 21.16.2 → 21.17.1"), and
    /// in the header's leading VStack that text competes for width with the
    /// Build & Install cluster. Here it has the pane. This is the first thing
    /// under `metaStrip`, so it is on screen without scrolling either way.
    ///
    /// The quiet branch is new, and is not a badge: `DeliveryKind.needsAttention`
    /// is still false for `current` and `unknown`, so the sidebar stays as
    /// silent about them as it was. One dim line in the pane the user has
    /// deliberately opened is what gives the button above it something to
    /// refer to — a bare "Check device" over nothing says neither what is
    /// being checked nor against what.
    @ViewBuilder
    private var deliveryState: some View {
        let state = store.deliveryStates[app.name]
        if let state, state.kind.needsAttention {
            HStack(alignment: .top, spacing: 10) {
                Circle().fill(Palette.warn).frame(width: 9, height: 9).padding(.top, 5)
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.summary)
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if let reasons = state.reasonLine {
                        Text(reasons)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.warn)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(Metrics.cardPadding)
            .cardStyle()
        } else {
            // Absent means the CLI said nothing about this app — an older CLI,
            // or a state it declined to compute. Deliberately not defaulted to
            // a made-up state: see `ConfigStore.deliveryStates`. The sentence
            // is shared with the device pane's rows, which say the same thing
            // about the same absence — see `DeliveryStateRecord.noneReported`.
            //
            // No padding of its own. It used to carry `.horizontal, 10`, which
            // put it 11pt to the right of every other element in this pane —
            // including the amber *card* branch above, which says the same kind
            // of thing about the same app. The line moved sideways depending on
            // what the delivery state happened to be.
            Text(state?.summary ?? DeliveryStateRecord.noneReported)
                .font(AppFont.body)
                .foregroundStyle(Palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Ask the phone whether the last delivery is still there.
    ///
    /// Disabled for a sideload rather than hidden, so the explanation has
    /// somewhere to live: the check is a permanent skip there, not an
    /// oversight, and a user who cannot see the control cannot find out why.
    private var checkDeviceButton: some View {
        Button {
            Task { await checkDevice() }
        } label: {
            if store.checkingApp == app.name {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking…")
                }
            } else {
                Symbols.device.label("Check device")
            }
        }
        .controlSize(.small)
        .disabled(app.delivery != .livecontainer || store.busy != nil)
        .help(checkDeviceHelp)
    }

    private var checkDeviceHelp: String {
        if app.delivery != .livecontainer {
            return "Only LiveContainer apps can be checked. A sideload is installed "
                + "under a bundle id cyan rewrites at build time and nothing records, "
                + "so there is nothing on the device to look for."
        }
        if let busy = store.busy { return busy.explanation }
        return "Look on the connected device for the file this app last delivered"
    }

    /// What the last check had to say, beyond whatever it changed above.
    ///
    /// The all-clear is worded as weakly as it is on purpose. `--reconcile`
    /// demotes only on evidence, and it returns without a word in three cases:
    /// a delivery row written before the feature (no container or filename to
    /// look for), a row pushed to a *different* phone than the one attached,
    /// and the sideload arm it skips outright. In all three nothing on the
    /// device was consulted, and the run still ends clean — so "the file is
    /// there" or "the device confirms this" would be false exactly when the
    /// user most needs it not to be. "The record still stands" claims only
    /// what this side actually knows: the check raised no objection. A check
    /// that did ask a device names it (`reconcile-checked`), and says so when
    /// the file was gone (2.3.1 §3.5, `ReconcileOutcome.cleanLine`).
    @ViewBuilder
    private var deviceCheckNote: some View {
        // While the check waits on the phone, what it is waiting for, in the
        // color of information: "tap Trust" is an instruction, not a fault.
        if store.checkingApp == app.name, let live = store.deviceCheckStatus {
            Text(live)
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.textDim)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            deviceCheckResult
        }
    }

    @ViewBuilder
    private var deviceCheckResult: some View {
        switch deviceCheck {
        case .none:
            EmptyView()
        case let .some(.clean(line)):
            Text(line)
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.textDim)
        case let .some(.warned(lines)):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.warn)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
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

    /// Replace IPA… (2.6): an Apple TV app's way to a newer version.
    static let replaceIPALabel = "Replace IPA…"
    static let tvosSourceNote = "Apple TV apps come from a decrypted IPA, not the App Store. "
        + "Drop a newer one above, or choose it, and Graft builds it again."

    /// Whether staging an IPA on this pane builds the app again: an Apple TV
    /// app's Replace IPA… and drop do (spec §2.5), since its newer version
    /// comes no other way. An iPhone app's drop stages only.
    static func rebuildsAfterReplace(_ platform: AppPlatform) -> Bool { platform == .tvos }

    private func chooseReplacementIPA() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .data]
        panel.message = "Choose a newer decrypted IPA of \(app.shownName)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        stageIPA(url)
    }

    /// Stage `url` for this app; for an Apple TV app, then Build & Install.
    private func stageIPA(_ url: URL) {
        var then: (@MainActor () -> Void)?
        if Self.rebuildsAfterReplace(app.platform) { then = { startBuild() } }
        appStore.startProvide(app: app.name, fileURL: url, config: store, then: then)
    }

    @ViewBuilder
    private var ipaSection: some View {
        VStack(alignment: .leading, spacing: Metrics.titleGap) {
            SectionTitle(text: "Source IPA")
            // Drops and gets both run on `appStore`, keyed by app, rather than
            // in this view: the view is reused across sidebar clicks and a get
            // takes minutes, so an outcome held here landed on whichever app was
            // open when it finished. Read for `app.name`, they cannot. One slot
            // per app, too — a drop and a get stage the same cache file, so the
            // drop zone reads busy while a get runs and the other way round.
            IPADropZone(
                title: "",
                cached: cachedIPA,
                isWorking: appStore.isBusy(app.name),
                onPick: { url in stageIPA(url) },
                workingLabel: appStore.stages[app.name]?.label,
                // On the "IPA:" line, for the file builds would use, and only
                // from a CLI that can save it (`SaveIPA.offers`).
                onSave: SaveIPA.offers(cachedIPA) ? { saveIPA() } : nil,
                isSaving: savingIPA == app.name,
                // A get or a drop is about to replace the file, or a save
                // is under way (`SaveIPA.isDisabled`).
                saveDisabled: SaveIPA.isDisabled(
                    appBusy: appStore.isBusy(app.name), saving: saveIPAPending
                ),
                // Left of Save IPA…, for a staged file. It's an action, not
                // an option: a toggle left on would turn the next Build &
                // Install into a file on disk. It waits for the build slot,
                // as Build for this Mac does (there is one), for a get or a
                // drop replacing the file, and for an IPA (B3). Not gated on
                // `buildRefusal`: an export uses no certificate (fakesigning
                // and an ad hoc signature need none), so a sideload app on a
                // free Apple ID can still have one.
                onExport: cachedIPA?.exists == true ? { chooseExportDestination() } : nil,
                exportDisabled: store.buildingApp != nil || appStore.isBusy(app.name)
                    || popoverWait(.export) != nil,
                exportHelp: popoverWait(.export) ?? Self.exportHelp(
                    // The CLI never fakesigns an Apple TV app's export.
                    fakesigned: app.exportFakesign && app.platform != .tvos,
                    withEntitlements: !app.exportEntitlements.isEmpty
                )
            )
            saveIPALines
            if app.platform == .tvos {
                // An Apple TV app (2.6): no App Store row. Its newer version
                // comes as a decrypted IPA, dropped above or chosen here; the
                // CLI checks it's the same bundle id and platform.
                HStack(spacing: Metrics.controlGap) {
                    Button(Self.replaceIPALabel, action: chooseReplacementIPA)
                        .disabled(appStore.isBusy(app.name) || store.buildingApp == app.name)
                    Text(Self.tvosSourceNote)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
            AppStoreSourceRow(
                version: appStore.versions[app.name],
                isGetting: appStore.isGetting(app.name),
                stage: appStore.stages[app.name],
                isBlocked: appStore.activity[app.name] == .providing
                    || store.buildingApp == app.name || store.isUpdating(app.name),
                onGet: { appStore.startGet(app: app.name) },
                onStop: { appStore.stopGet(app: app.name) },
                onRefresh: {
                    Task {
                        await appStore.checkVersion(
                            app: app.name, context: versionContext, force: true
                        )
                    }
                },
                onGetAgain: { appStore.startGet(app: app.name, again: true) },
                license: appStore.licenseNeeded[app.name],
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
                onOlderVersions: { showingOlderVersions = true },
                setUpReason: appStore.setUpReason,
                onOpenSettings: showSettings
            )
            }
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
                ErrorBanner(message: failed, onDismiss: { appStore.dismissError(app: app.name) })
                if appStore.unverifiedRetry[app.name] != nil {
                    Button(UnverifiedDecrypt.offerButton) { confirmingUnverified = app.name }
                        .controlSize(.small)
                        .disabled(appStore.isBusy(app.name) || store.buildingApp == app.name)
                }
            }
        }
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

    /// Under the IPA line: how Export IPA… and Save IPA… differ, while both
    /// are on it, then how the last save on this page ended ("Saved …" with
    /// Show in Finder, or why it didn't). An export's outcome is its own
    /// card (`exportedCard`).
    @ViewBuilder
    private var saveIPALines: some View {
        if SaveIPA.offers(cachedIPA) {
            Text(SaveIPA.differs)
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.textDim)
                .fixedSize(horizontal: false, vertical: true)
        }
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
        return busy ? "Wait for the get, drop or build running for this app to finish." : nil
    }

    /// One row of the attached list: the filename `config.yaml` carries, and
    /// whatever the library knows about the file it names.
    ///
    /// `record` is nil in two different situations that render identically and
    /// are both correct: a .deb the CLI could not parse (a truncated download,
    /// a renamed zip), and the second or so before the library load below
    /// lands. Neither is an error state — the filename is what this list showed
    /// for its whole life, and it is still the identity `config.yaml`, the
    /// build log and the CLI all use.
    struct AttachedTweak: Identifiable {
        let filename: String
        let record: TweakRecord?
        /// Whether another row on this pane renders the same headline. Decided
        /// by the join, because it is a property of the *list* and no row can
        /// see the others; see `filenameLine`.
        let sharesHeadline: Bool

        var id: String { filename }

        /// The headline: the tweak's own name where the library has one.
        var displayName: String { record?.displayName ?? filename }

        /// `1.2.3 · Tweaks · someone`, or nil when there is nothing to say.
        var detailLine: String? { record?.detailLine }

        /// Whether the headline above is a filename rather than a name, which
        /// is what decides the face it is set in. A filename in the body face
        /// reads as a badly chosen name; in mono it reads as what it is.
        ///
        /// **This pane is deliberately the only list that does this**, and it
        /// is worth saying so because the divergence is one click wide:
        /// `AttachTweaksSheet` and `TweaksView` both set `displayName` in
        /// `AppFont.bodyMedium` unconditionally, fallback included, so the same
        /// unparseable .deb renders in two faces depending on where you look at
        /// it. Those two lists carry a separate mono filename line under every
        /// row, so their fallback is already legible as a filename from the line
        /// below it; this pane moved the filename off the row (see
        /// `filenameLine`), so the face is the only thing left to say it. The
        /// alternative — a permanent third line here, matching them — is the
        /// arrangement this change was made to get rid of.
        var isUnnamed: Bool { record?.name == nil }

        /// The filename, on screen, for the rows that need it there.
        ///
        /// Normally it is not: it lives in the detach button's `.help`, and for
        /// a named row that is enough, because the headline and version already
        /// identify the tweak and the filename is only wanted when matching this
        /// pane against config.yaml or a build log.
        ///
        /// It stops being enough the moment two attached rows share a headline,
        /// which is not hypothetical — this library carries
        /// `com.example.btweak` at `1.1.8` and `1.1.8-jailed`, and an
        /// app can have both attached. Then the pane shows two identical rows
        /// with two identical-looking ⊖ buttons, and the only thing telling
        /// them apart is a tooltip you have to hover to read, in front of a
        /// control that removes something. The version in `detailLine` does not
        /// always separate them either — same package, same version, different
        /// build.
        ///
        /// Suppressed for an unnamed row, where the headline *is* the filename
        /// and this would print it twice.
        var filenameLine: String? {
            guard sharesHeadline, !isUnnamed else { return nil }
            return filename
        }
    }

    /// Join the app's attached filenames against the tweak library.
    ///
    /// The app's list is the side that is iterated, and that is the whole
    /// design: `config.yaml` decides which rows exist, and the library is a
    /// directory that may hold fifty other .debs — every one of them a row this
    /// app must not grow. A filename with no matching record keeps its row and
    /// falls back to itself rather than disappearing; a library that failed to
    /// load, or a .deb whose control stanza the CLI could not read, must not be
    /// able to make an attached tweak vanish from the app it is attached to.
    ///
    /// A static function taking both lists rather than a computed property
    /// reading `app` and the store, for the same reason `deliveryStateValue`
    /// is one: the join is the part with a rule in it, and this way a test can
    /// pin all three of its answers without hosting a view.
    static func attachedTweaks(
        _ filenames: [String], from library: [TweakRecord]
    ) -> [AttachedTweak] {
        // Indexed rather than searched per row. A `first(where:)` per filename
        // is an n×m scan across a library that grows without bound — it is the
        // whole tweaks directory, not this app's share of it — and this runs on
        // every evaluation of the pane's body, which a build streams dozens of.
        //
        // `uniquingKeysWith` because a duplicate filename is not this view's
        // problem to report: the library is a directory listing, so two records
        // under one name would already be a CLI defect, and crashing the pane
        // — which the `uniqueKeysWithValues` initializer does — is a worse
        // answer than showing the first.
        let byFilename = Dictionary(
            library.map { ($0.filename, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let rows = filenames.map {
            AttachedTweak(filename: $0, record: byFilename[$0], sharesHeadline: false)
        }
        // A second pass over the *rows*, not the library: whether a headline
        // identifies a row is a question about the other rows on this pane, and
        // two builds of one tweak sitting in the library is not a problem until
        // an app attaches both. Iterating twice is free at this size — this list
        // is one app's attached tweaks, not the directory — and reuses
        // `displayName` rather than restating the fallback rule beside it.
        let headlines = Dictionary(rows.map { ($0.displayName, 1) }, uniquingKeysWith: +)
        return rows.map {
            AttachedTweak(
                filename: $0.filename, record: $0.record,
                sharesHeadline: headlines[$0.displayName, default: 0] > 1
            )
        }
    }

    private var tweaksSection: some View {
        VStack(alignment: .leading, spacing: Metrics.titleGap) {
            HStack {
                SectionTitle(text: "Tweaks — \(app.tweaks.count) attached")
                Spacer()
                Button {
                    showingAttachSheet = true
                } label: {
                    Symbols.add.label("Attach…")
                }
                .controlSize(.small)
                .disabled(Self.attachRefusal(app.platform) != nil)
                .help(Self.attachRefusal(app.platform) ?? "Attach tweaks from your tweak library")
            }
            if let refusal = Self.attachRefusal(app.platform), app.tweaks.isEmpty {
                Text(refusal)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
            } else if app.tweaks.isEmpty {
                Text("No tweaks attached. Click Attach… to pick from your tweak library.")
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
            } else {
                VStack(spacing: 4) {
                    ForEach(Self.attachedTweaks(app.tweaks, from: tweaksStore.tweaks)) { tweak in
                        HStack(spacing: 10) {
                            // The row's left column was `Text("::")` — two
                            // colons standing in for a mark, in a pane whose
                            // every other list already draws the thing it is
                            // listing. It is the app's tweak glyph now, the
                            // same one the sidebar's Tweaks row uses, so a
                            // tweak looks like a tweak in both places.
                            //
                            // 14pt, which is what the `::` it replaces was set
                            // at and one step up from the first thing tried
                            // here. At 12 in `textDim` the glyph was the
                            // faintest mark on a row whose *identity* it
                            // carries — quieter than the 11pt mono detail line
                            // under the name — and screenshotting it beside
                            // the 13pt semibold headline is the only way that
                            // shows.
                            Symbols.tweak.image(size: 14)
                                .foregroundStyle(Palette.textDim)
                            VStack(alignment: .leading, spacing: 2) {
                                // What the row used to be was
                                // `com.example.sometweak_1.7.20_iphoneos-arm64.deb` — a
                                // string in which the only part the user
                                // chose is the one they can't read. The name
                                // and version come out of the .deb's own
                                // control stanza, which the CLI already sends
                                // and the Attach sheet already renders; this
                                // list is where they were still missing.
                                Text(tweak.displayName)
                                    .font(tweak.isUnnamed ? AppFont.mono : AppFont.bodyMedium)
                                    .foregroundStyle(Palette.text)
                                    // Both lines are pinned to one, and that
                                    // is load-bearing rather than tidy: these
                                    // rows sit inside the pane's `ScrollView`,
                                    // which absorbs their height and passes
                                    // their *width* demand straight out to the
                                    // window. A name or an author is whatever
                                    // the packager typed, and an unwrapped one
                                    // takes the pane past its own minimum
                                    // width — measured at 1590–1651pt in a
                                    // 900pt window when the pane's other
                                    // unbounded strings were checked. What
                                    // gets clipped is the right-hand edge:
                                    // this row's own detach control.
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                if let detail = tweak.detailLine {
                                    Text(detail)
                                        .font(AppFont.monoSmall)
                                        .foregroundStyle(Palette.textMuted)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                // Only for a row two of these headlines cannot
                                // tell apart — see `AttachedTweak.filenameLine`.
                                // Truncated from the middle, like the sheet's
                                // filename line: what distinguishes two builds
                                // of one tweak is the version in the middle of
                                // the name, not either end.
                                //
                                // This row draws two marks, one per line, and
                                // that is deliberate rather than a leak. The
                                // bullet above is `Symbols.tweak` because the
                                // row *is* a tweak — the same accessor the
                                // sidebar's Tweaks destination uses, and that
                                // pairing is an invariant its doc comment
                                // states. This line is not the tweak: it is the
                                // `.deb` the tweak arrived in, shown only when
                                // two headlines cannot be told apart, which is
                                // precisely a question about *files*. A tweak
                                // ships inside a `.deb`, so the two nouns share
                                // a row honestly.
                                if let filename = tweak.filenameLine {
                                    HStack(spacing: 5) {
                                        Marks.debPackage.image(size: 11)
                                        Text(filename)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    .font(AppFont.monoSmall)
                                    .foregroundStyle(Palette.textDim)
                                }
                            }
                            Spacer()
                            Button {
                                Task { await detachTweak(tweak.filename) }
                            } label: {
                                Symbols.detach.image(size: 14)
                                    .foregroundStyle(Palette.textDim)
                            }
                            .buttonStyle(.plain)
                            // Names the file, not the tweak, and deliberately:
                            // for a named row this tooltip is where the
                            // filename went, and it is what the user needs to
                            // match this pane against config.yaml or a build
                            // log. It is *not* asked to carry the case where
                            // two rows are otherwise identical — a tooltip you
                            // have to hover to read is a poor last defense in
                            // front of a destructive control, so that row puts
                            // its filename on screen instead
                            // (`AttachedTweak.filenameLine`).
                            .help("Detach \(tweak.filename)")
                            .accessibilityLabel("Detach \(tweak.displayName)")
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Palette.surface.opacity(0.5))
                        .clipShape(RoundedRectangle(cornerRadius: Metrics.radius))
                    }
                }
            }
            if let tweakError {
                ErrorBanner(message: tweakError, onDismiss: { self.tweakError = nil })
            }
        }
        .sheet(isPresented: $showingAttachSheet) {
            AttachTweaksSheet(store: store, app: app, tweaksStore: tweaksStore)
        }
    }

    private var logSection: some View {
        VStack(alignment: .leading, spacing: Metrics.titleGap) {
            SectionTitle(text: "Last build log")
            BuildLogPanel(lines: logLines, emptyMessage: Self.emptyLogMessage(lastBuild: lastBuild))
                .frame(minHeight: 160)
        }
    }

    /// What the log panel says before this session has built the app.
    ///
    /// The panel holds only this session's output, so "No build yet" was true
    /// of the panel and false of the app whenever the CLI had a build on
    /// record — the tile beside it said "21h ago". Which sentence is right
    /// depends on that record: a build run from Terminal without `--json`
    /// saved no log (`log_path` null), and one that did save a log can be
    /// replayed from Builds.
    static func emptyLogMessage(lastBuild: BuildRecord?) -> String {
        guard let lastBuild else { return "No build yet for this app." }
        guard lastBuild.logPath != nil else {
            return "The last build ran from Terminal, so its log wasn't saved. "
                + "Builds started here keep theirs."
        }
        return "Nothing built since Graft opened. The last build's log is in Builds."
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
        // A LiveContainer build's next step, only once it finished cleanly.
        if options.exportPath == nil, logOwner == owner,
           let sent = events.flatMap(Self.liveContainerSent(in:)) {
            // On the pane only: VoiceOver has already heard the build end,
            // and its next step, from the store (`ConfigStore.notify`).
            sentToLiveContainer = sent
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
        sentToLiveContainer = nil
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
    /// rebuilds for nothing; the retry is that row's own Install to Mac,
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
                    + "hand over. Check the Builds pane.")]
            case let .ended(install, app):
                return install.endingLines(app: app, retry: .buildsRow)
            case let .refused(filename, complaint):
                return [
                    LogLine(kind: .warn, text: "  ✗ \(complaint)"),
                    // Names the file, because the sentence's whole job is to
                    // stop a rebuild: the artifact this run made is still
                    // there, and the row that holds it is where the retry is.
                    LogLine(kind: .warn, text:
                        "The build is fine and \(filename) is kept — Install to Mac "
                        + "on its row in Builds is the retry."),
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
