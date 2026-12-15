import SwiftUI
import UniformTypeIdentifiers

/// Drag-drop target + Choose button + status row for a source IPA.
/// The component is stateless beyond its hover flag; callers pass the
/// currently-cached record (or nil) and an `onPick(URL)` callback.
///
/// The app page shows it only while no IPA is downloaded, without the status
/// row (`IPALine`); Add App shows the file it holds under it.
struct IPADropZone: View {
    let title: String
    let cached: CachedIPARecord?
    let isWorking: Bool
    let onPick: (URL) -> Void
    /// Said beside the spinner while `isWorking`, when the caller knows more
    /// than "busy" — the app page passes "Decrypting…" while the CLI runs an
    /// App Store IPA through UnfairPlay, which takes seconds where a copy takes
    /// none.
    var workingLabel: String? = nil
    /// The "IPA:" line under the drop target, naming the file held. The app
    /// page's own line says that (`IPALine`), so it shows none.
    var showsStatus = true

    @State private var isHovering: Bool = false
    @State private var isShowingPicker: Bool = false
    @State private var localError: String?

    static let dropHere = "Drop an IPA here"
    static let chooseLabel = "Choose IPA…"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Rendered only when there is one. An empty `Text` is not
            // nothing: it reserved a full line box plus this VStack's 8pt of
            // spacing.
            if !title.isEmpty {
                Text(title)
                    .font(AppFont.bodyMedium)
                    .foregroundStyle(Palette.text)
            }
            dropTarget
            if showsStatus {
                statusRow
            }
            if let localError {
                Text(localError)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.danger)
            }
        }
    }

    private var dropTarget: some View {
        HStack(spacing: 10) {
            Symbols.dropIPA.image(size: 18)
                .foregroundStyle(Palette.textDim)
            Text(Self.dropHere)
                .font(AppFont.bodyMedium)
                .foregroundStyle(Palette.text)
            Spacer()
            if isWorking {
                if let workingLabel {
                    Text(workingLabel)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .lineLimit(1)
                }
                ProgressView().controlSize(.small)
            }
            Button(Self.chooseLabel) { isShowingPicker = true }
                .disabled(isWorking)
        }
        .padding(Metrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Metrics.radius)
                .strokeBorder(
                    isHovering ? Palette.accent : Palette.line,
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                )
                .background(
                    RoundedRectangle(cornerRadius: Metrics.radius)
                        .fill(isHovering ? Palette.accent.opacity(0.08) : Color.clear)
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isHovering) { providers in
            localError = nil
            return IPADrop.accept(providers, onPick: onPick, onError: { localError = $0 })
        }
        .fileImporter(
            isPresented: $isShowingPicker,
            allowedContentTypes: [
                UTType(filenameExtension: "ipa") ?? UTType.data,
            ],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { dispatch(url: url) }
            case .failure:
                break  // user canceled or system error; nothing to surface
            }
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        HStack(spacing: 8) {
            Text("IPA:")
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.textDim)
            if let cached, cached.exists {
                Text(cached.filename)
                    .font(AppFont.mono)
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("(\(fileSize(cached.sizeBytes)))")
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
            } else {
                // Not "missing": a new app has none, and that's no fault.
                Text("none")
                    .font(AppFont.mono)
                    .foregroundStyle(Palette.textDim)
            }
            Spacer()
        }
    }

    private func dispatch(url: URL) {
        localError = nil
        if let refusal = IPADrop.refusal(url) {
            localError = refusal
            return
        }
        onPick(url)
    }
}

/// A dropped IPA, for any view that takes one: the drop target above, and
/// the app page's whole IPA section.
enum IPADrop {
    /// Why `url` isn't one to stage, or nil.
    static func refusal(_ url: URL) -> String? {
        url.pathExtension.lowercased() == "ipa" ? nil : "Not an IPA: \(url.lastPathComponent)"
    }

    /// Take one dropped file: `onPick` for an IPA, `onError` for anything
    /// else, on the main queue. False for a drop of several files.
    static func accept(
        _ providers: [NSItemProvider], onPick: @escaping (URL) -> Void, onError: @escaping (String) -> Void
    ) -> Bool {
        guard providers.count == 1, let provider = providers.first else {
            onError(FromIPAText.oneAtATime)
            return false
        }
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
            guard
                let data,
                let url = URL(dataRepresentation: data, relativeTo: nil, isAbsolute: true)
            else { return }
            DispatchQueue.main.async {
                if let refusal = refusal(url) { onError(refusal) } else { onPick(url) }
            }
        }
        return true
    }
}
