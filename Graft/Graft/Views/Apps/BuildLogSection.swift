import SwiftUI

/// The app page's build log (D§6.1 item 6): "Build log" over this session's
/// transcript, shown only while there is one. Otherwise one line: "No builds
/// since Graft opened." with Open in Builds, where the app's saved logs are,
/// or "No builds for this app." for an app never built.
///
/// The panel holds only this session's output, so what the line says depends
/// on the newest history row (`lastBuild`).
struct BuildLogSection: View {
    let lines: [LogLine]
    let lastBuild: BuildRecord?
    let onOpenBuilds: () -> Void

    static let title = "Build log"
    static let openInBuilds = "Open in Builds"
    static let neverBuilt = "No builds for this app."
    static let notThisSession = "No builds since Graft opened."

    /// The line in place of the panel: whether this app has a build on
    /// record at all.
    static func emptyMessage(lastBuild: BuildRecord?) -> String {
        lastBuild == nil ? neverBuilt : notThisSession
    }

    var body: some View {
        if lines.isEmpty {
            HStack(spacing: Metrics.controlGap) {
                Text(Self.emptyMessage(lastBuild: lastBuild))
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textDim)
                if lastBuild != nil {
                    Button(Self.openInBuilds, action: onOpenBuilds)
                        .controlSize(.small)
                }
                Spacer(minLength: 0)
            }
        } else {
            VStack(alignment: .leading, spacing: Metrics.titleGap) {
                SectionTitle(text: Self.title)
                BuildLogPanel(lines: lines)
                    .frame(minHeight: 160)
            }
        }
    }
}
