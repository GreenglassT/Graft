import SwiftUI

/// The top of a device's own pane: which phone this is, at a glance.
///
/// The silhouette is the reason this reads as a *place* rather than a row —
/// two phones on a bench are told apart by shape before either name is read.
/// It is drawn from the product type, the only hardware signal available; see
/// `DeviceSilhouette` for why it is deliberately not tinted.
///
/// **Every string here is `lineLimit`-ed, and that is not tidiness.** A device
/// name is whatever the user typed into Settings on the phone, so it is
/// unbounded input rendered in a pane with a recorded history of blanking
/// itself over exactly that: an unbounded `Text` with
/// `.fixedSize(horizontal: false, vertical: true)` in `DevicesView` resolved
/// ~110 characters to ~78 stacked lines, and the pane asked for 1391pt inside
/// a 700pt window with the excess clipped off the *top*. `lineLimit` is what
/// bounds it, because it caps the ideal height whatever width is proposed.
/// `DeviceDetailLayoutTests` measures the property; the limits here are what
/// uphold it, and at any real pane width neither is reached.
struct DeviceHeader: View {
    let device: DeviceRecord

    /// Whether this is the phone builds are delivered to when none is named.
    ///
    /// Passed in rather than read here, still — this view has no business
    /// owning a store. But it is now `device.isDefault`, not a separate
    /// lookup: `--devices` echoes `default_device_udid` back onto each
    /// device's own event, so the fact arrives with the phone it describes.
    ///
    /// That used to be a second channel. `default_device_udid` reached the
    /// GUI only through `SettingsStore`, which loaded lazily — nothing asked
    /// for it until someone visited the Settings pane — so `ContentView` had
    /// to force a launch-time `--settings` read just to keep a fresh window's
    /// device pane from drawing no chip on a phone that *is* the default.
    /// That was a wrong answer standing in for a missing one, worked around
    /// with an extra subprocess at every launch. Carrying the bit on the
    /// device event itself closes the gap instead of racing it: there is no
    /// window where this pane can be open and the answer not yet be here.
    var isDefaultTarget: Bool = false

    /// Mirrors `DevicesStore.isLoading`, so the button can say it is working
    /// rather than just going dead.
    var isRefreshing: Bool = false
    var onRefresh: () -> Void = {}

    /// `ConfigStore.account`: a paid account's header shows Copy UDID as a
    /// button too (`showsCopyUDID`). Nil (not known yet) shows the context
    /// menu's only.
    let account: AccountMode?
    /// Where Copy UDID puts the UDID: the general pasteboard in the app
    /// (`GraftApp`, through `ContentView` and `DeviceDetailView`), a
    /// pasteboard of its own in a test, nil in a test with nothing to copy.
    let pasteboard: NSPasteboard?

    /// The size `DeviceSilhouette`'s own doc comment names for a detail-pane
    /// header, against 14×21 for a sidebar row. Every dimension inside it is a
    /// fraction of this, so the two call sites stay the same drawing.
    private static let silhouetteSize = CGSize(width: 34, height: 52)

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.sectionGap) {
            DeviceSilhouette(productType: device.model, size: Self.silhouetteSize)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: Metrics.controlGap) {
                    Text(device.name)
                        .tightTitle()
                        .lineLimit(1)
                        // The name is user-supplied and can be long enough to
                        // be truncated here, so hovering gets all of it, with
                        // the UDID (D§6.2: it has no cell of its own), and
                        // Copy UDID is a right-click away.
                        .help(Self.nameHelp(device))
                        .contextMenu {
                            Button(Self.copyUDIDLabel) { Self.copyUDID(device, to: pasteboard) }
                        }
                    if isDefaultTarget {
                        // `fixedSize`, so a long name truncates rather than
                        // squeezing the chip: both are `Text` in one HStack,
                        // and without this SwiftUI is free to compress the
                        // label into "Def…". Safe on this one
                        // because the string is a constant — it is unbounded
                        // *user* text under `fixedSize` that blanks this pane.
                        defaultTargetChip.fixedSize()
                    }
                }
                HStack(spacing: Metrics.controlGap) {
                    Text(subtitle)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .lineLimit(1)
                        .help(Self.modelHelp(device))
                    // On the identity line, after the iOS version and the
                    // connection: what developer.apple.com asks for to
                    // register this device, which a paid account does there.
                    // `fixedSize`, as the chip above: a constant, so it
                    // can't push the header, and never "Copy U…".
                    if Self.showsCopyUDID(account: account) {
                        Button(Self.copyUDIDLabel) { Self.copyUDID(device, to: pasteboard) }
                            .controlSize(.small)
                            .fixedSize()
                    }
                }
            }
            Spacer(minLength: Metrics.controlGap)
            // Same reason as the chip: the button shares this row with a name
            // of unknown length, and a Refresh that reads "Refr…" is worse
            // than a name that truncates.
            refreshButton.fixedSize()
        }
    }

    /// `iOS 16.3.1 · USB` (D§6.2): the name above already says which kind
    /// of device this is. The product type ("iPhone14,2") is on the tooltip
    /// (`modelHelp`) for a bug report (2.4): the identifier is jargon on the
    /// page.
    private var subtitle: String { Self.subtitle(device) }

    static func subtitle(_ device: DeviceRecord) -> String {
        "iOS \(device.iosVersion) · \(device.connectionType.rawValue)"
    }

    static func modelHelp(_ device: DeviceRecord) -> String { "Model \(device.model)" }

    /// The name's tooltip: all of a name that may be truncated, and the UDID.
    static func nameHelp(_ device: DeviceRecord) -> String { "\(device.name)\nUDID \(device.udid)" }

    /// The name's context menu item, as the sidebar's row and the Apple TV
    /// page name it, and a paid account's button.
    static let copyUDIDLabel = AddAppleTVSheet.copyUDIDLabel

    /// A paid account registers its devices at developer.apple.com, which
    /// asks for the UDID, so Copy UDID is a visible button there too. A free
    /// Apple ID registers nothing, and keeps the context menu's.
    static func showsCopyUDID(account: AccountMode?) -> Bool { account == .paid }

    /// Copy UDID, from the context menu and the button alike: the device's
    /// UDID on `pasteboard`, and nothing else. Graft registers nothing and
    /// asks nothing of the device here.
    static func copyUDID(_ device: DeviceRecord, to pasteboard: NSPasteboard?) {
        guard let pasteboard else { return }
        Pasteboard.copy(device.udid, to: pasteboard)
    }

    /// The chip on the default device (D§5.3: "Default", in sentence case;
    /// the chip draws it in capitals).
    static let defaultChip = "Default"

    /// Filled with the app's tint rather than drawn like the connection pill
    /// beside it, because this one is a *claim about configuration* — the one
    /// phone a build goes to when nothing else is named — and it should be
    /// findable across a bench of several pages that otherwise look alike.
    ///
    /// Not `labelCaps()`, which is otherwise exactly this typography:
    /// that modifier also fixes the color at `Palette.textMuted`, and muted on
    /// `accentSelect` is 2.5:1. `onAccentMuted` exists for precisely this — see
    /// its doc comment — and carries 5.10:1 on this fill.
    private var defaultTargetChip: some View {
        Text(Self.defaultChip)
            .font(AppFont.label)
            .tracking(0.6)
            .textCase(.uppercase)
            .foregroundStyle(Palette.onAccentMuted)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Palette.accentSelect)
            .clipShape(Capsule())
            .help("Builds are delivered to this device unless another is chosen.")
    }

    /// Re-reads the device list, this phone's vitals, its delivery states and
    /// its LiveContainer — see `DeviceDetailView.refreshAll`. Small, as
    /// Installed apps' List apps is: reading again isn't the page's main
    /// action, and the LiveContainer card's button is the regular size.
    private var refreshButton: some View {
        Button(action: onRefresh) {
            if isRefreshing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Refreshing…")
                }
            } else {
                Symbols.refresh.label("Refresh")
            }
        }
        .controlSize(.small)
        .disabled(isRefreshing)
    }
}
