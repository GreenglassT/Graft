import SwiftUI

/// The IPA in one line (D§6.1 items 2–4): "4.1.0 · 86.2 MB · App Store: up to
/// date", with Replace IPA…, Export IPA…, Save IPA… and ⋯, then the App
/// Store's row when it has something to offer, then the warning about the
/// files Export and Save write. The file's name is in the line's tooltip.
///
/// With no IPA it's the drop target instead: "Drop an IPA here" and Choose
/// IPA…. With an IPA, the page's whole IPA section takes a drop
/// (`IPADrop`), so no drop box stands between the line and its buttons.
///
/// An Apple TV app's line has no App Store part and no ⋯: its newer version
/// comes only as a decrypted IPA, which the line under it says.
struct IPALine: View {
    let cached: CachedIPARecord?
    /// "App Store: up to date" (`AppStoreSourceRow.storePart`); nil for an
    /// Apple TV app, whose line has no App Store part.
    var storePart: String? = nil
    /// "Held at 1.2.0", by the version; nil when the app isn't held.
    var heldChip: String? = nil
    /// What the App Store check said beyond the line, for its tooltip.
    var storeDetail: String? = nil
    var platform: AppPlatform = .ios
    /// A get or a drop is replacing the file: Choose IPA… and Replace IPA…
    /// wait.
    var isBusy = false
    /// A drop being staged: said beside a spinner.
    var progress: String? = nil
    /// A file chosen with Choose IPA…, or dropped on the drop target.
    let onPick: (URL) -> Void
    /// Replace IPA…'s press: the page asks for the file.
    var onReplace: () -> Void = {}
    var replaceDisabled = false
    /// Export IPA…; nil draws none.
    var onExport: (() -> Void)? = nil
    var exportDisabled = false
    var exportHelp = AppDetailView.exportHelp
    /// Save IPA…; nil draws none (a CLI that can't save the file).
    var onSave: (() -> Void)? = nil
    var isSaving = false
    var saveDisabled = false
    /// ⋯, the App Store's rarer actions; nil for none.
    var more: AppStoreMoreMenu? = nil
    /// The App Store's row under the line, for a get or a claim; nil for
    /// none.
    var appStore: AppStoreSourceRow? = nil

    static let replaceLabel = "Replace IPA…"
    /// Under the buttons, while an IPA is downloaded (D§6.1 item 3). The
    /// rest of what was said here is in Export IPA…'s and Save IPA…'s
    /// tooltips.
    static let warning = "For your own use. Don't share these files."
    /// Under an Apple TV app's line (D§6.1 item 2).
    static let appleTVNote = "Apple TV apps build from a decrypted IPA. Drop or choose a newer IPA to rebuild."

    /// The line's words: the version, the size, and the App Store's part.
    static func summary(_ cached: CachedIPARecord, storePart: String?) -> String {
        [cached.version, fileSize(cached.sizeBytes), storePart]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// What follows the version when a chip sits beside it.
    static func rest(_ cached: CachedIPARecord, storePart: String?) -> String {
        "· " + [fileSize(cached.sizeBytes), storePart].compactMap { $0 }.joined(separator: " · ")
    }

    static func replaceHelp(_ platform: AppPlatform) -> String {
        platform == .tvos
            ? "Choose a newer decrypted IPA, then build the app again"
            : "Choose another decrypted IPA for builds to use"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let cached, cached.exists {
                line(cached)
            } else {
                HStack(spacing: Metrics.controlGap) {
                    IPADropZone(title: "", cached: nil, isWorking: isBusy, onPick: onPick,
                                workingLabel: progress, showsStatus: false)
                    if let more {
                        more
                    }
                }
            }
            if let appStore {
                appStore
            }
            if let cached, cached.exists {
                Text(Self.warning)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if platform == .tvos {
                Text(Self.appleTVNote)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func line(_ cached: CachedIPARecord) -> some View {
        HStack(spacing: Metrics.controlGap) {
            Group {
                if let heldChip {
                    HStack(spacing: 6) {
                        Text(cached.version)
                        TagChip(label: heldChip)
                        Text(Self.rest(cached, storePart: storePart))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                } else {
                    Text(Self.summary(cached, storePart: storePart))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .font(AppFont.mono)
            .foregroundStyle(Palette.text)
            .help([cached.filename, storeDetail].compactMap { $0 }.joined(separator: "\n"))
            if let progress {
                ProgressView().controlSize(.small)
                Text(progress)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .lineLimit(1)
            }
            Spacer(minLength: Metrics.controlGap)
            Button(Self.replaceLabel, action: onReplace)
                .fixedSize()
                .disabled(isBusy || replaceDisabled)
                .help(Self.replaceHelp(platform))
            if let onExport {
                Button(AppDetailView.exportLabel, action: onExport)
                    .fixedSize()
                    .disabled(exportDisabled)
                    .help(exportHelp)
            }
            if let onSave {
                SaveIPAButton(isSaving: isSaving, disabled: saveDisabled, help: SaveIPA.help, action: onSave)
            }
            if let more {
                more
            }
        }
    }
}
