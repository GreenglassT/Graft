import SwiftUI

/// A result picked in Add App's Search, with the store its list came from.
///
/// The store travels with the pick, not read off the search state at submit:
/// the old rows stay clickable while a newer search runs, and a pick made from
/// them belongs to the store they came from, whatever the newer search says.
struct AppStoreSearchPick: Equatable {
    let result: AppStoreSearchResult
    let country: String
}

/// Add App's Search mode: the field, the store, what the search found, and
/// the result picked.
///
/// The sheet owns what is chosen (`term`, `picked`) and sends the add. This
/// view draws the search's state and lets the user pick, with the mouse or
/// with the arrow keys from the field. Every sentence it shows is a static
/// here, so tests read the same words the sheet shows.
struct AppStoreSearchForm: View {
    @ObservedObject var search: AppStoreSearchStore
    @Binding var term: String
    @Binding var picked: AppStoreSearchPick?
    var onSubmit: () -> Void = {}
    /// Whether this Mac can get apps from the App Store (`ownershipNote`).
    @Environment(\.macSupport) private var mac

    // MARK: Copy

    static let placeholder = "Search the App Store"
    static let idle = "Type at least \(AppStoreSearchStore.minimumLength) letters of an app's name."
    static func noResults(term: String, country: String) -> String {
        "No iPhone apps on the \(country) App Store match “\(term)”."
    }
    static let offline = AppStoreSearchOffline.message
    static let rateLimited = AppStoreSearchRateLimited.message
    static func failed(_ message: String) -> String { "The search failed: \(message)" }
    static let storeLabel = "Store"
    static let searchingLabel = "Searching"
    /// The chip on a result already in Graft: the device page's Installed
    /// apps chip, by its text (D§5.4), so the two can't drift.
    static let inGraftLabel = DeviceAppTile.configuredChipLabel
    static let selectedValue = "Selected"
    static let applesOwn = "Built-in Apple app: only Apple can sign it, so Graft can't download or build it."
    /// What VoiceOver reads for a row: what the row shows, the "In Graft"
    /// chip included. Whether it is the picked row is its value and its selected
    /// trait (`selectedValue`).
    static func rowLabel(_ result: AppStoreSearchResult) -> String {
        "\(result.name), \(result.developer), \(price(result))"
            + (result.configuredAs != nil ? ", \(inGraftLabel)" : "")
    }

    /// The pick after an arrow key: `step` rows on from `picked` (down is
    /// +1), kept inside the list. From no pick, down picks the first row and
    /// up the last. nil only for an empty list.
    static func moved(_ step: Int, from picked: AppStoreSearchResult?,
                      in results: [AppStoreSearchResult]) -> AppStoreSearchResult? {
        guard !results.isEmpty else { return nil }
        guard let picked, let at = results.firstIndex(where: { $0.id == picked.id }) else {
            return step > 0 ? results.first : results.last
        }
        return results[min(max(at + step, 0), results.count - 1)]
    }
    /// A listing with no usable price: never "Free" (the CLI's
    /// `appstore_search.PRICE_UNKNOWN`, pinned by tests/test_appstore_search.py).
    static let priceUnknown = "Price unknown"
    static func price(_ result: AppStoreSearchResult) -> String {
        switch result.acquisition {
        case .free: return result.formattedPrice ?? "Free"
        case let .paid(price): return price
        case .unknown: return priceUnknown
        }
    }
    /// Sub-project 4's hook is `.free` (see `AppStoreSearchResult.Acquisition`).
    ///
    /// Which Apple ID: the one signed in under Settings › App Store (2.4).
    /// `appStoreGets` is false where this Mac can't get apps from the App
    /// Store at all (Intel): there, buying it first gets nothing, so the
    /// note doesn't say to.
    static func ownershipNote(_ result: AppStoreSearchResult, appStoreGets: Bool = true) -> String? {
        switch result.acquisition {
        case .free:
            return nil
        case let .paid(price) where !appStoreGets:
            return "\(price) on the App Store."
        case let .paid(price):
            return "\(price). Graft downloads only apps your Apple ID owns: buy it in the App Store first."
        case .unknown where !appStoreGets:
            return "Price unknown."
        case .unknown:
            return "Price unknown. Graft downloads only apps your Apple ID owns."
        }
    }
    static func alreadyAdded(_ name: String) -> String { "Already added as “\(name)”." }
    static func details(_ result: AppStoreSearchResult) -> String {
        "Version \(result.version) · \(result.bundleId)"
    }

    /// Rows show without scrolling up to this many; more scroll.
    private static let visibleRows = 5
    private static let rowHeight: CGFloat = 46

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: Metrics.controlGap) {
                SearchField(
                    placeholder: Self.placeholder, text: $term, onSubmit: submitFromField,
                    onMove: move
                )
                if search.isSearching {
                    ProgressView().controlSize(.small).accessibilityLabel(Self.searchingLabel)
                }
            }
            // The field's own line, so it sits under the field, above the Store row.
            if case .idle = search.state { line(Self.idle, color: Palette.textDim) }
            storePicker
            stateView
            if let picked { pickedDetails(picked.result) }
        }
    }

    /// The results on screen and the store they came from, or nil.
    private var shown: (results: [AppStoreSearchResult], country: String)? {
        if case let .results(results, _, country) = search.state { return (results, country) }
        return nil
    }

    /// Up and down from the field move the pick through the results.
    private func move(_ step: Int) -> Bool {
        guard let shown, let next = Self.moved(step, from: picked?.result, in: shown.results) else {
            return false
        }
        picked = AppStoreSearchPick(result: next, country: shown.country)
        return true
    }

    /// Return in the field picks the first result when nothing is picked yet,
    /// and adds the pick (the sheet's submit) when something is.
    private func submitFromField() {
        if picked == nil, let shown, let first = shown.results.first {
            picked = AppStoreSearchPick(result: first, country: shown.country)
            return
        }
        onSubmit()
    }

    private var storePicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(Self.storeLabel).font(AppFont.bodyMedium).foregroundStyle(Palette.text)
                Picker(Self.storeLabel, selection: Binding(
                    get: { search.country },
                    set: { search.select(country: $0, term: term) }
                )) {
                    ForEach(Storefronts.byName, id: \.self) { code in
                        Text(Storefronts.label(code)).tag(code)
                    }
                }
                .controlText()
                .labelsHidden()
                .fixedSize()
            }
            if let note = search.note { line(note, color: Palette.textDim) }
        }
    }

    @ViewBuilder
    private var stateView: some View {
        switch search.state {
        case .idle:
            EmptyView()
        case let .noResults(term, country):
            line(Self.noResults(term: term, country: country), color: Palette.textDim)
        case .offline:
            retryLine(Self.offline, color: Palette.warn)
        case .rateLimited:
            retryLine(Self.rateLimited, color: Palette.warn)
        case let .failed(message):
            retryLine(Self.failed(message), color: Palette.danger)
        case let .results(results, _, country):
            ScrollView {
                LazyVStack(spacing: 2) { ForEach(results) { row($0, country: country) } }
            }
            .frame(height: CGFloat(min(results.count, Self.visibleRows)) * Self.rowHeight)
        }
    }

    private func line(_ text: String, color: Color) -> some View {
        Text(text)
            .font(AppFont.monoSmall)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func retryLine(_ text: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
            line(text, color: color)
            Spacer(minLength: Metrics.controlGap)
            Button("Try again") { search.retry(term: term) }
        }
    }

    private func row(_ result: AppStoreSearchResult, country: String) -> some View {
        let isPicked = picked?.result.id == result.id
        return Button { picked = AppStoreSearchPick(result: result, country: country) } label: {
            HStack(spacing: 10) {
                AppIcon(displayName: result.name, size: 32,
                        image: result.iconPath.flatMap(ArtworkStore.image(atPath:)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.name).font(AppFont.bodyMedium).foregroundStyle(Palette.text).lineLimit(1)
                    Text(result.developer).font(AppFont.monoSmall)
                        .foregroundStyle(isPicked ? Palette.onAccentMuted : Palette.textDim).lineLimit(1)
                }
                Spacer(minLength: Metrics.controlGap)
                if result.configuredAs != nil { TagChip(label: Self.inGraftLabel, onSelection: isPicked) }
                Text(Self.price(result))
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Self.priceColor(result, picked: isPicked))
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(height: Self.rowHeight - 2)
            .background(Self.rowFill(picked: isPicked))
            .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusInner))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The explicit label replaces the one SwiftUI would build from the
        // content, so it says everything the row shows, "In Graft" included.
        .accessibilityLabel(Self.rowLabel(result))
        .accessibilityValue(isPicked ? Self.selectedValue : "")
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    /// A row's fill: the app's selection fill (`Palette.accentSelect`,
    /// as a selected sidebar row's) for the picked result, so the pick
    /// shows, and none for the rest.
    static func rowFill(picked: Bool) -> Color { picked ? Palette.accentSelect : .clear }

    /// A row's price's color: dim for free and amber for paid, and on the
    /// picked row's fill the selection's quiet text (`Palette.onAccentMuted`),
    /// which reads there where both don't.
    static func priceColor(_ result: AppStoreSearchResult, picked: Bool) -> Color {
        if picked { return Palette.onAccentMuted }
        return result.acquisition == .free ? Palette.textDim : Palette.warn
    }

    private func pickedDetails(_ result: AppStoreSearchResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Self.details(result))
                .font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                .lineLimit(1).truncationMode(.middle)
            if let name = result.configuredAs {
                line(Self.alreadyAdded(name), color: Palette.warn)
            }
            if result.isApplesOwn {
                line(Self.applesOwn, color: Palette.warn)
            } else if let note = Self.ownershipNote(result, appStoreGets: mac.unavailableLine == nil) {
                line(note, color: Palette.warn)
            }
        }
    }
}
