import SwiftUI

/// The IPA in B's card (D§6.1 set 2): the version large, "86.2 MB · App
/// Store: up to date" under it, then Replace IPA…, Export IPA…, Save IPA…
/// and ⋯, the App Store's row, and the warning about the files Export and
/// Save write.
///
/// It draws what `IPALine` is given, the facts and the buttons' wiring, in
/// the card's arrangement; `IPALine` keeps its own, one line. With no IPA
/// there's no version to show, so it's `IPALine` as it is: the drop target
/// and Choose IPA….
struct IPACard: View {
    let line: IPALine

    /// The words under the version: the size, and the App Store's part.
    /// `IPALine.summary`'s, after the version.
    static func detail(_ cached: CachedIPARecord, storePart: String?) -> String {
        [fileSize(cached.sizeBytes), storePart]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        if let cached = line.cached, cached.exists {
            card(cached)
        } else {
            line
        }
    }

    private func card(_ cached: CachedIPARecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(cached.version)
                        .tightTitle()
                        .lineLimit(1)
                    if let heldChip = line.heldChip {
                        TagChip(label: heldChip)
                    }
                }
                HStack(spacing: Metrics.controlGap) {
                    Text(Self.detail(cached, storePart: line.storePart))
                        .font(AppFont.mono)
                        .foregroundStyle(Palette.textMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let progress = line.progress {
                        ProgressView().controlSize(.small)
                        Text(progress)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.textDim)
                            .lineLimit(1)
                    }
                }
            }
            // The file's name, and what the App Store check said beyond the
            // line, as on `IPALine`.
            .help([cached.filename, line.storeDetail].compactMap { $0 }.joined(separator: "\n"))
            buttons
            if let appStore = line.appStore {
                appStore
            }
            Text(IPALine.warning)
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.textDim)
                .fixedSize(horizontal: false, vertical: true)
            if line.platform == .tvos {
                Text(IPALine.appleTVNote)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// `IPALine`'s buttons, wired as it wires them, on a line of their own:
    /// Export IPA… and Save IPA… beside Replace IPA…, one size.
    private var buttons: some View {
        HStack(spacing: Metrics.controlGap) {
            Button(IPALine.replaceLabel, action: line.onReplace)
                .fixedSize()
                .disabled(line.isBusy || line.replaceDisabled)
                .help(IPALine.replaceHelp(line.platform))
            if let onExport = line.onExport {
                Button(AppDetailView.exportLabel, action: onExport)
                    .fixedSize()
                    .disabled(line.exportDisabled)
                    .help(line.exportHelp)
            }
            if let onSave = line.onSave {
                SaveIPAButton(isSaving: line.isSaving, disabled: line.saveDisabled, help: SaveIPA.help, action: onSave)
            }
            if let more = line.more {
                more
            }
        }
    }
}
