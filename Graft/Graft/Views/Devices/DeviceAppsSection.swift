import SwiftUI

/// The apps from Graft, each with its delivery status **on this phone**.
///
/// This is the section the whole per-device restructure exists for. Everywhere
/// else in the app, "is this app current?" is asked without naming a device —
/// `ConfigStore.deliveryStates` comes from `--list`, which answers *anywhere* —
/// so a bench with two phones had one badge for both of them, and it described
/// whichever one happened to be delivered to last.
///
/// **So a row here can honestly disagree with the sidebar, and that is not a
/// bug.** An app built and delivered to phone A and never to phone B reads
/// "Not delivered" on B's page while B's owner can see a delivered app in the
/// sidebar two columns to the left. Both statements are true of different
/// questions. The temptation to reconcile them — to fall back on the unscoped
/// state when the scoped one says `never`, or to hide the row — puts back
/// exactly the thing this section was built to surface. See
/// `DeviceDeliveryStore`, which holds the scoped answer precisely so that the
/// unscoped one keeps its meaning for the surfaces that want it. The section
/// title's tooltip says so (`titleHelp`).
///
/// **One status per row** (D§6.2): `DeliveryKind.statusLabel`, the app
/// page's words, with the CLI's full summary on the row's tooltip. The
/// CLI's `never` sentence serves the scoped and the unscoped call alike, so
/// on another device's page its tooltip would be untrue (the 2.3.2 review);
/// that one is this section's own, scoped to the kind of device it's on:
/// `notDeliveredHere`.
///
/// **Every long string here is `lineLimit`-ed, and nothing here is under
/// `fixedSize`.** A CLI summary is prose we don't choose the length of ("An
/// archived build was re-installed; what went into it was never recorded."),
/// and this pane's predecessor resolved one such sentence to ~78 stacked lines
/// and demanded 1391pt inside a 700pt window, rendering the whole app blank.
///
/// This section sits inside the pane's `ScrollView`, which changes *which* half
/// of that failure can still reach the window — and the answer is not the
/// obvious one. Height is absorbed down here, so a row cannot blow the pane up
/// vertically; **width still travels**, straight through the enclosing
/// `NavigationSplitView`. Measured, with one row carrying a 210-character
/// unbreakable run under a plain `.fixedSize()`: 1796pt demanded in a 900pt
/// window, 896pt of the pane laid out outside it. `DeviceDetailLayoutTests`
/// records the experiment and measures the property with this section
/// populated; the `lineLimit`s here, and the absence of any `fixedSize`, are
/// what uphold it.
struct DeviceAppsSection: View {
    // Deliberately no `DeviceRecord`. The phone is named by the header above
    // and is already baked into `readout`, which the caller looked up by udid;
    // holding the record here would only offer this section the one string on
    // the pane that is unbounded user input — the device name — with nothing to
    // do with it but put it on screen a second time.

    /// Every configured app, in `ConfigStore`'s order (sorted by name).
    /// Callers pass `listed(_:)`'s answer: Apple TV apps aren't delivered to
    /// a phone, so they have no row here.
    let apps: [AppRecord]

    /// The apps an iPhone or iPad page lists: the TV page's predicate
    /// (`AppleTVDetailView`: `platform == .tvos`), inverted.
    static func listed(_ apps: [AppRecord]) -> [AppRecord] {
        apps.filter { $0.platform != .tvos }
    }
    /// This phone's delivery states, or why there are none yet.
    let readout: DeviceDeliveryStore.Readout
    /// What the page calls the device: "iPad", "iPhone", or "device"
    /// (`DeviceRecord.kindName`). A bounded word, unlike its name above.
    let kind: String
    /// The icon cache. Held as the store rather than resolved by the caller so
    /// that reading `image(for:)` inside each row registers the dependency on
    /// `ArtworkStore.generation` that makes icons appear when a load finishes —
    /// see that method's doc comment for why the `NSCache` alone cannot.
    @ObservedObject var artwork: ArtworkStore
    /// Open an app's page, by config key: the way the Installed apps list's
    /// "In Graft" chip opens one (`DeviceDetailView.onSelectApp`, which
    /// `ContentView` turns into the sidebar's selection). Each row is then a
    /// button for its app, with a hover highlight. Nil draws rows that open
    /// nothing, as on the Apple TV's page.
    ///
    /// Every row is an app in the config: `apps` is the config's list, drawn
    /// again whenever it changes, so a removed app's row goes with it and
    /// none is left to open nothing.
    var onSelectApp: ((String) -> Void)? = nil
    /// The apps with an update due on this device
    /// (`UpdatePlanApp.hasUpdate(on:)`), each with what the update is
    /// (`AppUpdateText.indicatorHelp`). Such an app's row never reads Up to
    /// date: as the app page's line, it says when it was delivered, and the
    /// update is its tooltip. Empty, the default, for a page that has no
    /// update to name, as an Apple TV's: Update never covers a tvOS app.
    var updates: [String: String] = [:]
    /// The name of this device when it has no LiveContainer
    /// (`DeviceRecord.liveContainerKnownMissing`), else nil. A LiveContainer
    /// app's row then never reads Up to date either: its delivery went into
    /// a LiveContainer that is gone, so it says when it was delivered, as the
    /// app page's line does, and the tooltip says what's missing, in the
    /// bar's words (`BuildTargetBar.liveContainerMissingLine`). A sideloaded
    /// app's row is unchanged. Nil, the default, for a page with no such
    /// device, as an Apple TV's.
    var liveContainerMissingOn: String? = nil
    /// An Apple TV's free-signed apps, by config key: when each stops opening
    /// (spec §5.6), with Re-sign. An app with none has no such line, and
    /// with none at all neither has the 7-day line below the rows. Empty, the
    /// default, for a page that isn't a free Apple ID's Apple TV.
    var expiries: [String: XcodeTVRowExpiry] = [:]
    /// Re-sign was pressed on this app (its config key).
    var onResign: ((String) -> Void)? = nil
    /// Why Re-sign is off: what holds Graft's busy slot
    /// (`ConfigStore.Busy.explanation`), on its tooltip, as Build & Install
    /// says it. Nil: it's on.
    var resignBusy: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.titleGap) {
            SectionTitle(text: Self.title(count: apps.count))
                .help(Self.titleHelp(kind: kind))
            if case let .failed(message) = readout {
                // The failure belongs to the phone, not to any one app, so it
                // is stated once here rather than repeated down every row.
                // `ErrorBanner` bounds both the message and any unbreakable
                // token in it (see its `tokenLimit`), which is what lets a raw
                // CLI error be shown in a pane with this one's history.
                ErrorBanner(
                    message: message,
                    title: "Couldn't read this \(kind)'s delivery log.",
                    fit: .inset
                )
            }
            if apps.isEmpty {
                Text(Self.noApps)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textMuted)
                    .lineLimit(1)
            } else {
                // A row that opens its app pads itself by half the gap, for
                // its highlight, so the rows keep the same distance apart.
                VStack(alignment: .leading, spacing: onSelectApp == nil ? Metrics.rowGap : 0) {
                    ForEach(apps) { app in
                        let goneFrom = app.delivery == .livecontainer ? liveContainerMissingOn : nil
                        DeviceAppDeliveryRow(
                            app: app,
                            state: Self.state(of: app.name, in: readout),
                            status: Self.statusLine(of: app.name, in: readout, kind: kind,
                                                    update: updates[app.name],
                                                    liveContainerMissingOn: goneFrom),
                            help: Self.statusHelp(of: app.name, in: readout, kind: kind,
                                                  update: updates[app.name],
                                                  liveContainerMissingOn: goneFrom),
                            artwork: artwork.image(for: app.bundleId),
                            onOpen: Self.opener(onSelectApp, app: app.name),
                            expiry: expiries[app.name],
                            onResign: onResign.map { resign in { resign(app.name) } },
                            resignBusy: resignBusy
                        )
                    }
                }
                if !expiries.isEmpty {
                    Text(XcodeTVExpiry.sevenDayLine)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// What a row's click does: open `app`'s page through `select`, or
    /// nothing without one.
    static func opener(_ select: ((String) -> Void)?, app: String) -> (() -> Void)? {
        guard let select else { return nil }
        return { select(app) }
    }

    /// "Apps from Graft · 4": the apps this page lists.
    static func title(count: Int) -> String { "Apps from Graft · \(count)" }

    /// The section title's tooltip: what the rows describe, and why a row can
    /// read "Not delivered" while the sidebar marks the app as delivered.
    static func titleHelp(kind: String) -> String {
        "Each app's delivery status on this \(kind). An app delivered to another device but never to "
            + "this one reads Not delivered here, while the sidebar's mark covers every device."
    }

    static let noApps = "No apps are configured."

    // MARK: - What each row says

    /// The tooltip of an app never delivered to this device, said of this
    /// device: "Not delivered to this iPad." `kind` is the page's word for it
    /// ("device" when Graft can't tell).
    static func notDeliveredHere(kind: String) -> String { "Not delivered to this \(kind)." }

    /// This phone's record for one app, or nil when there isn't one — because
    /// the load hasn't landed, because it failed, or because the CLI described
    /// every app but this one.
    ///
    /// The dot beside the row is driven from this, through
    /// `DeliveryKind.needsAttention`, so all three of those cases correctly
    /// produce no dot: a mark the user is meant to act on must not appear for a
    /// state nobody has read yet.
    static func state(
        of appName: String, in readout: DeviceDeliveryStore.Readout
    ) -> DeliveryStateRecord? {
        guard case let .ready(states) = readout else { return nil }
        return states[appName]
    }

    /// The row's one status (D§6.2): Up to date, Out of date, Not delivered
    /// or Status unknown, the app page's words (`DeliveryKind.statusLabel`).
    /// An up to date app with an update due here (`update`, what the update
    /// is) says only when it was delivered, as the app page's line does
    /// (`AppStatusLine.delivered`): never Up to date beside an update.
    ///
    /// A static function, so that the copy is somewhere a test can read it.
    ///
    /// The two states the CLI never gets to describe each say which one they
    /// are rather than collapsing to a shrug: "we haven't asked yet" must
    /// never render as "never delivered", which is the one wrong answer this
    /// section can give. An app the CLI described nothing about is Status
    /// unknown, with the reason on its tooltip (`statusHelp`). So does one
    /// whose LiveContainer is gone from this device (`liveContainerMissingOn`,
    /// the device's name).
    static func statusLine(
        of appName: String, in readout: DeviceDeliveryStore.Readout, kind: String,
        update: String? = nil, liveContainerMissingOn: String? = nil, now: Date = .now
    ) -> String {
        switch readout {
        case .pending:
            return "Reading this \(kind)'s delivery log…"
        case let .ready(states):
            if update != nil || liveContainerMissingOn != nil, let state = states[appName],
               state.kind == .current {
                return AppStatusLine.delivered(at: state.pushedDate, now: now)
            }
            return (states[appName]?.kind ?? .unknown).statusLabel
        case .failed:
            // The reason is already on screen once, above every row. Repeating
            // it here would be the same sentence N times, and the em dash is
            // this app's established mark for "no reading" — the stat strip
            // above and the builds table use it too.
            return "—"
        }
    }

    /// The row's tooltip: the CLI's summary and the reasons behind it
    /// (`DeliveryStateRecord.detail`), or nil where the status is all there
    /// is to say. For an up to date app with an update due here, the
    /// update (`update`), in place of the CLI's "Up to date with the last
    /// delivery.": the CLI's `summary` stays as it is, and only this row
    /// says otherwise. With no update but a LiveContainer gone from the device
    /// (`liveContainerMissingOn`), what's missing, in the app page's words.
    static func statusHelp(
        of appName: String, in readout: DeviceDeliveryStore.Readout, kind: String, update: String? = nil,
        liveContainerMissingOn: String? = nil
    ) -> String? {
        guard case let .ready(states) = readout else { return nil }
        guard let state = states[appName] else {
            // The CLI described the other apps and said nothing about this
            // one: the same sentence `AppDetailView` uses for it.
            return DeliveryStateRecord.noneReported
        }
        if let update, state.kind == .current { return update }
        if let device = liveContainerMissingOn, state.kind == .current {
            return BuildTargetBar.liveContainerMissingLine(name: device)
        }
        // `never`, on this device's page, is about this device.
        return state.kind == .never ? notDeliveredHere(kind: kind) : state.detail
    }
}

/// One configured app, and where its delivery stands on this phone.
///
/// Close kin to `AppSidebarRow` on purpose — icon, name, a quiet second line, a
/// warn dot — because it is the same app in a different place, and a row that
/// looked like a different kind of object would read as a different list. The
/// differences are the two that matter here: the second line is this phone's
/// delivery state rather than the bundle id, and there is no delivery-mode chip,
/// which describes the app's configuration and not this phone.
///
/// **With `onOpen`, the whole row is one button** that opens the app's page:
/// a plain button over the row, with Graft's hover fill (`Palette.hover`,
/// lighter than a selected row's) behind it in a `radiusInner` rectangle
/// while the pointer is over it. The pointer stays the arrow. The Installed
/// apps list's "In Graft" chip, which opens an app the same way, is a plain
/// button with no hover look of its own. To VoiceOver the row is a button
/// named for the app, its status as the value; the status's tooltip is the
/// row's.
///
/// Not `private`, so `DeviceAppsSectionCopyTests` can draw one row with the
/// pointer over it (`hovering`).
struct DeviceAppDeliveryRow: View {
    let app: AppRecord
    /// This phone's record, or nil — see `DeviceAppsSection.state(of:in:)`.
    /// Drives the dot only; the words come from `status`.
    let state: DeliveryStateRecord?
    /// The line under the name, already decided by
    /// `DeviceAppsSection.statusLine(of:in:kind:)`.
    let status: String
    /// Its tooltip (`DeviceAppsSection.statusHelp(of:in:kind:)`).
    let help: String?
    /// nil draws the lettered tile, which is a fallback and not an error — see
    /// `AppIcon`.
    let artwork: NSImage?
    /// Open this app's page (`DeviceAppsSection.onSelectApp`), or nil for a
    /// row that opens nothing: no button and no highlight.
    let onOpen: (() -> Void)?
    /// When this app stops opening, for a free-signed Apple TV app, and
    /// Re-sign beside it (`onResign`). Nil: no such line.
    let expiry: XcodeTVRowExpiry?
    let onResign: (() -> Void)?
    /// Why Re-sign is off (`DeviceAppsSection.resignBusy`), or nil.
    let resignBusy: String?
    /// The pointer is over the row. Only a row with `onOpen` follows it.
    @State private var hovering: Bool

    /// Whether the row shows its delivery status: not while its profile has
    /// ended, when the expiry's line ("Stopped opening. Re-sign to fix.", or
    /// "Removed from this Apple TV. Re-sign to put it back.") stands in its
    /// place. "Up to date" above it read as a second answer to the same
    /// question.
    static func showsStatus(expiry: XcodeTVRowExpiry?) -> Bool {
        guard let expiry else { return true }
        return expiry.tone != .amber && !expiry.removed
    }

    /// The highlight's inset around the row's content: 8 pt on each side,
    /// and half the list's row gap above and below, so the rows keep
    /// `Metrics.rowGap` between their contents.
    static let highlightInset = CGSize(width: 8, height: Metrics.rowGap / 2)

    /// What's behind a row that opens its app: Graft's hover fill while the
    /// pointer is over it, and nothing otherwise.
    static func highlight(hovering: Bool) -> Color { hovering ? Palette.hover : .clear }

    init(
        app: AppRecord, state: DeliveryStateRecord?, status: String, help: String?, artwork: NSImage?,
        onOpen: (() -> Void)? = nil, hovering: Bool = false,
        expiry: XcodeTVRowExpiry? = nil, onResign: (() -> Void)? = nil, resignBusy: String? = nil
    ) {
        self.app = app
        self.state = state
        self.status = status
        self.help = help
        self.artwork = artwork
        self.onOpen = onOpen
        self.expiry = expiry
        self.onResign = onResign
        self.resignBusy = resignBusy
        _hovering = State(initialValue: hovering)
    }

    var body: some View {
        if let onOpen {
            Button(action: onOpen) {
                content
                    .padding(.horizontal, Self.highlightInset.width)
                    .padding(.vertical, Self.highlightInset.height)
                    .background(Self.highlight(hovering: hovering))
                    .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusInner))
                    // The whole row answers a click, its Spacer included.
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            // The highlight reaches past the content on both sides; the
            // content stays in line with the section's title.
            .padding(.horizontal, -Self.highlightInset.width)
            .help(help ?? status)
            .accessibilityLabel(app.shownName)
            .accessibilityValue(status)
        } else {
            content
        }
    }

    private var content: some View {
        HStack(spacing: Metrics.controlGap) {
            // 22pt: this is a scannable list inside a pane that also carries a
            // header, a stat strip and (from Task 11) a decrypt card, so the
            // row is smaller than the sidebar's 28 rather than larger.
            // The display name, as `AppSidebarRow` passes it, so the same app
            // draws the same tile in both lists.
            AppIcon(displayName: app.shownName, size: 22, image: artwork)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.shownName)
                    .font(AppFont.bodyMedium)
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                // One status, with the CLI's sentence — summary *and* the
                // reasons behind it — on hover. `state.detail` is
                // `DeliveryStateRecord`'s own join of the two, so the tooltip
                // cannot punctuate them differently from the one in the
                // sidebar. One line, tail-truncated, with the line itself on
                // hover where there's no sentence behind it (the pending line
                // names the device's kind). Not while a free profile has ended:
                // the expiry's line says it then (`showsStatus`).
                if Self.showsStatus(expiry: expiry) {
                    Text(status)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(help ?? status)
                }
                if let expiry {
                    // Amber once the profile has ended (spec §5.6); the line
                    // is the whole of what the person needs to read.
                    Text(expiry.text)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(expiry.tone == .amber ? Palette.warn : Palette.textDim)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(expiry.text)
                    // A failed re-sign is said here, on the row: no alert.
                    if let message = expiry.message {
                        Text(message)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.warn)
                            .lineLimit(3)
                            .truncationMode(.tail)
                            .help(message)
                    }
                }
            }
            Spacer(minLength: Metrics.controlGap)
            if let expiry, let onResign {
                if expiry.resigning { ProgressView().controlSize(.small) }
                Button(XcodeTVExpiry.resignLabel, action: onResign)
                    .disabled(expiry.resigning || resignBusy != nil)
                    .help(resignBusy ?? "")
            }
            // `needsAttention`, not a comparison against the kinds — the same
            // call `AppSidebarRow` makes, and for the reason that property's
            // doc gives: which states earn a mark is decided exactly once, on
            // the model. Writing the predicate out here would make this the
            // third place that decides it, and the one most likely to drift,
            // since this pane asks a narrower question than the other two.
            if let state, state.kind.needsAttention {
                Circle()
                    .fill(Palette.warn)
                    .frame(width: 6, height: 6)
                    // A shape with no words: what it means, for VoiceOver.
                    .accessibilityElement()
                    .accessibilityLabel(state.kind.markLabel)
                    .help(state.detail)
            }
        }
    }
}
