import SwiftUI

/// A hidden Open with JIT session, as one line on its app's pane (spec §7.2:
/// "a wait can last as long as a game"): what it's doing, Show, and Stop.
/// Its Stop asks, when it asks, at window level (`JITStopQuestion`).
///
/// One container to VoiceOver, holding the line and two buttons it presses
/// one at a time (`.contain`). Combined, the three read as one button named
/// for the line and Show, and Stop couldn't be reached at all.
struct JITSessionLine: View {
    @ObservedObject var store: JITStore
    let session: JITStore.Session

    var body: some View {
        HStack(spacing: Metrics.controlGap) {
            Text(JITStore.endingLine(session) ?? JITStore.progressLine(session))
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.textDim)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            Button("Show") { store.show() }.controlSize(.small)
            if session.ending == nil {
                Button("Stop") { store.stop() }.controlSize(.small).disabled(session.stopRequested)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
