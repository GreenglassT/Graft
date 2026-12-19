import SwiftUI

/// An Apple TV's page (2.6, spec §2.6): its name, model, tvOS version,
/// Developer Mode, and whether it answered; whether the developer account
/// has it, and if not, its UDID and the numbered developer-portal steps with
/// Copy UDID (Graft never registers a device); the apps Graft installed on
/// it; and Forget this Apple TV…. No LiveContainer, dump or silhouette: those are
/// iPhone and iPad things.
///
/// **On a free Apple ID** (spec §5.5), the TV's setup checklist for the
/// person's own Xcode is where the developer-portal steps are: Xcode
/// registers the TV on its first build, so the portal is never the way. The
/// page has no Developer account row there: that's a paid account's, and
/// the checklist says what a free Apple ID's TV needs.
struct AppleTVDetailView: View {
    let device: DeviceRecord
    @ObservedObject var appleTV: AppleTVStore
    @ObservedObject var config: ConfigStore
    @ObservedObject var settings: SettingsStore
    @ObservedObject var delivery: DeviceDeliveryStore
    @ObservedObject var artwork: ArtworkStore
    /// The window's Xcode route (`XcodeTVStore`). Nil, in a test of
    /// something else, shows the page as before it.
    @ObservedOptionalObject var xcodeTV: XcodeTVStore? = nil

    @State private var confirmingForget = false
    @State private var note: String?
    @State private var working = false

    /// tvOS has no Developer Mode switch (Apple: "In tvOS, there's no Developer Mode"):
    /// pairing the TV with Xcode turns on its developer settings. The CLI's pre-flight hint
    /// (`preflight.TV_DEVELOPER_MODE_OFF`) says the same.
    static let developerModeOff = "Developer Mode is off on this Apple TV. tvOS has no switch for it: "
        + "pairing the TV with Xcode turns on its developer settings."
    static let forgetLabel = "Forget this Apple TV…"
    static let forgetQuestion = "Graft removes this Mac's pairing with the Apple TV and its saved "
        + "details. You can pair it again later."

    /// One row of the page: a label and its value.
    struct Fact: Hashable {
        let label: String
        let value: String
    }

    /// The line under the name: the tvOS version, and Wi-Fi when the TV
    /// answered. One that didn't says so in its Status row instead.
    static func subtitle(of device: DeviceRecord) -> String {
        device.isReachable ? "\(device.osLabel) · Wi-Fi" : device.osLabel
    }

    /// Its rows, in order: what the page says about the TV, as text, for the
    /// page and its tests. The tvOS version is in the subtitle; Status and
    /// Last reached show only while the TV isn't reachable. Developer
    /// account shows when the CLI says whether the account has the TV, but
    /// never on a free Apple ID (`account`), whose `registered` is whether
    /// Xcode's newest free profile lists it: the developer account is a paid
    /// account's.
    static func facts(of device: DeviceRecord, account: AccountMode?) -> [Fact] {
        [
            Fact(label: "Model", value: device.modelName ?? "Apple TV"),
            Fact(label: "Developer Mode",
                 value: device.developerMode.map { $0 ? "On" : "Off" } ?? "Unknown"),
        ] + (device.isReachable ? [] : [Fact(label: "Status", value: DeviceSidebarRow.notReachable)])
          + (device.isReachable ? [] : device.lastSeen.map { [Fact(label: "Last reached", value: DateHelpers.readable($0))] } ?? [])
          + (account.isFree ? [] : device.registered.map {
              [Fact(label: "Developer account", value: $0 ? "Registered" : "Not registered")]
          } ?? [])
          + [Fact(label: "UDID", value: device.udid)]
    }

    /// The developer-portal steps show unless the account has the TV: with
    /// no key Graft can't tell, so it says how.
    static func showsPortalSteps(registered: Bool?) -> Bool { registered != true }

    /// The Xcode route's store on a free Apple ID, whose checklist stands
    /// where the portal steps are; nil otherwise.
    private var freeChecklist: XcodeTVStore? {
        config.account.isFree ? xcodeTV : nil
    }

    /// The free-signed apps' rows' expiry lines, by config key: each app of
    /// this TV the log recorded a profile expiry for (`XcodeTVStore.expiries`).
    private var expiries: [String: XcodeTVRowExpiry] {
        guard let store = freeChecklist else { return [:] }
        return Self.tvApps(config.apps).reduce(into: [:]) { rows, app in
            rows[app.name] = store.rowExpiry(app: app.name, tv: device.udid, now: store.now())
        }
    }

    /// Whether the page shows the portal steps: not on a free Apple ID with
    /// the Xcode route, whose TV Xcode registers.
    private var showsPortal: Bool {
        freeChecklist == nil && Self.showsPortalSteps(registered: device.registered)
    }

    /// The Apple TV apps in `apps`: the ones the page lists.
    static func tvApps(_ apps: [AppRecord]) -> [AppRecord] {
        apps.filter { $0.platform == .tvos }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Metrics.controlGap) {
                Symbols.appleTV.image(size: 22)
                    .foregroundStyle(Palette.textMuted)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(AppFont.title)
                        .foregroundStyle(Palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(Self.subtitle(of: device))
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                }
                Spacer()
            }
            .padding(.horizontal, Metrics.paneGutter)
            .padding(.vertical, Metrics.sectionGap)

            Divider().background(Palette.line)

            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                    ForEach(Self.facts(of: device, account: config.account), id: \.label) { row in
                        HStack(alignment: .firstTextBaseline) {
                            Text(row.label)
                                .font(AppFont.body)
                                .foregroundStyle(Palette.textMuted)
                                .frame(width: 140, alignment: .leading)
                            Text(row.value)
                                .font(AppFont.body)
                                .foregroundStyle(Palette.text)
                                .textSelection(.enabled)
                        }
                    }
                    if !device.isReachable {
                        Text(DeviceSidebarRow.notReachableHelp)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.warn)
                    }
                    if device.developerMode == false {
                        Text(Self.developerModeOff)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.warn)
                    }
                    // Each free-signed app's expiry reads the clock again each
                    // minute, so a day passing changes the row with no CLI call.
                    TimelineView(.periodic(from: .now, by: 60)) { _ in
                        DeviceAppsSection(
                            apps: Self.tvApps(config.apps),
                            readout: delivery.readout(for: device.udid),
                            kind: device.kindName,
                            artwork: artwork,
                            expiries: expiries,
                            onResign: freeChecklist.map { store in
                                { app in Task { await store.resign(app: app, tv: device.udid) } }
                            },
                            // Off while a build, an update or a re-sign holds the slot.
                            resignBusy: config.busy?.explanation
                        )
                    }
                    if let freeChecklist {
                        XcodeTVChecklistView(store: freeChecklist, tv: device.udid)
                    } else if showsPortal {
                        PortalStepsView(hasKey: settings.settings?.appStoreConnect != nil, udid: device.udid)
                    }
                    Divider().background(Palette.line)
                    actions
                    if let note {
                        Text(note)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.textDim)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(Metrics.paneGutter)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Palette.bg)
        .task(id: device.udid) {
            await delivery.load(udid: device.udid)
            await freeChecklist?.loadExpiries(tvs: [device.udid])
        }
        .confirmationDialog("Forget this Apple TV?", isPresented: $confirmingForget,
                            titleVisibility: .visible) {
            Button("Forget", role: .destructive) { Task { await forget() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Self.forgetQuestion)
        }
    }

    private var actions: some View {
        HStack(spacing: Metrics.controlGap) {
            // With the steps showing, Copy UDID is in step 1.
            if !showsPortal {
                Button(AddAppleTVSheet.copyUDIDLabel) { Pasteboard.copy(device.udid) }
            }
            Spacer()
            Button(Self.forgetLabel) { confirmingForget = true }
                .disabled(working)
        }
    }

    /// Forget's note is ContentView's to show (`AppleTVStore.forgotten`):
    /// the reload after it takes this page away.
    @MainActor
    private func forget() async {
        working = true
        defer { working = false }
        do {
            try await appleTV.forget(udid: device.udid, name: device.name)
        } catch {
            note = error.localizedDescription
        }
    }
}

/// Forget This Apple TV's note (`AppleTVStore.forgotten`): a strip along the
/// bottom of the pane, ContentView's, since the reload after Forget takes the
/// TV's page away (review S2). Not an alert: the confirmation it follows is
/// still closing then, and a window shows one sheet at a time, so a second
/// one was dropped. It stays until dismissed. A modifier so a test can put
/// the page above the same strip.
struct ForgottenAppleTVNotice: ViewModifier {
    @ObservedObject var store: AppleTVStore

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let forgotten = store.forgotten {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
                    Symbols.appleTV.image(size: 12)
                        .foregroundStyle(Palette.textMuted)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AppleTVStore.forgottenTitle(forgotten.name))
                            .font(AppFont.bodyMedium)
                            .foregroundStyle(Palette.text)
                        // A line limit, as on the app pane's update line
                        // (`AppUpdateLine`): the split view works out the
                        // pane's minimum height at no width at all, where a
                        // vertically fixed `Text` stands one character to a
                        // line. Unbounded, the CLI's note asked for ~1,600 pt
                        // in a 612 pt window, and both columns were laid out
                        // taller than the window, their tops under the title
                        // bar and this note below its bottom (C9). Four lines
                        // hold the note at the narrowest pane; the tooltip
                        // keeps the whole text.
                        Text(forgotten.note)
                            .font(AppFont.body)
                            .foregroundStyle(Palette.textMuted)
                            .lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(forgotten.note)
                    }
                    Spacer(minLength: Metrics.controlGap)
                    Button { store.forgotten = nil } label: {
                        Symbols.dismiss.image(size: 10)
                            .foregroundStyle(Palette.textMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                    .help("Hide this note")
                }
                .padding(.horizontal, Metrics.paneGutter)
                .padding(.vertical, Metrics.innerPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.surface)
                .overlay(alignment: .top) {
                    Rectangle().fill(Palette.line).frame(height: 1)
                }
                .accessibilityElement(children: .contain)
            }
        }
    }
}

extension View {
    func forgottenAppleTVNotice(_ store: AppleTVStore) -> some View {
        modifier(ForgottenAppleTVNotice(store: store))
    }
}
