import SwiftUI

/// The App Store's part of the IPA section (D§6.1 items 2 and 4).
///
/// Three pieces, placed by `IPALine`:
///
///  - **The words** on the IPA line: "App Store: up to date", "App Store:
///    4.2.0 available" (`storePart`), and a "Held at 1.2.0" chip by the version
///    for a held app (`heldChip`).
///  - **⋯** (`AppStoreMoreMenu`): Get an older version…, Get again (asks
///    first) and Check the App Store, the rarer actions; and Get latest from
///    App Store whenever it isn't a visible button.
///  - **This row**, under the line, for what a person does or waits on here:
///    Get latest from App Store when nothing is downloaded, or when the App
///    Store has a newer version and no update line says so
///    (`showsGetLatest`); Get (free) or Open in App Store for an Apple ID
///    without the app; a get or a claim in progress, with Stop; and why a get
///    can't run here. While Build & Install waits for an IPA, Get latest or
///    Get (free) is filled, as the page's main button (`filled`); Open in App
///    Store never is.
///
/// The get runs in the CLI: ipatool downloads, UnfairPlay decrypts, and the
/// result is staged like a drop. A failure reaches the page's `ErrorBanner`
/// with the CLI's hint.
///
/// **Get an older version…** opens `AppStoreVersionsSheet`. Getting one holds
/// the app at it (its `preferred_version`): the line then shows the chip,
/// never "update available" as an update, and Get latest lets go.
///
/// **Without Apple silicon** (`MacSupport.unavailableLine`) every get is
/// disabled, not hidden, and the row says why on a line of its own.
struct AppStoreSourceRow: View {
    let version: AppStoreVersionRecord?
    let isGetting: Bool
    let stage: AppStoreStage?
    /// Another operation owns the cache for this app right now — a drop being
    /// staged, or a build reading the IPA.
    let isBlocked: Bool
    let onGet: () -> Void
    /// Cancels the running get; the CLI then deletes its encrypted download
    /// on the SIGTERM this sends (`appstore._stop_cleans_up`).
    let onStop: () -> Void
    /// Get latest from App Store shows here (`showsGetLatest`); otherwise it's
    /// in ⋯.
    var showsGetLatest = true
    /// The row's button that is the page's filled one: Get latest from App
    /// Store or Get (free), while the app has no IPA and Build & Install
    /// waits for one (`AppDetailView.filledButton`). Nil fills none.
    var filled: GetButton? = nil
    /// "App Store: 3.2.0", for the row with no IPA line above it to say it.
    var versionText: String? = nil
    /// From `AppStoreStore.licenseNeeded`: the button to show instead of Get latest.
    var license: AppStoreStore.LicenseNeed? = nil
    var isClaiming = false
    /// Get (free) is reading status before it asks
    /// (`AppStoreStore.checkBeforeClaim`).
    var isCheckingClaim = false
    /// The question to put up, once that read has named the Apple ID
    /// (`AppStoreStore.claimConfirmations`); nil while there is none.
    var claimConfirmation: AppStoreStore.ClaimConfirmation? = nil
    /// Get (free) pressed: read status again, then ask. Never the claim.
    var onCheckClaim: () -> Void = {}
    /// The confirmation's own Get (free): the claim, for the Apple ID the
    /// confirmation named.
    var onClaim: (AppStoreStore.ClaimConfirmation) -> Void = { _ in }
    /// The confirmation's Cancel, or the dialog closing.
    var onCancelClaim: () -> Void = {}
    var onOpenInStore: () -> Void = {}
    /// For the confirmation: the app's name.
    var appName = ""
    /// Why Get (free) can't run now (`AppStoreStore.claimBlockedReason`).
    var claimBlockedReason: String? = nil
    /// Why Get latest can't run now (`AppStoreStore.getBlockedReason`).
    var getBlockedReason: String? = nil
    /// Why no get can run until the App Store is set up
    /// (`AppStoreStore.setUpReason`), which the row says with Open App Store
    /// settings.
    var setUpReason: String? = nil
    /// Open App Store settings, for that line.
    var onOpenSettings: () -> Void = {}

    /// Whether this copy can get from the App Store here (`MacSupport`).
    @Environment(\.macSupport) private var mac

    enum PrimaryAction: Equatable { case getLatest, getAgain, claimFree, openInStore }

    /// A license refusal decides first. Otherwise Get again where the line
    /// says up to date with the very version Get latest would fetch: the
    /// store's version is the cached one. A store version nobody could check
    /// is never "again", and nor is a newer copy staged than the store has.
    ///
    /// The line's own versions decide, never what the last get said. With a
    /// version pin the cached version is the pinned one, so a get of the
    /// store's version, staged beside it, says "Already have" and the page
    /// still offers Get latest. An answer kept from that get could outlive
    /// the file it was about (deleted in IPAs), and Get again's question
    /// would then call a missing file downloaded.
    ///
    /// A held app is always Get latest: that is how the hold is let go, and
    /// it downloads nothing when the latest is downloaded already.
    static func primaryAction(
        license: AppStoreStore.LicenseNeed?, version: AppStoreVersionRecord? = nil
    ) -> PrimaryAction {
        if let license { return license.offersClaim ? .claimFree : .openInStore }
        if version?.heldVersion != nil { return .getLatest }
        guard let store = version?.storeVersion else { return .getLatest }
        return store == version?.cachedVersion ? .getAgain : .getLatest
    }

    /// Whether the App Store has something newer than builds use: an update,
    /// or for a held app a newer version (or a newer build of the held
    /// number).
    static func storeIsNewer(_ record: AppStoreVersionRecord?) -> Bool {
        guard let record, let store = record.storeVersion else { return false }
        if record.updateAvailable { return true }
        guard let held = record.heldVersion else { return false }
        if store != held { return true }
        return record.heldBuild.map { $0.number < $0.count } ?? false
    }

    /// Whether Get latest from App Store is a visible button (D§6.1 item 4):
    /// when nothing is downloaded, and when the App Store has a newer version
    /// and no update line is showing. Otherwise it's in ⋯.
    static func showsGetLatest(
        license: AppStoreStore.LicenseNeed?, version: AppStoreVersionRecord?,
        downloaded: Bool, updateLine: Bool
    ) -> Bool {
        guard primaryAction(license: license, version: version) == .getLatest else { return false }
        if !downloaded { return true }
        return storeIsNewer(version) && !updateLine
    }

    /// A button this row shows for getting the app: Get latest from App
    /// Store, Get (free) or Open in App Store.
    enum GetButton: Equatable {
        case getLatest, getFree, openInStore

        var label: String {
            switch self {
            case .getLatest: return AppStoreSourceRow.getLatestButton
            case .getFree: return AppStoreSourceRow.getFreeButton
            case .openInStore: return AppStoreSourceRow.openInStoreButton
            }
        }

        /// The label a wait for a missing IPA names (`AppDetailView.missingIPA`,
        /// the status line, the popover's waits): Get latest from App Store or
        /// Get (free). Never Open in App Store: Graft never buys, and that
        /// button says the rest.
        var namedByIPAWait: String? { self == .openInStore ? nil : label }
    }

    /// The button the row shows for getting the app, or nil for none: Get
    /// latest from App Store where it's a visible button (`showsGetLatest`),
    /// Get (free) or Open in App Store for an Apple ID without the app
    /// (`primaryAction`). What the row draws, and what the page's wait for a
    /// missing IPA names, from this one answer.
    static func getButton(
        license: AppStoreStore.LicenseNeed?, version: AppStoreVersionRecord?, showsGetLatest: Bool
    ) -> GetButton? {
        switch primaryAction(license: license, version: version) {
        case .getLatest: return showsGetLatest ? .getLatest : nil
        case .getAgain: return nil
        case .claimFree: return .getFree
        case .openInStore: return .openInStore
        }
    }

    /// What ⋯ holds, in order.
    enum MoreItem: Equatable {
        case getLatest, olderVersions, getAgain, checkAppStore

        var title: String {
            switch self {
            case .getLatest: return AppStoreSourceRow.getLatestButton
            case .olderVersions: return AppStoreSourceRow.olderVersionsButton
            case .getAgain: return AppStoreSourceRow.getAgainButton
            case .checkAppStore: return AppStoreSourceRow.checkAppStoreButton
            }
        }

        /// The item's tooltip (tone §2 #142).
        func help(held: String?) -> String {
            switch self {
            case .getLatest: return AppStoreSourceRow.getLatestHelp(held: held)
            case .olderVersions: return "Choose and download a version the App Store still offers this Apple ID"
            case .getAgain: return "Download and decrypt the App Store's current version again"
            case .checkAppStore: return "Ask the App Store for its current version again"
            }
        }
    }

    /// ⋯'s items: Get latest from App Store when it isn't a visible button,
    /// Get an older version… while the Apple ID has the app, Get again for
    /// the version already downloaded, and Check the App Store.
    static func moreItems(
        license: AppStoreStore.LicenseNeed?, version: AppStoreVersionRecord?,
        downloaded: Bool, updateLine: Bool
    ) -> [MoreItem] {
        var items: [MoreItem] = []
        let primary = primaryAction(license: license, version: version)
        if primary == .getLatest,
           !showsGetLatest(license: license, version: version, downloaded: downloaded, updateLine: updateLine) {
            items.append(.getLatest)
        }
        if license == nil { items.append(.olderVersions) }
        if primary == .getAgain { items.append(.getAgain) }
        items.append(.checkAppStore)
        return items
    }

    static let getLatestButton = "Get latest from App Store"
    static let getFreeButton = "Get (free)"
    static let openInStoreButton = "Open in App Store"
    /// Get latest from App Store or Get (free), filled (`filled`): a value,
    /// so a test can say which.
    static let filledStyle = BorderedProminentButtonStyle()
    static let getAgainButton = "Get again"
    static let olderVersionsButton = "Get an older version…"
    static let checkAppStoreButton = "Check the App Store"

    /// What Get again asks first: it downloads the whole app again.
    static func getAgainConfirmation(app: String, version: String?) -> (title: String, message: String) {
        let which = version ?? "This version"
        return (
            "Download \(app) again?",
            "\(which) is already downloaded, and it's the App Store's current version. "
                + "Get again downloads the whole app, decrypts it and replaces the downloaded copy."
        )
    }

    /// What Get latest's help says: what it does, and that it lets go of a hold.
    static func getLatestHelp(held: String?) -> String {
        guard let held else { return "Download and decrypt the App Store's latest version" }
        return "Download and decrypt the App Store's latest version, and stop holding this app at \(held)"
    }

    /// The App Store's part of the IPA line: "App Store: up to date", "App
    /// Store: 4.2.0 available", while it's asked "App Store: checking…", and
    /// "App Store: couldn't check" (the reason is in `storeDetail`).
    static func storePart(_ record: AppStoreVersionRecord?) -> String {
        guard let record else { return "App Store: checking…" }
        guard let store = record.storeVersion else {
            return record.notInStore == true ? notOnAppStore : "App Store: couldn't check"
        }
        if let held = record.heldVersion, store == held, let build = record.heldBuild, build.number < build.count {
            let newest = AppStoreVersionsStore.DuplicateBuild(version: store, number: build.count, count: build.count)
            return "App Store: \(store) \(newest.suffix) available"
        }
        if storeIsNewer(record) || record.cachedVersion == nil {
            return "App Store: \(store) available"
        }
        return "App Store: up to date"
    }

    /// The line's tooltip, beyond the file: why the check couldn't say.
    static func storeDetail(_ record: AppStoreVersionRecord?) -> String? {
        guard let record, record.storeVersion == nil, record.notInStore != true else { return nil }
        return "Couldn't check the App Store: \(record.error ?? "no answer")"
    }

    /// The chip by a held app's version: "Held at 1.2.0", with the build
    /// when the App Store has more than one of that number, and "(not
    /// downloaded)" when the held version's IPA is gone (a build would stop).
    static func heldChip(_ record: AppStoreVersionRecord?) -> String? {
        guard let record, let held = record.heldVersion else { return nil }
        let build = record.heldBuild.map {
            " " + AppStoreVersionsStore.DuplicateBuild(version: held, number: $0.number, count: $0.count).suffix
        } ?? ""
        let missing = record.cachedVersion == held ? "" : " (not downloaded)"
        return "Held at \(held)\(build)\(missing)"
    }

    /// The part for an app the App Store has no app for (`notInStore`).
    static let notOnAppStore = "Not on the App Store"

    /// Whether Get an older version… is offered: not while a get or claim
    /// runs, and not while the Apple ID lacks the app (Get (free) or Open in
    /// App Store first): the App Store lists versions only of apps it has.
    static func offersOlderVersions(license: AppStoreStore.LicenseNeed?, isGetting: Bool, isClaiming: Bool) -> Bool {
        license == nil && !isGetting && !isClaiming
    }

    static func progressLabel(_ stage: AppStoreStage?) -> String {
        stage?.label ?? "Starting…"
    }

    /// Why a get can't run now: this Mac first (it won't change), then what
    /// is running.
    static func blockedReason(unavailable: String?, running: String?) -> String? {
        unavailable ?? running
    }

    /// The line the row shows before the App Store is set up (B5), with Open
    /// App Store settings, or nil. Without Apple silicon its own line says why instead.
    static func setUpLine(_ reason: String?, unavailable: String?) -> String? {
        unavailable == nil ? reason : nil
    }

    static let claimingLine = "Adding to this Apple ID's purchases…"

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if hasRow {
                row
            }
            if let line = mac.unavailableLine {
                Text(line)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // B5: what Get waits for, in words, not only on a disabled
            // button's tooltip.
            if !isGetting, let line = Self.setUpLine(setUpReason, unavailable: mac.unavailableLine) {
                HStack(spacing: Metrics.controlGap) {
                    Text(line)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(SettingsRow.appStoreGroup.openLabel, action: onOpenSettings)
                        .controlSize(.small)
                        .fixedSize()
                }
            }
        }
        // Up only once a fresh status read has named the Apple ID
        // (whole-diff review, get-4), and its Get (free) claims for the one it
        // named: the store refuses if status names another by then.
        .alert(
            AppStoreStore.claimConfirmation(app: appName, email: claimConfirmation?.email).title,
            isPresented: Binding(
                get: { claimConfirmation != nil },
                set: { if !$0 { onCancelClaim() } }
            ),
            presenting: claimConfirmation
        ) { confirmation in
            Button("Cancel", role: .cancel) { onCancelClaim() }
            Button("Get (free)") { onClaim(confirmation) }
        } message: { confirmation in
            Text(AppStoreStore.claimConfirmation(app: appName, email: confirmation.email).message)
        }
    }

    private var getBlocked: String? {
        Self.blockedReason(unavailable: mac.unavailableLine, running: getBlockedReason)
    }

    private var claimBlocked: String? {
        Self.blockedReason(unavailable: mac.unavailableLine, running: claimBlockedReason)
    }

    /// Whether the row has anything to say: a get or a claim running, an
    /// action to offer, or the version to name.
    private var hasRow: Bool {
        isGetting || isClaiming || versionText != nil || shownButton != nil
    }

    /// The button the row shows for getting the app (`getButton`).
    private var shownButton: GetButton? {
        Self.getButton(license: license, version: version, showsGetLatest: showsGetLatest)
    }

    private var row: some View {
        HStack(spacing: Metrics.controlGap) {
            if isGetting {
                Text(Self.progressLabel(stage))
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .lineLimit(1)
            } else if let versionText {
                // One line, truncated: a long `error` must not widen the pane
                // (see `AppDetailLayoutTests` on what unbounded text does here).
                Text(versionText)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: Metrics.controlGap)
            if isGetting {
                ProgressView().controlSize(.small)
                Button("Stop", action: onStop)
            } else if isClaiming {
                ProgressView().controlSize(.small)
                Text(Self.claimingLine).font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                // The same Stop as a get's: the CLI is SIGTERMed.
                Button("Stop", action: onStop)
            } else {
                switch shownButton {
                case .getLatest?:
                    getLatest
                case .getFree?:
                    if isCheckingClaim {
                        ProgressView().controlSize(.small)
                        Text(AppStoreStore.checkingClaimLine)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.textDim)
                    } else {
                        getFree
                    }
                case .openInStore?:
                    Button(Self.openInStoreButton, action: onOpenInStore)
                case nil:
                    EmptyView()
                }
            }
        }
    }

    /// Get latest from App Store, filled while it's the way to the IPA Build
    /// & Install waits for, and the default bordered button otherwise.
    @ViewBuilder
    private var getLatest: some View {
        let button = Button(Self.getLatestButton, action: onGet)
            .disabled(isBlocked || getBlocked != nil)
            .help(getBlocked ?? Self.getLatestHelp(held: version?.heldVersion))
        if filled == .getLatest {
            button.buttonStyle(Self.filledStyle)
        } else {
            button
        }
    }

    /// Get (free), filled while it's the way to the IPA Build & Install waits
    /// for, as Get latest is, and the default bordered button otherwise.
    @ViewBuilder
    private var getFree: some View {
        let button = Button(Self.getFreeButton, action: onCheckClaim)
            .disabled(isBlocked || claimBlocked != nil)
            .help(claimBlocked ?? "Add this app to the Apple ID's purchases at no cost, then download it")
        if filled == .getFree {
            button.buttonStyle(Self.filledStyle)
        } else {
            button
        }
    }
}

/// ⋯ on the IPA line (D§6.1 item 4): the App Store's rarer actions, and Get
/// latest from App Store when it isn't a visible button. Get again asks
/// first, as it always has: it downloads the whole app again.
struct AppStoreMoreMenu: View {
    let items: [AppStoreSourceRow.MoreItem]
    /// A get, a claim, a drop or a build owns the file: nothing here runs.
    var isDisabled = false
    /// Why a get waits (this Mac, or what's running); Check the App Store doesn't wait.
    var getBlocked: String? = nil
    var appName = ""
    /// The App Store's current version, for Get again's question.
    var storeVersion: String? = nil
    /// The version the app is held at, for Get latest's tooltip.
    var held: String? = nil
    var onGetLatest: () -> Void = {}
    var onOlderVersions: () -> Void = {}
    var onGetAgain: () -> Void = {}
    var onCheck: () -> Void = {}

    /// Get again's question is up. Bound, so a test can put it up.
    @Binding var confirmingGetAgain: Bool

    static let name = "More App Store actions"

    var body: some View {
        let words = AppStoreSourceRow.getAgainConfirmation(app: appName, version: storeVersion)
        Menu {
            ForEach(items, id: \.title) { item in
                Button(item.title) { press(item) }
                    .disabled(item != .checkAppStore && getBlocked != nil)
                    .help(item == .checkAppStore ? item.help(held: held) : getBlocked ?? item.help(held: held))
            }
        } label: {
            // A Label, not the glyph with `.accessibilityLabel`: a Menu's
            // name comes from its label (`BuildsView`).
            Label { Text(Self.name) } icon: { Symbols.rowMenu.image }
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isDisabled)
        .help(Self.name)
        .alert(words.title, isPresented: $confirmingGetAgain) {
            Button("Cancel", role: .cancel) {}
            Button(AppStoreSourceRow.getAgainButton) { onGetAgain() }
        } message: {
            Text(words.message)
        }
    }

    private func press(_ item: AppStoreSourceRow.MoreItem) {
        switch item {
        case .getLatest: onGetLatest()
        case .olderVersions: onOlderVersions()
        // Asks first.
        case .getAgain: confirmingGetAgain = true
        case .checkAppStore: onCheck()
        }
    }
}
