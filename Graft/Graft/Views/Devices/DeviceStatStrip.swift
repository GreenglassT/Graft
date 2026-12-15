import AppKit
import SwiftUI

/// Three readings about one phone: storage, battery and Developer Mode
/// (D§6.2). The UDID is in the header's tooltip, and LiveContainer has its
/// own card further down.
///
/// **Each cell falls back on its own**, and that is the design decision in this
/// file rather than an implementation detail. The values come from two
/// lockdown domains (`--device-info`), and a locked or half-awake phone
/// routinely answers one and declines the other. A strip that blanked every
/// cell because one came back nil would be throwing away readings it actually
/// has. So every cell reads its own datum and renders "—" for its own absence;
/// `DeviceStatStripValueTests` pins that per cell.
///
/// The record may also be one `DeviceInfoStore` kept across an unreachable
/// poll: a phone on Wi-Fi drops a beat routinely, and the store deliberately
/// preserves the last good numbers rather than blanking them (see its type
/// doc). Nothing here consults `reachable` for that reason — the numbers on the
/// record are the last ones that were true, and showing them beats a strip that
/// flickers to dashes and back every few seconds.
///
/// **Developer Mode warns only where it matters.** iOS 16 and later run a
/// development-signed app only with Developer Mode on, and the CLI stops such
/// a build before it starts when it's off. An ad hoc or enterprise profile
/// doesn't need it, and nor does a LiveContainer delivery, so "Off" turns
/// orange, with the way to turn it on under the cells, only when an app this
/// page lists is signed with a development profile (`developerModeWarns`).
struct DeviceStatStrip: View {
    let device: DeviceRecord
    /// The last thing `DeviceInfoStore` heard about this phone, or nil when it
    /// has never heard anything — a phone that was locked for every poll so
    /// far. Both cases render the same dashes; neither is an error worth
    /// interrupting anyone over.
    let info: DeviceInfoRecord?
    /// Some app this page lists needs Developer Mode
    /// (`DeviceStatStrip.developerModeMatters`).
    var developerModeMatters = false

    var body: some View {
        let warns = Self.developerModeWarns(developerMode: info?.developerMode, matters: developerModeMatters)
        VStack(alignment: .leading, spacing: Metrics.controlGap) {
            // `controlGap`, matching the app page's cells: these sit directly
            // on the page background rather than nested inside a card, so
            // they take the default corner radius and the tighter gutter.
            HStack(spacing: Metrics.controlGap) {
                storageCell
                let battery = Self.batteryValue(
                    percent: info?.batteryPercent, charging: info?.batteryCharging
                )
                MetaCell(label: "Battery", value: battery)
                    .frame(minWidth: Self.cellMinWidth(for: battery))
                MetaCell(
                    label: "Developer Mode",
                    value: Self.developerModeValue(info?.developerMode),
                    valueColor: warns ? Palette.warn : Palette.text
                )
            }
            if warns {
                // Wraps inside the page's scroll view; never `fixedSize`
                // (`DeviceDetailLayoutTests`).
                Text(Self.developerModeOffLine(kind: device.kindName))
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .lineLimit(4)
            }
        }
    }

    // MARK: - Developer Mode

    /// `On`, `Off`, or the strip's dash: before iOS 16, or no reading.
    static func developerModeValue(_ on: Bool?) -> String {
        on.map { $0 ? "On" : "Off" } ?? missing
    }

    /// Whether an app this page lists is signed with a development profile
    /// (`needsDeveloperMode`, the CLI's `developer_mode.needed`): only then
    /// does "Off" stop a build. Nil, a profile the CLI couldn't read, doesn't
    /// count. Any device, not just the default: a build's device choice or
    /// `--device` can send a build to any of them.
    static func developerModeMatters(_ apps: [AppRecord]) -> Bool {
        apps.contains { $0.needsDeveloperMode == true }
    }

    /// "Off" in orange, and the line under the cells.
    static func developerModeWarns(developerMode: Bool?, matters: Bool) -> Bool {
        developerMode == false && matters
    }

    /// iOS hides the switch until a development app is installed, and a
    /// build refused for it has the device show it: the way on when it isn't
    /// there (`preflight.DEVELOPER_MODE_NOT_LISTED`, word for word).
    static let notListed = "If it isn't listed, use Build & Install on any app's page once to show it."

    /// D§6.2's line under the cells, for a device whose kind is `kind`
    /// (`DeviceRecord.kindName`).
    static func developerModeOffLine(kind: String) -> String {
        "Turn on Developer Mode in Settings › Privacy & Security › Developer Mode, then restart this \(kind). "
            + notListed
    }

    // MARK: - Storage, with its bar

    /// The bar is an `.overlay`, not another row in the cell, and that is
    /// load-bearing: an overlay cannot change the size of what it covers, so
    /// the storage cell stays exactly as tall as the two beside it and the
    /// strip cannot grow a row taller than the pane expects. It is drawn inside
    /// the cell's own `Metrics.innerPadding`, in the blank the padding already
    /// reserves below the value text.
    private var storageCell: some View {
        let value = Self.storageValue(free: info?.freeBytes, total: info?.totalBytes)
        return MetaCell(label: "Storage", value: value)
            .overlay(alignment: .bottom) { usedBar }
            .frame(minWidth: Self.cellMinWidth(for: value))
    }

    /// The width a cell needs to show `value` whole: the text at the cell's
    /// own font, plus its padding on both sides.
    ///
    /// Claimed by the storage and battery cells only. Split evenly, four cells
    /// at 900pt with a wide sidebar left ~97pt of text in each — and "35.73 GB
    /// free of 128 GB" came out "35.73 GB f…f 128 GB", the one number on the
    /// strip a user reads for its value. The Developer Mode cell, one short
    /// word, gives the width back.
    static func cellMinWidth(for value: String) -> CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)  // `AppFont.mono`
        let text = (value as NSString).size(withAttributes: [.font: font]).width
        return ceil(text) + 2 * Metrics.innerPadding + 2
    }

    /// Height of the usage bar, and how far it sits above the cell's bottom
    /// edge. Both inside `Metrics.innerPadding` (10pt), which is what keeps the
    /// bar clear of the value text above it.
    private static let barHeight: CGFloat = 3
    private static let barInset: CGFloat = 3

    /// No reading, no bar. An empty track drawn from missing data would claim
    /// the phone is empty, which is a stronger statement than "—" makes.
    @ViewBuilder
    private var usedBar: some View {
        if let used = Self.usedFraction(free: info?.freeBytes, total: info?.totalBytes) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.surface2)
                    Capsule()
                        .fill(Palette.accent)
                        .frame(width: geo.size.width * used)
                }
            }
            .frame(height: Self.barHeight)
            .padding(.horizontal, Metrics.innerPadding)
            .padding(.bottom, Self.barInset)
        }
    }

    // MARK: - The values

    /// The strip's "no reading" mark, the same one `AppDetailView`'s meta strip
    /// uses. An em dash rather than "unknown" or an empty cell: it reads as a
    /// deliberate blank at a glance, and it is the same width whatever cell it
    /// lands in.
    private static let missing = "—"


    /// `36 of 128 GB free`.
    ///
    /// One unit, the total's, said once; whole numbers from ten up and one
    /// decimal below, where rounding would hide most of a gigabyte. It used to
    /// be "35.73 GB free of 128 GB", which the cell cut to "35.73 GB f…f 128 GB".
    ///
    /// Both halves come from one lockdown reading, so a half-answer is not a
    /// shape the CLI produces today. It still gets the dash rather than a
    /// sentence with a hole in it, because "36 of — free" would read as a bug
    /// in the app rather than a gap in the data.
    static func storageValue(free: Int?, total: Int?) -> String {
        guard let free, let total else { return missing }
        // 1000-based, the units Apple quotes capacity in (see `human`).
        let units: [(size: Double, name: String)] = [(1e12, "TB"), (1e9, "GB"), (1e6, "MB")]
        guard let unit = units.first(where: { Double(total) >= $0.size }) else {
            return "\(human(free)) free of \(human(total))"
        }
        func amount(_ bytes: Int) -> String {
            let value = Double(bytes) / unit.size
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = value >= 10 ? 0 : 1
            return formatter.string(from: NSNumber(value: value)) ?? String(Int(value))
        }
        return "\(amount(free)) of \(amount(total)) \(unit.name) free"
    }

    /// `.file` via the shared `fileSize`, so the units are the 1000-based ones
    /// Apple quotes device capacity in — a 128 GB phone reads "128 GB" rather
    /// than "119.2 GB". This held a private cached formatter of its own until
    /// `fileSize` existed; that formatter is still cached, just once for the
    /// whole app rather than once per view that wanted one.
    private static func human(_ bytes: Int) -> String {
        fileSize(bytes)
    }

    /// How full the phone is, 0…1, for the bar — the *used* share, so a nearly
    /// full phone reads as a nearly full bar.
    ///
    /// nil rather than 0 when either number is missing, and clamped rather than
    /// trusted: a zero total would divide by zero, and lockdown on a phone
    /// mid-restore has reported figures that don't add up. A bar drawn past its
    /// own track is a visual defect; a fraction that is `nan` is a crash in
    /// `frame(width:)`.
    static func usedFraction(free: Int?, total: Int?) -> Double? {
        guard let free, let total, total > 0 else { return nil }
        return min(max(Double(total - free) / Double(total), 0), 1)
    }

    /// `70% · charging`, or `70%`.
    ///
    /// An unknown charging state falls back to the bare percentage rather than
    /// to a dash: the percentage is a reading in its own right, and the two
    /// fields arrive independently.
    static func batteryValue(percent: Int?, charging: Bool?) -> String {
        guard let percent else { return missing }
        return charging == true ? "\(percent)% · charging" : "\(percent)%"
    }
}
