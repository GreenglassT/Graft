import SwiftUI

/// The app pane's update line (spec 4.2, D§6.1 item 5), under the header:
/// "Update available: App Store 4.2.0 · 1 tweak · for iPhone 15 Pro and
/// iPad mini" and Update… right after it, at the regular size, where it's seen
/// beside what it updates (under the headline when the two don't fit on one
/// line, `headlineAndUpdate`), with notes for a newer version this Mac can't get and
/// for a device block, which is advisory (review S3). The headline names the
/// devices a new build installs on; under it, each device it waits for (spec
/// §11.3), with a menu holding **Stop updating <app> on <device>**, and, when
/// a device is chosen for the next Build & Install only, that Update doesn't
/// use it (`pickNote`). An install only offered (spec §11.1) has
/// a Build & Install per device it's offered on, to that device. What it says is `AppUpdateText.paneLine`'s.
///
/// Every sentence here has a `lineLimit`, as the headline always had. The
/// line is above the pane's scroll view, and the split view works out the
/// pane's minimum height at no width at all, where a `Text` under
/// `.fixedSize(horizontal: false, vertical: true)` stands one character to a
/// line: unbounded, the kept App Store change's 85 characters (2.4 F1) were
/// 1,001 pt tall, the pane asked for 1,172 pt in a 780 pt window, its top
/// was laid out above the window's, and the window's minimum, which follows
/// its content's, went past the screen's height. A device the update waits
/// for, or a readiness note, did the same since 2.3
/// (`AppUpdateViewsTests`, the window's height). Four lines hold the longest
/// the CLI writes (a Developer Mode block, ~190 characters) at the narrowest
/// pane; a longer note keeps its whole text in its tooltip.
struct AppUpdateLine: View {
    let line: AppUpdateText.PaneLine
    /// The button waits: the busy slot is held, or this app's own Get, tweak
    /// update or build refusal stands in the way (`AppDetailView`, review S9).
    let isBusy: Bool
    /// The button's tooltip (`AppUpdateText.buttonHelp`).
    var help: String?
    /// A Stop updating the CLI refused, said under the line.
    var failure: String? = nil
    /// Stop updating waits: an update runs, or another drop does.
    var stopUpdatingDisabled = false
    /// Stop updating on the device with this udid.
    var onStopUpdating: (String) -> Void = { _ in }
    /// Why the device with this udid can't take a Build & Install now
    /// ("… isn't connected"), or nil: its offered install waits, saying so.
    var offeredBlock: (String) -> String? = { _ in nil }
    /// An offered install's press: Build & Install to its device.
    var onInstallOffered: (AppUpdateText.PaneLine.Offered) -> Void = { _ in }
    /// Open App Store settings, for a note that says to set up the App
    /// Store (B5).
    var onOpenSettings: () -> Void = {}
    /// A device is chosen for the next Build & Install only: the line says
    /// Update doesn't use it (`pickNote`), which was only in a tooltip.
    var hasPick = false
    let onUpdate: () -> Void

    /// Whether the line wears the update mark: only an update. A line of
    /// notes alone (a newer version this Mac can't get, or a refusal) is
    /// information, and its arrow was there for good (B8).
    static func showsMark(_ line: AppUpdateText.PaneLine) -> Bool {
        line.headline != nil
    }

    /// The most lines a sentence under the headline takes (see above).
    static let lineLimit = 4

    /// Under the headline while a device is chosen for one build.
    static let pickNote = "Update doesn't use the device chosen for the next build."

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
            if Self.showsMark(line) {
                Symbols.updateAvailable.image(size: 11)
                    .foregroundStyle(Palette.accent)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                if line.headline != nil || line.action != nil {
                    headlineAndUpdate
                }
                if hasPick, line.action != nil {
                    Text(Self.pickNote)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textMuted)
                        .lineLimit(Self.lineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(line.notes, id: \.self) { note in
                    Text(note)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .lineLimit(Self.lineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(note)
                }
                ForEach(line.waiting) { waiting in
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(waiting.sentence)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.textDim)
                            .lineLimit(Self.lineLimit)
                            .fixedSize(horizontal: false, vertical: true)
                        Menu {
                            Button(waiting.stopTitle) { onStopUpdating(waiting.udid) }
                                .disabled(stopUpdatingDisabled)
                        } label: {
                            // A Label, not the glyph with `.accessibilityLabel`:
                            // a Menu's name comes from its label (`BuildsView`).
                            Label { Text(AppUpdateText.waitingMenuName(device: waiting.deviceName)) } icon: {
                                Symbols.rowMenu.image
                            }
                            .labelStyle(.iconOnly)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help(waiting.stopTitle)
                    }
                }
                if let failure {
                    Text(failure)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.warn)
                        .lineLimit(Self.lineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(failure)
                }
            }
            Spacer(minLength: Metrics.controlGap)
            if line.opensSettings {
                Button(SettingsRow.appStoreGroup.openLabel, action: onOpenSettings)
                    .controlSize(.small)
            }
            if !line.offered.isEmpty {
                VStack(alignment: .trailing, spacing: 4) {
                    ForEach(line.offered) { offered in
                        let block = offeredBlock(offered.udid)
                        // Its title names the device, so VoiceOver hears it too.
                        Button(offered.title) { onInstallOffered(offered) }
                            .controlSize(.small)
                            .disabled(isBusy || block != nil)
                            .help(block ?? offered.help)
                    }
                }
            }
        }
    }

    /// The headline, then Update… right after it, at the regular size: on
    /// the headline's line while the headline fits there on one line,
    /// otherwise under it, at its left edge, with the headline wrapping in
    /// the line's whole width. The headline is never cut short to make
    /// room for the button.
    @ViewBuilder
    private var headlineAndUpdate: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
                headlineText.fixedSize()
                updateButton
            }
            VStack(alignment: .leading, spacing: 4) {
                headlineText
                    .fixedSize(horizontal: false, vertical: true)
                updateButton
            }
        }
    }

    /// The headline (two lines at most, its whole text in its tooltip).
    @ViewBuilder
    private var headlineText: some View {
        if let headline = line.headline {
            Text(headline)
                .font(AppFont.body)
                .foregroundStyle(Palette.text)
                .lineLimit(2)
                .help(headline)
        }
    }

    /// Update…, which opens the confirmation; waits while `isBusy`.
    @ViewBuilder
    private var updateButton: some View {
        if let action = line.action {
            Button(action.title, action: onUpdate)
                .disabled(isBusy)
                .help(help ?? action.title)
        }
    }
}
