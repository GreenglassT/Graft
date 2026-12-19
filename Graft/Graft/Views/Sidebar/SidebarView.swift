import SwiftUI

/// The app's one navigation column: every connected phone, every app, then
/// every section.
///
/// The apps used to live in a second column of their own, which cost a nested
/// `NavigationSplitView` — see `SidebarItem` for what that nesting did to the
/// window on every launch. Merging them here is what let that second split view
/// go away, and it is also the better shape for the content: this window has
/// one pane worth reading (the app detail) and a handful of destinations, so
/// spending two columns getting to the first was two columns of chrome.
///
/// Everything the apps column owned came with it — the add button, the remove
/// and stop-build confirmations, and the section's one error alert — because
/// all four are about the list, and the list is here now.
///
/// **The phones are at the top, above the apps.** They are the one part of this
/// column that is *live* — rows appear and disappear as hardware is plugged in
/// and unplugged, driven by `ContentView`'s five-second poll — and they are
/// what replaced a Devices section that used to sit at the bottom beside
/// Settings. A phone is a place now, not a screen listing places, so it belongs
/// where the other places are and above the things that get delivered to it.
struct SidebarView: View {
    /// Under "No devices connected": what to do (2.4).
    static let noDevicesNext = "Connect an iPhone or iPad."
    /// What the staged IPAs are called: the sidebar row, the page's title and
    /// header, and Settings › Folders' row.
    static let IPAsName = "IPAs"

    @ObservedObject var store: ConfigStore
    @Binding var selection: SidebarItem?
    /// The store, because the lookup is per-app and needs each row's bundle
    /// id. The rows themselves are handed only the resolved image — see the
    /// call below for why that distinction is deliberate.
    @ObservedObject var artwork: ArtworkStore
    /// The connected phones, and the ones that could not be described.
    ///
    /// The store rather than the two arrays, because both are `private(set)` on
    /// it and reading them here is what makes this list observe them — the poll
    /// that rewrites `devices` has to repaint this column or the rows are a
    /// snapshot of launch. Nothing here loads or refreshes it; `ContentView`
    /// owns that, so a sidebar rendered in a test spawns no subprocesses.
    @ObservedObject var devices: DevicesStore
    /// Handed to Add App, which stages a chosen IPA through it.
    @PassedThrough var appStore: AppStoreStore
    /// Updates for your apps: each row's mark, Update All, and Check for updates
    /// now. Nil in a test of something else.
    @ObservedOptionalObject var appUpdates: AppUpdatesStore? = nil
    /// Open with JIT's store, observed for Update All's wait: an update of an
    /// app open with JIT waits (`AppUpdatesStore.waitsFor` asks this store),
    /// and the button must follow a session as it starts and ends, which
    /// `appUpdates` doesn't publish. Nil, the default, waits for none.
    @ObservedOptionalObject var jit: JITStore? = nil
    /// Handed to Add App, which opens on From IPA where no get can run
    /// (`AddAppSheet.openingMode`).
    @Environment(\.macSupport) private var mac
    /// Handed to Add App: a free Apple ID's Apple TV IPA adds once Xcode's
    /// setup is ready. Nil, the default, says nothing about it.
    @PassedThrough var xcodeTV: XcodeTVStore? = nil
    /// Add App's Open Apple TV settings, beside the line saying Xcode's
    /// setup isn't finished. Nil offers no button.
    var onOpenAppleTVSettings: (() -> Void)? = nil

    @State private var showingAddSheet = false
    @State private var pendingRemove: AppRecord?
    @State private var pendingCancel: AppRecord?
    /// What this view's own call sites were doing when `store.lastError` was
    /// set, with the message it went with. The alert uses the action as its
    /// title only while the message on screen is still that one: an error
    /// another view set has no action here.
    @State private var failedAction: (action: String, message: String)?

    var body: some View {
        let shared = Self.sharedNames(in: store.apps)
        List(selection: $selection) {
            devicesSection
            Section {
                if let appUpdates {
                    let offered = AppUpdateText.offered(appUpdates.plans, order: store.apps.map(\.name))
                    if Self.showsUpdateAll(count: offered.count) {
                        // The regular size: the list's one action, above
                        // the apps it updates.
                        Button(AppUpdateText.updateAllTitle(count: offered.count)) {
                            appUpdates.openConfirmation(apps: offered)
                        }
                        // And for what one of those apps is doing that the
                        // slot doesn't hold (review part 2, #2), an Open
                        // with JIT session among it (`jit`).
                        .disabled(store.busy != nil || appUpdates.isUpdating || appUpdates.waitsFor(offered) != nil)
                        .help(appUpdates.waitsFor(offered)
                              ?? "Review and install updates for every app that has one")
                    }
                    // With the switch off there's no daily check, but the
                    // quick plan is still offered by hand (spec §11.4).
                    if !appUpdates.checkApps {
                        Button(AppUpdateText.checkNow) { Task { await appUpdates.checkNow() } }
                            .controlSize(.small)
                            .disabled(appUpdates.isChecking)
                        // How it went (B10). One line: the column is narrow,
                        // and the tooltip has it whole.
                        if let result = appUpdates.checkResult, result.apps == nil {
                            Text(result.message)
                                .font(AppFont.monoSmall)
                                .foregroundStyle(result.failed ? Palette.warn : Palette.textDim)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help(result.message)
                        }
                    }
                }
                ForEach(store.apps) { app in
                    AppSidebarRow(
                        app: app,
                        state: store.deliveryStates[app.name],
                        isSelected: selection == .app(app.id),
                        // The image, not the store. Resolving it here means
                        // this view — the one that owns the `ForEach` — is the
                        // single observer of `ArtworkStore.generation`, so one
                        // load repaints the list once. Handed the store, every
                        // row would observe it separately for an icon that
                        // cannot change without the list being rebuilt anyway.
                        artwork: artwork.image(for: app),
                        update: appUpdates?.plans[app.name],
                        showsBundleId: shared.contains(app.shownName),
                        // The Update chip: the app's page, and its update
                        // there, as its Update… opens it
                        // (`ConfigStore.updateRequest`).
                        onUpdate: {
                            store.updateRequest = app.name
                            selection = .app(app.id)
                        }
                    )
                    .tag(SidebarItem.app(app.id))
                    .contextMenu { appMenu(app) }
                }
            } header: {
                // The count moved off a row and onto the header when "Apps"
                // stopped being a destination. It reads the same and no longer
                // has to survive a selection fill — see `Palette.onAccentMuted`
                // for why that mattered when it did.
                HStack {
                    Text("Apps")
                    Spacer()
                    Text("\(store.apps.count)")
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .monospacedDigit()
                }
            }
            Section("Library") {
                row(.tweaks, label: "Tweaks", symbol: Symbols.tweak)
                row(.canister, label: "Canister", symbol: Symbols.canisterSection)
                row(.repos, label: "Repos", symbol: Symbols.reposSection)
                // Library, not Activity. The cache holds artifacts you have
                // acquired, which is what Tweaks, Canister and Repos are;
                // Builds and Settings are things you do and things you set.
                // A staged IPA is the same kind of noun as a .deb sitting in a
                // repo — the difference is only that a dump put it there.
                row(.cache, label: Self.IPAsName, symbol: Symbols.cacheSection)
            }
            Section("Activity") {
                row(.builds, label: "Builds", symbol: Symbols.buildsSection)
                // No Devices row. The phones are destinations at the top of
                // this column now — see `devicesSection` and `SidebarSection`,
                // which records why the case was removed rather than orphaned.
                row(.settings, label: "Settings", symbol: Symbols.settingsSection)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingAddSheet = true
                } label: {
                    Symbols.add.image
                }
                .help("Add a new app")
                .accessibilityLabel("Add App")
            }
        }
        // File › New App…: Add App, as the + above opens it
        // (`ConfigStore.addAppRequest`).
        .task(id: store.addAppRequest) {
            guard store.addAppRequest else { return }
            store.addAppRequest = false
            showingAddSheet = true
        }
        .sheet(isPresented: $showingAddSheet) {
            AddAppSheet(store: store, appStore: appStore, macSupport: mac, onAdded: { newName in
                // Tagged straight from the name, with no lookup in `store.apps`
                // first. `AppRecord.id` *is* `name` (Models/BuildEvent.swift),
                // so this already matches a row.
                //
                // And it must not be made conditional on the app having
                // arrived in `store.apps` yet: `addApp` downgrades a failed
                // post-write reload to `lastError` and still reports the name,
                // so this closure can run while the list is one refresh behind.
                // Wrapped in a `first(where:)` it silently selected nothing in
                // exactly that case, leaving the new app unselected once the
                // next refresh landed — no confirmation the add had worked.
                selection = .app(newName)
            }, xcodeTV: xcodeTV, onOpenAppleTVSettings: onOpenAppleTVSettings)
        }
        // Edit App's Remove app… shows this same alert (D§7.1, D§6.4).
        .removeAppConfirmation(presenting: $pendingRemove) { app in
            Task { await remove(app) }
        }
        // Same confirmation the detail pane shows, from the same place — the
        // sentence depends on the stage the build has reached, which only the
        // store knows, and the title must not depend on which control was used.
        .stopBuildConfirmation(
            presenting: $pendingCancel,
            name: \.shownName,
            consequence: { store.cancelConsequence },
            waitingForPlayCover: store.waitingForPlayCover != nil
        ) { app in store.cancelBuild(appName: app.name) }
        // `ConfigStore`'s one error channel, and now the app's: this column is
        // mounted in every section, where `AppsListView` was mounted only while
        // Apps was open. That is a deliberate widening — a build finishing
        // while the user is in Devices used to fail its badge refresh into a
        // view that no longer existed, so the error was dropped on the floor —
        // but it does mean a background failure can interrupt an unrelated
        // pane, and that is the cost being accepted here.
        //
        // Routing it here also keeps an error alive across navigation: a local
        // @State on the detail pane would be torn down if the user switched
        // sections mid-remove.
        .alert(
            // The action when this view's call site knows it ("Couldn't
            // remove Photos"); otherwise the general line. This channel also
            // carries `refreshDeliveryStates`' failures, which change nothing
            // and which the user did not ask for, so the general line claims
            // no action.
            failureAlertTitle,
            isPresented: $store.lastError.isPresent()
        ) {
            Button("OK", role: .cancel) {
                store.lastError = nil
                failedAction = nil
            }
        } message: {
            Text(store.lastError ?? "")
        }
    }

    /// An app row's context menu.
    @ViewBuilder
    private func appMenu(_ app: AppRecord) -> some View {
        // The header's Edit App…, from any page: the row's page opens its
        // sheet once it shows (`ConfigStore.editAppRequest`).
        Button(EditAppButton.label) {
            store.editAppRequest = app.name
            selection = .app(app.id)
        }
        Divider()
        // Removing an app mid-build rewrites config.yaml, reloads
        // `store.apps`, and destroys AppDetailView along with its log
        // panel — while the CLI subprocess sails on and installs the
        // IPA minutes later with no progress and nothing to stop it.
        // Gate the entry and say why, rather than offering an action
        // whose consequences the UI can't show.
        Button(Self.removeTitle(for: app), role: .destructive) {
            pendingRemove = app
        }
        .disabled(store.buildingApp == app.name)
        if store.buildingApp == app.name {
            Text(Self.removeWhileBuilding)
            // The one cancel that survives navigation. The detail
            // pane's Stop button goes away with the pane on any
            // sidebar-section change, and "clicked away, then noticed
            // it was wedged" is exactly the case a cancel exists for.
            Button(Self.stopTitle(for: app)) {
                pendingCancel = app
            }
        }
    }

    /// The context menu's Remove, and its confirmation, by the name the row
    /// shows.
    static func removeTitle(for app: AppRecord) -> String { "Remove \(app.shownName)…" }

    static func stopTitle(for app: AppRecord) -> String { "Stop building \(app.shownName)…" }

    /// The error alert's title: the action `fail` recorded, while its message
    /// is the one on screen.
    private var failureAlertTitle: String {
        Self.alertTitle(failed: failedAction, showing: store.lastError)
    }

    /// The title for the message on screen: the recorded action only when
    /// that action's own message is the one showing, so a stale action never
    /// titles a later, different error.
    static func alertTitle(failed: (action: String, message: String)?, showing message: String?) -> String {
        var action: String?
        if let failed, failed.message == message { action = failed.action }
        return failureTitle(action: action)
    }

    /// An alert title for a failure: the action when known, else this line.
    static func failureTitle(action: String?) -> String { action ?? "The operation couldn't be completed." }

    static func removeFailedTitle(for app: AppRecord) -> String { "Couldn't remove \(app.shownName)" }

    static let readDevicesFailedTitle = "Couldn't read the devices"

    /// The names more than one app has: those rows show their bundle ID,
    /// which is what tells the apps apart.
    static func sharedNames(in apps: [AppRecord]) -> Set<String> {
        var seen = Set<String>(), shared = Set<String>()
        for app in apps where !seen.insert(app.shownName).inserted { shared.insert(app.shownName) }
        return shared
    }

    /// Remove's confirmation, answered once a build of the app had started.
    static func stillBuilding(_ app: AppRecord) -> String {
        "\(app.shownName) is building. Wait for the build to finish, then remove \(app.shownName)."
    }

    static func removeAlertTitle(for app: AppRecord) -> String { "Remove \(app.shownName) from Graft?" }

    static func removeMessage(for app: AppRecord) -> String {
        "Its IPAs, builds and build history are kept."
    }

    /// Why Remove waits: a build of the app installs minutes after the app
    /// is gone, with nothing on screen to stop it.
    static let removeWhileBuilding = "Can't remove while a build is running."

    /// Removes `app` from Graft: where the sidebar's alert and Edit App's
    /// Remove app… both end (D§7.1, D§6.4). Refused while a build of the app
    /// runs, checked here at the point of action: the alert can sit open
    /// across the start of a build, and a disabled menu item or button is
    /// only a snapshot of the moment it was drawn. Returns why it failed, or
    /// nil once the app is removed.
    @MainActor
    static func removeApp(_ app: AppRecord, store: ConfigStore, labelForm: Bool = false) async -> String? {
        guard store.buildingApp != app.name else { return stillBuilding(app) }
        do {
            _ = try await store.removeApp(appName: app.name)
            return nil
        } catch {
            return labelForm ? CLIFailure.afterLabel(error) : error.localizedDescription
        }
    }

    /// The phones, live.
    ///
    /// Two kinds of row, because the CLI answers with two kinds of record and
    /// they are not the same fact: a phone it described, and a phone usbmux
    /// enumerated that then failed to answer a query. Both are connected. Only
    /// the first can be opened, because only the first has anything for a pane
    /// to render.
    ///
    /// Nothing here refreshes the list on its own. `ContentView`'s poll owns
    /// that, which is what keeps this column paintable in a test without
    /// spawning a subprocess.
    @ViewBuilder
    private var devicesSection: some View {
        Section("Devices") {
            ForEach(devices.devices) { device in
                DeviceSidebarRow(
                    device: device,
                    isSelected: selection == .device(device.udid)
                )
                .tag(SidebarItem.device(device.udid))
                .contextMenu {
                    // Both entries came off `DevicesView`'s device card, which
                    // this row replaces. They are the two strings on a phone
                    // nobody can retype from memory, and the pane shows both in
                    // full — this is the shortcut, not the only copy.
                    Button("Copy UDID") { Pasteboard.copy(device.udid) }
                    if let bundleId = device.livecontainerBundleId {
                        Button("Copy LiveContainer bundle ID") { Pasteboard.copy(bundleId) }
                    }
                }
            }
            ForEach(devices.deviceErrors) { failure in
                UndescribableDeviceRow(
                    failure: failure,
                    remembered: devices.remembered.first { $0.udid == failure.knownUDID },
                    isRetrying: devices.isLoading
                ) {
                    Task { await retryDeviceListing() }
                }
                .contextMenu {
                    // The UDID it was seen as: what usbmux listed may be a
                    // network service name (F3), which is no UDID.
                    if UndescribableDeviceRow.looksLikeUDID(failure.knownUDID) {
                        Button("Copy UDID") { Pasteboard.copy(failure.knownUDID) }
                    }
                }
            }
            if devices.devices.isEmpty && devices.deviceErrors.isEmpty {
                // Three states, not two, and the third is the reason
                // `DevicesStore.hasLoaded` exists: before the first listing
                // lands, "No devices connected" is a claim nothing has checked.
                // It is a moment rather than a resting state — `ContentView`
                // runs a full listing on activation — but it is the moment
                // every launch passes through.
                VStack(alignment: .leading, spacing: 2) {
                    Text(devices.hasLoaded ? "No devices connected" : DevicesStore.scanningLine)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .lineLimit(1)
                    if devices.hasLoaded {
                        Text(Self.noDevicesNext)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.textDim)
                            .lineLimit(2)
                    }
                }
                .help("Connect an iPhone or iPad over USB, or wake a paired device on the "
                      + "same network.")
            }
        }
    }

    /// Re-describe every phone, after the user asked.
    ///
    /// The failure goes to `ConfigStore.lastError` — this column's alert — and
    /// not to `DevicesStore.lastError`, which is rendered by `DeviceDetailView`
    /// and so has nowhere to draw when no phone can be opened. That is exactly
    /// the case this button exists for: one connected phone, unreadable, no
    /// pane to put a banner on. A retry that fails silently is a button that
    /// appears to do nothing.
    private func retryDeviceListing() async {
        do { _ = try await devices.load() }
        catch { fail(Self.readDevicesFailedTitle, error.localizedDescription) }
    }

    /// Say `message` in the alert, titled by the action that failed.
    private func fail(_ action: String, _ message: String) {
        failedAction = (action, message)
        store.lastError = message
    }

    /// One section destination.
    ///
    /// The icon knows whether its row is selected, which is the one thing a
    /// `Label` in a `List(selection:)` is not told: SwiftUI paints the row's
    /// fill and leaves the contents alone. Six rows here and only four of
    /// them can be filled — `magnifyingglass` and `list.bullet` have no fill
    /// variant — so `Symbol.image(selected:)` carries both mechanisms and this
    /// row does not have to know which one applies to it.
    @ViewBuilder
    private func row(_ section: SidebarSection, label: String, symbol: Symbol) -> some View {
        Self.sectionLabel(label, symbol: symbol, selected: selection == .section(section))
            .tag(SidebarItem.section(section))
    }

    /// A section row's label. Selected, its words and icon are
    /// `Palette.text`, as a selected app's or device's name is, so they read
    /// on the selection fill (6.0:1): left to the list, they drew dark there.
    @ViewBuilder
    static func sectionLabel(_ label: String, symbol: Symbol, selected: Bool) -> some View {
        let drawn = symbol.label(label, selected: selected).font(AppFont.body)
        if selected {
            drawn.foregroundStyle(Palette.text)
        } else {
            drawn
        }
    }

    /// Update All shows for two or more apps with an update (spec 4.2).
    static func showsUpdateAll(count: Int) -> Bool { count >= 2 }

    private func remove(_ app: AppRecord) async {
        if let why = await Self.removeApp(app, store: store) {
            fail(Self.removeFailedTitle(for: app), why)
            return
        }
        // Cleared rather than set to a neighbor. The detail pane for a
        // removed app has nothing to show, and silently selecting the next
        // app down would put a different app's Build & Install under a
        // cursor that was just aimed at a destructive confirmation.
        if selection == .app(app.id) { selection = nil }
    }
}

extension View {
    /// The confirmation before an app is removed from Graft, in one place:
    /// the sidebar's right-click and Edit App's Remove app… ask the same
    /// question (D§7.1, D§6.4), so the two can't drift. `onRemove` runs on
    /// Remove; Cancel does nothing.
    func removeAppConfirmation(
        presenting app: Binding<AppRecord?>, onRemove: @escaping (AppRecord) -> Void
    ) -> some View {
        alert(
            app.wrappedValue.map(SidebarView.removeAlertTitle(for:)) ?? "Remove this app?",
            isPresented: app.isPresent(),
            presenting: app.wrappedValue
        ) { app in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { onRemove(app) }
        } message: { app in
            Text(SidebarView.removeMessage(for: app))
        }
    }
}
