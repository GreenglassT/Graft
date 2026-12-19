import SwiftUI

/// One app, as it appears in the sidebar.
///
/// This used to be a row in a 320pt column of its own. It now shares the one
/// navigation column with the sections, at 260pt — so everything on it either
/// shrank or learned to give way. The name is the one thing here that gives:
/// the icon and the row's one chip keep their intrinsic size, because each is
/// unreadable at less than it, and the name truncates at the tail and has a
/// tooltip carrying the rest. The bundle ID shows under the name only for
/// apps that share a name.
///
/// **One chip per row (2.7), at every width:** Update or Out of date when the
/// app has one (Update wins), otherwise Sideload for a Sideload app, otherwise
/// none. A status chip in Sideload's place leaves Sideload in the name's
/// tooltip and in VoiceOver's words, so an out-of-date Sideload app never
/// reads as a LiveContainer app, which has no chip.
struct AppSidebarRow: View {
    let app: AppRecord
    /// What the CLI last said about this app's delivery, if anything. Absent
    /// means it said nothing — see `ConfigStore.deliveryStates`.
    let state: DeliveryStateRecord?
    /// Drives the quiet text's color and the chip's style, which have to
    /// change on the selection fill rather than stay unreadable on it.
    let isSelected: Bool
    /// This app's real icon, already resolved by the caller. nil draws the
    /// lettered tile, which is a fallback and not an error — see `AppIcon`.
    let artwork: NSImage?
    /// This app's plan from the last update check, or nil when none was read
    /// (the switch off and nothing checked by hand, or before the first
    /// check).
    var update: UpdatePlanApp? = nil
    /// Whether the bundle ID shows under the name: only when another app has
    /// the same name. Otherwise it is on the name's tooltip.
    var showsBundleId = false
    /// The Update chip's click: this app's page, with its update open when
    /// the page's Update… would open it (`SidebarView`). A click anywhere
    /// else on the row selects the app, as it always did.
    var onUpdate: () -> Void = {}

    /// The delivery chip's word, for a Sideload app.
    static let sideloadChip = "Sideload"

    /// The row's chips, by kind.
    enum Chip {
        case update, outOfDate, sideload
    }

    /// The chip of `kind` saying `label`: Update in the accent, Out of date
    /// in `Palette.warn`, Sideload plain. On the selected row, each in the
    /// style that reads against the selection (`TagChip.onSelection`).
    static func chip(_ kind: Chip, label: String, selected: Bool) -> TagChip {
        switch kind {
        case .update: return TagChip(label: label, accent: true, onSelection: selected)
        case .outOfDate: return TagChip(label: label, tint: Palette.warn, onSelection: selected)
        case .sideload: return TagChip(label: label, onSelection: selected)
        }
    }

    var body: some View {
        let indicator = AppUpdateText.indicator(plan: update, delivery: state)
        HStack(spacing: 8) {
            // 28, down from 34. The icon is the row's fixed cost and the column
            // lost 60pt; taking six of them back here is cheaper than taking
            // them off the name.
            AppIcon(displayName: app.shownName, size: 28, image: artwork)
            nameColumn(saysSideload: indicator != nil && app.delivery != .livecontainer)
            Spacer(minLength: 4)
            // The row's one chip: its status, else its delivery. Pinned, not
            // deprioritised. Given a negative layout priority a chip
            // *compressed* rather than yielding — "LC" rendered as "L" on every
            // row, a two-letter label truncated to one, which reads as a
            // different word rather than as a shortened one. A chip is a label:
            // it fits or it should not be here. So it takes its intrinsic width
            // and the shortfall goes to the name, which truncates at the tail
            // and keeps its tooltip.
            if let indicator {
                statusChip(indicator)
            } else {
                deliveryChip
                    .fixedSize()
            }
        }
        .padding(.vertical, 2)
    }

    /// The name, and the bundle ID under it when another app shares the
    /// name. `saysSideload`: a status chip takes the Sideload chip's place,
    /// so the name's tooltip and VoiceOver's words say Sideload.
    @ViewBuilder
    private func nameColumn(saysSideload: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // One line. The badges beside this are `.fixedSize()` so they
            // can't wrap, which means the row's shortfall lands on the
            // name — and unlimited, a long name wrapped to two or three
            // lines, making badged rows taller than unbadged ones.
            let name = Text(app.shownName)
                .font(AppFont.bodyMedium)
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .truncationMode(.tail)
            if saysSideload {
                name
                    .help("\(app.bundleId) · \(Self.sideloadChip)")
                    .accessibilityLabel("\(app.shownName), \(Self.sideloadChip)")
            } else {
                name
                    .help(app.bundleId)
            }
            // `textDim` on the selection fill is 1.09:1 — no fill light
            // enough to be visible can carry it (see
            // `Palette.onAccentMuted`), so the quiet text changes color
            // when the row is selected rather than staying unreadable on it.
            if showsBundleId {
                Text(app.bundleId)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(isSelected ? Palette.onAccentMuted : Palette.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    // The default 260pt truncates every bundle ID longer
                    // than about twenty characters; the tooltip has it whole.
                    .help(app.bundleId)
            }
        }
    }

    /// The row's status chip, Update or Out of date.
    @ViewBuilder
    private func statusChip(_ indicator: AppUpdateText.Indicator) -> some View {
        // An "Out of date" chip, the device page's words, styled like
        // Update's and in the device page's mark's color, where a dot's
        // meaning showed only on hover (2.7). Pinned like the other
        // chips: the name gives the width. The tooltip carries the CLI's
        // full sentence, and the detail pane spells it out in full the
        // moment the row is clicked.
        // `needsAttention`, and not the kinds written out. Which states
        // earn a mark is decided exactly once, on the model. A nullable
        // label once decided it, which is how `current` came within a
        // word of growing a dot on every app in the list. This is one of
        // the three calls that keeps that true.
        //
        // One mark per row (spec 4.2): the update chip whenever the plan
        // has something Update can do on a device that's there
        // (`showsUpdateChip`), a stale delivery included, as
        // an update rebuilds and delivers; nothing for work that waits
        // for a device (§11.3); otherwise Out of date, for a stale
        // delivery. An app not sent to a device yet has none (2.3.2):
        // every app starts there. `AppUpdateText.indicator` decides, and
        // never answers both.
        //
        // An "Update" chip (2.4), where a bare arrow said nothing a
        // person could read (review S8 had chosen the glyph for width).
        // Pinned like the delivery chip, so it's never cut to "Upd…": at
        // 260 pt the name gives the width (`AppUpdateViewsTests`).
        //
        // A button: it opens the app's update, as the page's Update…
        // does, and looks as it did. A plain button style draws nothing
        // of its own around the chip.
        switch indicator {
        case .update:
            Button(action: onUpdate) {
                Self.chip(.update, label: AppUpdateText.badge, selected: isSelected)
                    .lineLimit(1)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .fixedSize()
            // A button to VoiceOver, named for what it does to which app.
            .accessibilityLabel(AppUpdateText.chipLabel(app: app.shownName))
            .help(AppUpdateText.chipHelp(update))
        case .outOfDate:
            // A label, not a button: a click on it selects the app, as
            // a click anywhere on the row does.
            let words = (state?.kind ?? .stale).statusLabel
            Self.chip(.outOfDate, label: words, selected: isSelected)
                .lineLimit(1)
                .fixedSize()
                // One element, saying the chip's words.
                .accessibilityElement()
                .accessibilityLabel(words)
                .help(state?.detail ?? "")
        }
    }

    /// A chip for a Sideload app with no status chip, and none for a
    /// LiveContainer app: the common mode needs no mark. Pinned to its
    /// intrinsic width, so the shortfall goes to the name and a chip is never
    /// cut to a fragment.
    private var deliveryChip: some View {
        Group {
            if app.delivery != .livecontainer {
                Self.chip(.sideload, label: Self.sideloadChip, selected: isSelected)
            }
        }
        .lineLimit(1)
    }
}
