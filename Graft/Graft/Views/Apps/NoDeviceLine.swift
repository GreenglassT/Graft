import SwiftUI

/// What the page says with no device to install on (D§6.1 item 9): "No
/// iPhone or iPad connected." and Build without installing, which runs one
/// build with Skip install on. Build options' Skip install toggle stays as
/// it was: that one is for every build of the app until it's cleared.
struct NoDeviceLine: View {
    var platform: AppPlatform = .ios
    /// Build without installing waits for what Build & Install waits for,
    /// a device aside.
    var isDisabled = false
    var help = NoDeviceLine.buildHelp
    let onBuild: () -> Void

    static let buildLabel = "Build without installing"
    static let buildHelp = "Build the IPA once without installing it. Skip install in Build options stays as it is."

    /// The words, by the app's platform: an Apple TV is paired, never plugged in.
    static func text(_ platform: AppPlatform) -> String {
        platform == .tvos ? "Pair an Apple TV in Settings › Apple TV." : "No iPhone or iPad connected."
    }

    var body: some View {
        HStack(spacing: Metrics.controlGap) {
            Text(Self.text(platform))
                .font(AppFont.body)
                .foregroundStyle(Palette.textMuted)
                .lineLimit(1)
                .truncationMode(.tail)
            Button(Self.buildLabel, action: onBuild)
                .buttonStyle(.borderless)
                .foregroundStyle(Palette.accent)
                .controlSize(.small)
                .fixedSize()
                .disabled(isDisabled)
                .help(help)
        }
    }
}
