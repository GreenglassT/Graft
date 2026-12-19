import SwiftUI

/// The app page's status, said once (D§6.1 item 1): one line in
/// `AppStatusLine`'s words, in place of the four summary cells and the
/// Delivery section.
///
/// A Sideload app shows the profile it signs with beside the line. A
/// LiveContainer app ends it with Check device: a Sideload app has nothing on
/// the device to look for, so it has no button. Under the line, an out-of-date
/// app's reasons (the CLI's words, in amber) and what the last Check device
/// said.
///
/// While Build & Install waits, the line says why in place of the status
/// (`wait`), and the status is the line's tooltip. The profile and Check
/// device stay as the status has them. The dot is dim, as the waiting Build &
/// Install's is, but for a missing IPA, whose dot is the attention color
/// (`dotColor`).
///
/// Its inputs are facts the page already holds: the moment, the reasons, the
/// profile, the button. Where the page puts it is the page's business: the
/// build card, under the device row, as a plain line with no card, background
/// or border of its own.
struct AppStatusRow: View {
    let moment: AppStatusLine.Moment
    /// An out-of-date app's reasons (`DeliveryStateRecord.reasonLine`); nil
    /// for none.
    var reasons: String? = nil
    /// The profile a Sideload build signs with (`AppDetailView.profileValue`);
    /// nil shows none.
    var profile: String? = nil
    /// The line's tooltip: the file a LiveContainer build left in Documents
    /// (`fileHelp`). Nil for none.
    var help: String? = nil
    /// Why Build & Install waits (`AppStatusLine.wait`), which the line says
    /// in place of the status; the status is then its tooltip
    /// (`tooltip(status:wait:help:)`). Nil says the status.
    var wait: AppStatusLine.Wait? = nil
    /// Check device, for a LiveContainer app; nil shows no button.
    var checkDevice: CheckDevice? = nil
    /// What the last Check device said, or what it waits for, under the line.
    var notes: [Note] = []

    struct CheckDevice {
        let isChecking: Bool
        let isDisabled: Bool
        let help: String
        let action: () -> Void
    }

    struct Note: Hashable {
        let text: String
        /// A warning, in amber; otherwise dim.
        let warns: Bool
    }

    static let checkDeviceLabel = "Check device"

    /// "Profile: auto", beside the line.
    static func profileLabel(_ value: String) -> String { "Profile: \(value)" }

    /// The status line's tooltip after a LiveContainer build (tone #75).
    static func fileHelp(_ filename: String) -> String {
        "File: \(filename) in LiveContainer's Documents folder."
    }

    /// The line's tooltip: `help`, or while a wait stands in for the status,
    /// the status with `help` under it, so neither is lost.
    static func tooltip(status: String, wait: AppStatusLine.Wait?, help: String?) -> String? {
        guard wait != nil else { return help }
        return [status, help].compactMap { $0 }.joined(separator: "\n")
    }

    /// Where the app stands, in the order the page decides it:
    ///
    ///  1. a build of this app running (`stage`, the CLI's stage name), or an
    ///     update of it;
    ///  2. this session's build that delivered (`delivered`), until an edit
    ///     makes the delivery out of date. While the refresh after the build
    ///     is pending, the record is the one from before it, so an out-of-date
    ///     record doesn't count yet;
    ///  3. a failed build (`failed`), dated by the newest history row;
    ///  4. otherwise the delivery state, dated by its `pushed_at`. An up to
    ///     date one that something has overtaken (`overtaken`: an update is
    ///     available, or the bar's device hasn't the LiveContainer a
    ///     delivery goes into) says when it was delivered, never Up to date.
    static func moment(
        stage: String?, updating: Bool = false,
        delivered: AppStatusLine.Moment?, refreshPending: Bool = false,
        failed: Bool, lastBuild: BuildRecord?,
        delivery: DeliveryStateRecord?, overtaken: Bool = false
    ) -> AppStatusLine.Moment {
        if let stage { return .building(stage: StageName.plain(stage)) }
        if updating { return .building(stage: "Updating") }
        if let delivered, !(delivery?.kind == .stale && !refreshPending) { return delivered }
        if failed { return .failed(at: failedAt(lastBuild)) }
        if overtaken, delivery?.kind == .current { return .overtaken(deliveredAt: delivery?.pushedDate) }
        return .idle(delivery?.kind, deliveredAt: delivery?.pushedDate)
    }

    /// When the newest history row failed, or nil: a row that succeeded
    /// dates nothing about a failure.
    static func failedAt(_ lastBuild: BuildRecord?) -> Date? {
        guard let lastBuild, !lastBuild.success else { return nil }
        return lastBuild.date
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 10) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                line
                if isBuilding {
                    ProgressView().controlSize(.small)
                }
                if let profile {
                    Text(Self.profileLabel(profile))
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: Metrics.controlGap)
                if let checkDevice {
                    checkButton(checkDevice)
                }
            }
            // The CLI's own words, deliberately not paraphrased, and not
            // bounded: a path has nowhere to wrap but here, inside the
            // page's scroll view, which takes its height.
            if let reasons {
                Text(reasons)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.warn)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 18)
            }
            ForEach(notes, id: \.self) { note in
                Text(note.text)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(note.warns ? Palette.warn : Palette.textDim)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 18)
            }
        }
        // A plain line in the build card: the card is its background.
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The status, or why Build & Install waits in its place. It wraps, and
    /// never cuts an app's name: it sits in the page's scroll view, which
    /// takes its height.
    @ViewBuilder
    private var line: some View {
        let status = AppStatusLine.text(moment, now: .now)
        let text = Text(wait.map { AppStatusLine.text($0) } ?? status)
            .font(AppFont.body)
            .foregroundStyle(Palette.text)
            .fixedSize(horizontal: false, vertical: true)
        if let tooltip = Self.tooltip(status: status, wait: wait, help: help) {
            text.help(tooltip)
        } else {
            text
        }
    }

    private func checkButton(_ check: CheckDevice) -> some View {
        Button(action: check.action) {
            if check.isChecking {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking…")
                }
            } else {
                Symbols.device.label(Self.checkDeviceLabel)
            }
        }
        .controlSize(.small)
        .disabled(check.isDisabled)
        .help(check.help)
    }

    private var isBuilding: Bool {
        if case .building = moment { return true }
        return false
    }

    private var dotColor: Color { Self.dotColor(moment, wait: wait) }

    /// The dot beside the line: green only for a delivery that's up to
    /// date, or one this session just made. An overtaken one is dim, as
    /// one with no state is: the update line or the device line beside it
    /// says what's due. While the line says a wait (`wait`), the dot is dim:
    /// a green dot beside "wait for it to finish" would read as "go". The
    /// exception is a missing IPA, the attention color, as Out of date's and
    /// the device line's blocks are: nothing builds until one is added.
    static func dotColor(_ moment: AppStatusLine.Moment, wait: AppStatusLine.Wait? = nil) -> Color {
        if case .noIPA = wait { return Palette.warn }
        if wait != nil { return Palette.textDim }
        switch moment {
        case .building: return Palette.accent
        case .builtLiveContainer, .builtSideload: return Palette.success
        case .failed: return Palette.danger
        case .overtaken: return Palette.textDim
        case let .idle(kind, _):
            switch kind {
            case .current: return Palette.success
            case .stale: return Palette.warn
            case .never, .unknown, nil: return Palette.textDim
            }
        }
    }
}
