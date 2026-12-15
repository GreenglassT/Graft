import SwiftUI

/// One connected phone, as it appears in the sidebar.
///
/// Close kin to `AppSidebarRow` on purpose — a small graphic, a name, a quiet
/// second line, a dot — because both are destinations in the same column and a
/// row that looked like a different kind of object would read as a different
/// list. The graphic is `DeviceSilhouette` rather than an icon: a bench with two
/// phones is told apart by shape before either name is read, and the same
/// drawing appears at 34×52 in `DeviceHeader` so the row and the pane it opens
/// are visibly the same phone.
///
/// **Every string here is bounded to one line, and that is not tidiness.** A
/// device name is whatever the user typed into Settings on the phone, so it is
/// unbounded input — rendered here in a column whose *ideal* width is 260pt.
/// `DeviceDetailLayoutTests` records what an unbounded string did to the pane
/// (1391pt demanded inside a 700pt window, the header clipped off the top), and
/// `SidebarDeviceLayoutTests` measures the same property for this column. The
/// full name is on the tooltip, the same bargain `AppSidebarRow` strikes for a
/// truncated bundle id.
struct DeviceSidebarRow: View {
    let device: DeviceRecord
    /// Drives the quiet text's color, which has to change on the selection
    /// fill rather than stay unreadable on it — `textDim` on `accentSelect` is
    /// 1.09:1. Same handling, and the same reason, as `AppSidebarRow`.
    let isSelected: Bool

    /// The sidebar size `DeviceSilhouette`'s own doc comment names, against
    /// 34×52 for the detail-pane header. Every dimension inside that view is a
    /// fraction of this, so the two call sites are the same drawing.
    private static let silhouetteSize = CGSize(width: 14, height: 21)

    var body: some View {
        HStack(spacing: 8) {
            if device.isAppleTV {
                // No silhouette for an Apple TV (2.6): its symbol.
                Symbols.appleTV.image(size: 13)
                    .foregroundStyle(isSelected ? Palette.onAccentMuted : Palette.textMuted)
                    .frame(width: Self.silhouetteSize.width + 4, height: Self.silhouetteSize.height)
                    .accessibilityHidden(true)
            } else {
                DeviceSilhouette(productType: device.model, size: Self.silhouetteSize)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(AppFont.bodyMedium)
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(device.name)
                subtitleText
                    .font(AppFont.monoSmall)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(Self.subtitleHelp(for: device))
            }
            Spacer(minLength: 4)
            liveDot
        }
        .padding(.vertical, 2)
    }

    /// The second line: the warning alone in orange when there is one, else
    /// the version.
    ///
    /// Orange stays `Palette.warn` on a selected row: no other warning text
    /// in the sidebar switches color on selection (the dots keep `warn` too),
    /// and this adds no color.
    private var subtitleText: Text {
        if let warning = Self.warning(for: device) {
            return Text(warning).foregroundColor(Palette.warn)
        }
        return Text(Self.subtitle(for: device)).foregroundColor(isSelected ? Palette.onAccentMuted : Palette.textDim)
    }

    private static func version(for device: DeviceRecord) -> String {
        device.isAppleTV ? device.osLabel : "iOS \(device.iosVersion)"
    }

    /// What is wrong with the device, for the row to draw in orange: a phone
    /// with no LiveContainer (nil on the record means the scan looked and
    /// found none). Nil when nothing is.
    static func warning(for device: DeviceRecord) -> String? {
        if device.isAppleTV { return nil }
        return device.livecontainerBundleId == nil ? "No LiveContainer" : nil
    }

    /// `iOS 26.1`, or `No LiveContainer` for a phone that cannot take a
    /// LiveContainer delivery.
    ///
    /// The warning replaces the version because the two together are cut
    /// in the 260 pt column ("iOS 16.3.1 · No LiveCo…", measured in
    /// `SidebarDeviceLayoutTests`); the version is on the tooltip.
    ///
    /// A static function so the copy is somewhere a test can read it, the same
    /// reason `DeviceStatStrip`'s cell values and `DeliveryKind.statusLabel` sit
    /// on a type rather than inline in a body.
    ///
    /// LiveContainer is the second fact rather than the model identifier or the
    /// connection type, both of which the pane's own header shows: this row is
    /// where you decide *which phone to push a build to*, and a phone without
    /// LiveContainer cannot take one. `nil` on the record means the scan looked
    /// and found none — not "unknown" — so it is stated as an absence rather
    /// than a dash.
    ///
    /// A phone with LiveContainer shows only its version: the presence is the
    /// normal state. The tooltip carries the bundle ID.
    static func subtitle(for device: DeviceRecord) -> String {
        // No LiveContainer on tvOS; whether it answered instead (2.6).
        if device.isAppleTV, !device.isReachable { return "\(version(for: device)) · \(notReachable)" }
        return warning(for: device) ?? version(for: device)
    }

    /// An Apple TV that didn't answer the listing's browse (2.6).
    static let notReachable = "Not reachable"
    static let notReachableHelp = "Check that the Apple TV is on the same network. An Apple TV in sleep "
        + "may take a few seconds to respond."

    static func subtitleHelp(for device: DeviceRecord) -> String {
        if device.isAppleTV {
            return device.isReachable ? "Paired over Wi-Fi" : notReachableHelp
        }
        return device.livecontainerBundleId.map {
            "LiveContainer is installed on this \(device.kindName): \($0)"
        } ?? "\(version(for: device)). LiveContainer is not installed on this \(device.kindName), "
            + "so LiveContainer delivery isn't available on it."
    }

    /// The row is live: this phone answered the last poll, seconds ago.
    ///
    /// Green rather than the amber `AppSidebarRow` uses, because it means the
    /// opposite thing — that one marks a row needing attention, this one marks
    /// a row that is *there*. Which is worth saying at all only because these
    /// rows come and go on their own: a list that changes under you needs to
    /// look like it is describing hardware rather than remembering it.
    private var liveDot: some View {
        Circle()
            .fill(device.isReachable ? Palette.success : Palette.warn)
            .frame(width: 6, height: 6)
            // A shape with no words: what it means, for VoiceOver too.
            .accessibilityElement()
            .accessibilityLabel(Self.connectedLabel(for: device))
            .help(Self.connectedLabel(for: device))
    }

    /// What the green dot means: the device is connected, and how.
    static func connectedLabel(for device: DeviceRecord) -> String {
        if !device.isReachable { return notReachable }
        return device.connectionType == .usb ? "Connected over USB" : "Connected over the network"
    }
}

/// A phone that answered usbmux and then would not describe itself.
///
/// It is plugged in, paired and on the bus — `--devices` exits 0 and lists the
/// other phones normally — but the lockdown query that reads its name, model
/// and iOS version failed, usually because the phone is locked or has not been
/// trusted. So there is no `DeviceRecord`, no pane to open, and nothing to
/// select: this row is untagged deliberately, and the UDID is all there is to
/// identify it by, because the query that would have produced a name is the one
/// that failed.
///
/// **It has to be said somewhere, or the sidebar lies.** With one phone attached
/// and failing, a Devices section that only listed `devices` would render "No
/// devices connected" and send the user to check a cable that is already fine.
///
/// **Bounded harder than the card it replaces, and that is the point.** This
/// content lived in `DevicesView.undescribableDevices` as a card of prose with
/// `.fixedSize(horizontal: false, vertical: true)` on every line, and in that
/// shape it measured **3413pt** — a locked phone blanked the entire pane while
/// trying to tell you to unlock it. Here every string is one line with the
/// explanation on a tooltip, which cannot grow at all. The `lineLimit`s are the
/// bound; keeping them is not optional, and neither is keeping the CLI's own
/// sentence off the row and on the `help`.
struct UndescribableDeviceRow: View {
    let failure: DeviceErrorRecord
    /// What Graft remembers of this device (`device-seen`, by
    /// `failure.knownUDID`), or nil for one it has never read: a new phone
    /// waiting on Trust.
    var remembered: SeenDeviceRecord? = nil
    /// Mirrors `DevicesStore.isLoading`, so the retry can say it is working
    /// rather than just going dead.
    let isRetrying: Bool
    /// Re-run the full listing. See `SidebarView.retryDeviceListing` for why
    /// the failure of *that* run goes to the app's alert channel.
    let onRetry: () -> Void

    /// The row's second line: what to do (B1). It said "connected, but
    /// couldn't be read", with what to do on the dot's tooltip.
    static let subtitle = "Unlock the device and tap Trust"

    /// The row's first line, never a fragment of a network address (the 2.6
    /// hands-on's F3: a locked Wi-Fi iPhone usbmux listed by its service name,
    /// `<Wi-Fi MAC>@<IPv6 address>`, showed as a run of it):
    /// - the name Graft last saw the device under (`device-seen`);
    /// - else "iPhone (locked)" or "iPad (locked)", when what Graft remembers
    ///   of it says which;
    /// - else its UDID, the one it was seen as or the one usbmux listed;
    /// - else, for a service name no remembered device matches,
    ///   `unnamed`.
    static func title(_ failure: DeviceErrorRecord, remembered: SeenDeviceRecord?) -> String {
        if let name = remembered?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        let model = remembered?.model ?? ""
        if model.hasPrefix("iPhone") { return "iPhone (locked)" }
        if model.hasPrefix("iPad") { return "iPad (locked)" }
        return looksLikeUDID(failure.knownUDID) ? failure.knownUDID : unnamed
    }

    /// The row's name for a device usbmux knows only by its network service
    /// name, which Graft can't tie to a device it has seen: usbmux lists
    /// iPhones and iPads, and the row's subtitle says to unlock it.
    static let unnamed = "iPhone or iPad (locked)"

    /// Letters, digits and dashes, as every UDID is (`00008030-…`, or 40 hex
    /// digits for an older device): never the colons and `@` of a network
    /// address.
    static func looksLikeUDID(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-")
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            // The generic silhouette, which is what an unrecognized product
            // type resolves to — and there is no product type here at all,
            // which is the same amount of knowledge. A plain body with no face
            // detail is truthful about what is not known; see
            // `DeviceSilhouette.Face.generic`.
            DeviceSilhouette(productType: "", size: CGSize(width: 14, height: 21))
                .opacity(0.6)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(failure, remembered: remembered))
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    // From the middle: a UDID's two halves are both
                    // distinguishing, same treatment `AppSidebarRow` gives a
                    // bundle id.
                    .truncationMode(.middle)
                Text(Self.subtitle)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            // The CLI's own sentence about this phone, on the dot rather than
            // in the row. It is the one string here whose length is not ours —
            // and the one somebody pastes into a bug report, which is why the
            // pane's version of this was `textSelection(.enabled)`. A tooltip
            // cannot be selected; the context menu's Copy UDID is what carries
            // that over, since the UDID is the half that identifies the phone.
            Circle()
                .fill(Palette.warn)
                .frame(width: 6, height: 6)
                .help(failure.summary)
            retryButton
        }
        .padding(.vertical, 2)
    }

    /// A way back from this state now, rather than the only one: the poll
    /// reads a device it couldn't read again on every tick
    /// (`DevicesStore.hasMoved`, B1), so unlocking it and tapping Trust shows
    /// within a few seconds. This is for the person who'd rather not wait.
    private var retryButton: some View {
        Button(action: onRetry) {
            Symbols.refresh.image(size: 10)
                .foregroundStyle(Palette.textMuted)
        }
        .buttonStyle(.plain)
        .disabled(isRetrying)
        .help("Read this device again. Unlock the device and tap Trust first.")
        .accessibilityLabel("Read this device again")
    }
}
