import SwiftUI

/// The app page's Tweaks section (D§6.1 item 10): "Tweaks · 2" with Attach…,
/// then a row per attached tweak, each with its detach control; "No tweaks
/// attached." when there are none.
///
/// Its inputs are the rows (`attachedTweaks`, the app's filenames joined
/// against the tweak library), why Attach… is off (an Apple TV app), the
/// last error, and what the two buttons do. The Attach sheet is the page's.
struct TweaksSection: View {
    let tweaks: [AttachedTweak]
    /// Why Attach… is off, or nil (`AppDetailView.attachRefusal`).
    var refusal: String? = nil
    /// What the last detach, or the library's load, said went wrong.
    var error: String? = nil
    let onAttach: () -> Void
    let onDetach: (String) -> Void
    var onDismissError: () -> Void = {}

    static let empty = "No tweaks attached."
    static let attachLabel = "Attach…"
    static let attachHelp = "Attach tweaks from your tweak library"

    /// "Tweaks · 2": the heading carries the count.
    static func title(count: Int) -> String { "Tweaks · \(count)" }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.titleGap) {
            HStack {
                SectionTitle(text: Self.title(count: tweaks.count))
                Spacer()
                Button(action: onAttach) {
                    Symbols.add.label(Self.attachLabel)
                }
                .controlSize(.small)
                .disabled(refusal != nil)
                .help(refusal ?? Self.attachHelp)
            }
            if let refusal, tweaks.isEmpty {
                Text(refusal)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
            } else if tweaks.isEmpty {
                Text(Self.empty)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
            } else {
                VStack(spacing: 4) {
                    ForEach(tweaks) { tweak in row(tweak) }
                }
            }
            if let error {
                ErrorBanner(message: error, onDismiss: onDismissError)
            }
        }
    }

    private func row(_ tweak: AttachedTweak) -> some View {
        HStack(spacing: 10) {
            // The app's tweak glyph, the same one the sidebar's Tweaks row
            // uses, at 14pt: at 12 in `textDim` it was the faintest mark on a
            // row whose identity it carries.
            Symbols.tweak.image(size: 14)
                .foregroundStyle(Palette.textDim)
            VStack(alignment: .leading, spacing: 2) {
                // The name and version out of the .deb's own control stanza;
                // a filename only for a .deb the CLI couldn't read, set in
                // mono so it reads as one.
                Text(tweak.displayName)
                    .font(tweak.isUnnamed ? AppFont.mono : AppFont.bodyMedium)
                    .foregroundStyle(Palette.text)
                    // One line each, and that's load-bearing: these rows sit
                    // inside the page's `ScrollView`, which passes their
                    // width demand straight out to the window, and a name or
                    // an author is whatever the packager typed.
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let detail = tweak.detailLine {
                    Text(detail)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                // The file line, only where it differs from the name and two
                // rows' headlines can't be told apart (`filenameLine`).
                // Truncated from the middle: what tells two builds of one
                // tweak apart is the version in the middle of the name.
                if let filename = tweak.filenameLine {
                    HStack(spacing: 5) {
                        Marks.debPackage.image(size: 11)
                        Text(filename)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                }
            }
            Spacer()
            Button {
                onDetach(tweak.filename)
            } label: {
                Symbols.detach.image(size: 14)
                    .foregroundStyle(Palette.textDim)
            }
            .buttonStyle(.plain)
            // The file, not the tweak: for a named row this tooltip is where
            // the filename went, to match the page against config.yaml or a
            // build log. A row two headlines can't tell apart puts its
            // filename on screen instead (`filenameLine`).
            .help("Detach \(tweak.filename)")
            .accessibilityLabel("Detach \(tweak.displayName)")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Palette.surface.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: Metrics.radius))
    }

    /// One row of the attached list: the filename `config.yaml` carries, and
    /// whatever the library knows about the file it names.
    ///
    /// `record` is nil both for a .deb the CLI could not parse and for the
    /// moment before the library load lands. Neither is an error: the
    /// filename is the identity `config.yaml`, the build log and the CLI use.
    struct AttachedTweak: Identifiable {
        let filename: String
        let record: TweakRecord?
        /// Whether another row renders the same headline. Decided by the
        /// join, because it is a property of the list; see `filenameLine`.
        let sharesHeadline: Bool

        var id: String { filename }

        /// The headline: the tweak's own name where the library has one.
        var displayName: String { record?.displayName ?? filename }

        /// `1.2.3 · Tweaks · someone`, or nil when there is nothing to say.
        var detailLine: String? { record?.detailLine }

        /// Whether the headline is a filename rather than a name, which
        /// decides the face it is set in: mono reads as a filename.
        var isUnnamed: Bool { record?.name == nil }

        /// The filename, on screen, for the rows that need it there: two
        /// attached rows sharing a headline, in front of a control that
        /// removes something. Never for an unnamed row, whose headline is the
        /// filename already: the file line shows only when it differs from
        /// the name.
        var filenameLine: String? {
            guard sharesHeadline, !isUnnamed else { return nil }
            return filename
        }
    }

    /// Join the app's attached filenames against the tweak library.
    ///
    /// The app's list is the side iterated: `config.yaml` decides which rows
    /// exist and their order, and the library is a directory that may hold
    /// fifty other .debs. A filename with no matching record keeps its row
    /// and falls back to itself rather than disappearing.
    static func attachedTweaks(_ filenames: [String], from library: [TweakRecord]) -> [AttachedTweak] {
        // Indexed rather than searched per row; `uniquingKeysWith` because
        // two records under one filename would be a CLI defect, not this
        // page's to crash on.
        let byFilename = Dictionary(library.map { ($0.filename, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = filenames.map {
            AttachedTweak(filename: $0, record: byFilename[$0], sharesHeadline: false)
        }
        // A second pass over the rows: whether a headline identifies a row
        // is a question about the other rows on this page.
        let headlines = Dictionary(rows.map { ($0.displayName, 1) }, uniquingKeysWith: +)
        return rows.map {
            AttachedTweak(filename: $0.filename, record: $0.record,
                          sharesHeadline: headlines[$0.displayName, default: 0] > 1)
        }
    }
}
