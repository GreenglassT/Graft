import SwiftUI

/// "Free Apple ID through Xcode" (spec §5.2): the row's name and whether
/// it's Ready or Needs setup, the same-Apple-ID line under it (§5.7a), and
/// the six setup rows, top to bottom, one line each: a check mark, or what
/// to do with its action as a link on the row. A row waiting on one above
/// it has an empty circle and says what to do, dimmed, with no link.
/// Choosing among Xcode's free teams is a picker on that row, by team ID
/// alone, and once it passes, the row names the team in use. Where the rows
/// don't show once Ready (Settings), the line under Ready names it.
///
/// Shown above pairing in Add Apple TV, on a free Apple ID's TV page in
/// place of the developer-portal steps, and in Settings › Apple TV. Each
/// reads the store again as it appears (at most once every 5 s for a TV,
/// `XcodeTVStore.refresh`), and the window does as it comes forward.
///
/// The labels and fixes are the CLI's words, as sent, but for the
/// `tv-in-graft` row's step inside Add Apple TV, which is that sheet's own
/// pairing (`pairsHere`). A label wraps to two lines at most, and a step
/// shows whole, up to `stepLineLimit` lines; each has the whole of it in
/// its tooltip too (C9). A link opens Xcode or its page in the Mac App
/// Store; nothing does the step for the person. The `add-apple-tv` row has
/// none: where it can show, in Settings › Apple TV, Add Apple TV… is the
/// row's own button, just above.
struct XcodeTVChecklistView: View {
    @ObservedObject var store: XcodeTVStore
    /// The Apple TV the rows are about; nil for the default one.
    let tv: String?
    /// Whether the rows show once every one is ok: on the TV page and in
    /// Add Apple TV they do, as six check marks; Settings says Ready alone.
    var rowsWhenReady = true
    /// In Add Apple TV, which pairs the TV itself, under the checklist: the
    /// `tv-in-graft` row says to pair it there (`fix(_:pairsHere:)`).
    var pairsHere = false

    /// The most lines a row's step wraps to. The longest, Xcode's pairing
    /// how-to (spec §11.6), takes 4 in Add Apple TV, and 10 on a row with
    /// Open Xcode beside it in Settings › Apple TV, at the window's minimum
    /// width beside the widest sidebar. That sentence is the one a new user
    /// needs most, so it shows whole at every width the window allows.
    static let stepLineLimit = 12

    /// The team the picker shows chosen while its save runs.
    @State private var choosing: String?
    /// Why the last pick wasn't saved, in the CLI's words, under the picker
    /// (as Settings' at-once writes say theirs, `AtOnceFailureLine`).
    @State private var chooseFailure: String?

    /// The same-Apple-ID warning, when Xcode's team is the one behind the
    /// person's LiveContainer; nil otherwise, and before the first answer.
    static func sameAppleIDLine(_ status: XcodeTVStatus?) -> String? {
        status?.sameAppleID == true ? XcodeTVText.sameAppleID : nil
    }

    /// The step a row shows: the CLI's, except the `tv-in-graft` row's where
    /// the sheet pairs the TV itself (`pairsHere`). There the CLI's step ("…
    /// choose Add Apple TV… in Settings › Apple TV", or choose a Default
    /// Apple TV) points out of the sheet, while the TV the sheet asks about
    /// is the one it pairs, just below.
    static func fix(_ row: XcodeTVRow, pairsHere: Bool) -> String? {
        guard pairsHere, row.key == XcodeTVRow.tvInGraft, !row.ok, row.fix != nil else { return row.fix }
        return XcodeTVText.pairBelow
    }

    /// A row's mark: a check mark once it's ok, an empty circle while it
    /// waits on a row above it, and ⚠ while it's to do.
    enum Mark: Equatable {
        case done, waiting, toDo

        /// What VoiceOver says for it.
        var accessibilityLabel: String {
            switch self {
            case .done: return "Done"
            case .waiting: return XcodeTVText.waitingMark
            case .toDo: return "To do"
            }
        }
    }

    static func mark(for row: XcodeTVRow) -> Mark {
        if row.ok { return .done }
        return row.waits ? .waiting : .toDo
    }

    /// The step's color: muted on a row to do, dim on one that waits for a
    /// row above it, as its label is.
    static func fixColor(_ row: XcodeTVRow) -> Color {
        row.waits ? Palette.textDim : Palette.textMuted
    }

    /// The link on a row to do, named for what it opens, or nil: none on a
    /// row that's ok or waits, and none for an action with no link
    /// (`XcodeTVText.linkLabel`).
    static func link(for row: XcodeTVRow) -> String? {
        guard !row.ok, !row.waits, row.fix != nil, let action = row.action else { return nil }
        return XcodeTVText.linkLabel(action)
    }

    /// The dim line under the free Apple ID row once it passes: the team in
    /// use, by team ID (`XcodeTVStatus.teamID`); nil on every other row, and
    /// with no team.
    static func teamLine(_ row: XcodeTVRow, teamID: String?) -> String? {
        guard row.key == XcodeTVRow.appleID, row.ok, let teamID, !teamID.isEmpty else { return nil }
        return XcodeTVText.usesTeam(teamID)
    }

    /// The same dim line under Ready, where the rows don't show once the
    /// setup is ready (`rowsWhenReady` false: Settings › Apple TV), so the
    /// team in use is still named, by team ID alone. Nil before Ready, with
    /// no team, and where the rows show, since the free Apple ID row names
    /// it there.
    static func readyTeamLine(_ status: XcodeTVStatus?, rowsWhenReady: Bool) -> String? {
        guard !rowsWhenReady, XcodeTVStore.isReady(status), let teamID = status?.teamID, !teamID.isEmpty else {
            return nil
        }
        return XcodeTVText.usesTeam(teamID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if let line = Self.readyTeamLine(store.status, rowsWhenReady: rowsWhenReady) {
                Text(line)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .lineLimit(1)
                    .help(line)
            }
            if let line = Self.sameAppleIDLine(store.status) {
                Text(line)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.warn)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(line)
            }
            AtOnceFailureLine(text: store.saveFailure)
            AtOnceFailureLine(text: store.checkFailure)
            if let status = store.status, rowsWhenReady || !store.isReady {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(status.rows) { row in
                        rowView(row, teamID: status.teamID, teams: status.teamChoices)
                    }
                }
            }
        }
        .task(id: tv) { await store.refresh(tv: tv) }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
            Text(XcodeTVText.title)
                .font(AppFont.bodyMedium)
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .help(XcodeTVText.title)
            if store.status != nil {
                Text(XcodeTVText.state(ready: store.isReady))
                    .font(AppFont.monoSmall)
                    .foregroundStyle(store.isReady ? Palette.success : Palette.warn)
            } else {
                ProgressView().controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func rowView(_ row: XcodeTVRow, teamID: String?, teams: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            mark(row)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.label)
                    .font(AppFont.body)
                    .foregroundStyle(row.waits ? Palette.textDim : Palette.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(row.label)
                if let fix = Self.fix(row, pairsHere: pairsHere) {
                    Text(fix)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Self.fixColor(row))
                        .lineLimit(Self.stepLineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(fix)
                }
                if let line = Self.teamLine(row, teamID: teamID) {
                    Text(line)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .lineLimit(1)
                        .help(line)
                }
                if row.action == .chooseTeam, !row.ok, !teams.isEmpty {
                    teamPicker(teams)
                }
            }
            Spacer(minLength: Metrics.controlGap)
            if let action = row.action, let label = Self.link(for: row) {
                Button(label) { store.open(action) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Palette.accent)
                    .controlSize(.small)
                    .fixedSize()
            }
        }
    }

    @ViewBuilder
    private func mark(_ row: XcodeTVRow) -> some View {
        let shown = Self.mark(for: row)
        switch shown {
        case .done:
            Symbols.ok.image(size: 11)
                .foregroundStyle(Palette.success)
                .accessibilityLabel(shown.accessibilityLabel)
        case .waiting:
            Circle()
                .strokeBorder(Palette.textDim, lineWidth: 1)
                .frame(width: 10, height: 10)
                .accessibilityLabel(shown.accessibilityLabel)
        case .toDo:
            Symbols.attention.image(size: 11)
                .foregroundStyle(Palette.warn)
                .accessibilityLabel(shown.accessibilityLabel)
        }
    }

    /// Xcode's free teams, by team ID alone: a pick saves it at once
    /// (`--xcode-tv-team`), and a refusal is said under the picker.
    private func teamPicker(_ teams: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(XcodeTVText.teamPickerLabel, selection: Binding(
                get: { choosing },
                set: { team in if let team { choose(team) } }
            )) {
                ForEach(teams, id: \.self) { team in
                    Text(team).font(AppFont.mono).tag(Optional(team))
                }
            }
            .controlFill()
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .disabled(choosing != nil)
            AtOnceFailureLine(text: chooseFailure)
        }
    }

    private func choose(_ team: String) {
        choosing = team
        chooseFailure = nil
        Task { @MainActor in
            do {
                try await store.chooseTeam(team)
            } catch {
                chooseFailure = error.localizedDescription
            }
            choosing = nil
        }
    }
}
