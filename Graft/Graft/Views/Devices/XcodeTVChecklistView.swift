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
/// `XcodeTVStore.refresh`), and the window does as it comes forward. Each
/// draws its own TV's answer, checking until it lands (`shown`). A check
/// that failed has Try again beside the title, in place of the spinner when
/// there's no answer, and so does the row whose device list couldn't be
/// read (`headerState`, `offersTryAgain`, `XcodeTVRow.asksToTryAgain`): it
/// checks again at once.
///
/// The labels and fixes are the CLI's words, as sent, but for the
/// `tv-in-graft` row's step inside Add Apple TV, which is that sheet's own
/// pairing (`pairsHere`), and the rows about a TV there before it has
/// paired, which would be another TV's (`rowsBeforePairing`). A label wraps
/// to two lines at most, and a step shows whole, up to `stepLineLimit`
/// lines; each has the whole of it in its tooltip too (C9). A link opens
/// Xcode or its page in the Mac App Store; nothing does the step for the
/// person. The `add-apple-tv` row has none: where it can show, in Settings ›
/// Apple TV, Add Apple TV… is the row's own button, just above.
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
    /// choose Add Apple TV… in Settings › Apple TV") points out of the sheet,
    /// while the TV the sheet asks about is the one it pairs, just below. A
    /// row asking for a Default Apple TV keeps the CLI's step: pairing
    /// another TV doesn't choose one.
    static func fix(_ row: XcodeTVRow, pairsHere: Bool) -> String? {
        guard pairsHere, row.key == XcodeTVRow.tvInGraft, !row.ok, row.fix != nil, !row.asksForDefaultTV else {
            return row.fix
        }
        return XcodeTVText.pairBelow
    }

    /// What the checklist draws for its TV: the answer, its rows as shown,
    /// and whether the header says Ready.
    struct Shown: Equatable {
        let status: XcodeTVStatus
        let rows: [XcodeTVRow]
        let ready: Bool
    }

    /// What it draws, from `tv`'s own answer, or nil while that one hasn't
    /// landed: the header's checking spinner then, with no rows, never
    /// another TV's answer. In Add Apple TV before it has paired
    /// (`pairsHere`, no `tv` yet), the default's answer without another TV's
    /// rows (`rowsBeforePairing`). Ready only with every row shown ok.
    static func shown(_ store: XcodeTVStore, tv: String?, pairsHere: Bool) -> Shown? {
        guard let status = store.status(for: tv) else { return nil }
        let rows = pairsHere && tv == nil ? rowsBeforePairing(status.rows) : status.rows
        return Shown(status: status, rows: rows, ready: XcodeTVStore.isReady(status) && rows.allSatisfy(\.ok))
    }

    /// What the header shows beside the title.
    enum HeaderState: Equatable {
        /// The spinner: the answer is on its way, a failed check is being
        /// tried again, or a ready answer's team is being saved.
        case checking
        case ready
        case needsSetup
        /// The check failed with no answer to show, and none is running: no
        /// spinner, the failure line under it, and Try again.
        case failed
    }

    /// The header's state for `tv`, by the store's readiness for it
    /// (`XcodeTVStore.readiness(for:)`): with no answer, checking, or failed
    /// once a check failed and none is running. With one, Ready only with
    /// every row shown ok (`shown`), and checking while a ready answer's
    /// team is saved, never Needs setup over six check marks.
    static func headerState(_ store: XcodeTVStore, tv: String?, shown: Shown?) -> HeaderState {
        let readiness = store.readiness(for: tv)
        guard let shown else { return readiness == .needsSetup ? .failed : .checking }
        if shown.ready { return .ready }
        return readiness == .checking ? .checking : .needsSetup
    }

    /// Whether Try again shows in the header: `tv`'s last check failed, and
    /// none is running. With no answer that's the failed state; with an
    /// older one, its rows stay under the failure line.
    static func offersTryAgain(_ store: XcodeTVStore, tv: String?) -> Bool {
        store.checkFailure(for: tv) != nil && !store.isChecking(tv)
    }

    /// Add Apple TV's rows before it has paired. The TV it adds isn't one
    /// Graft has, so an answer that names a TV (its `tv-in-graft` row ok: the
    /// default, or the only one paired) has that TV's rows. Those three say
    /// to pair below, the first to do and the two after it waiting on it.
    /// The rows about Xcode and its Apple ID are the answer's. An answer
    /// that names no TV (none paired yet, or several and no default)
    /// describes none, so its rows are its own.
    static func rowsBeforePairing(_ rows: [XcodeTVRow]) -> [XcodeTVRow] {
        guard rows.contains(where: { $0.key == XcodeTVRow.tvInGraft && $0.ok }) else { return rows }
        return rows.map { row in
            guard XcodeTVRow.tvKeys.contains(row.key) else { return row }
            let first = row.key == XcodeTVRow.tvInGraft
            return XcodeTVRow(key: row.key, ok: false, waits: !first, label: row.label, fix: XcodeTVText.pairBelow,
                              action: first ? .addAppleTV : nil)
        }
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
        let shown = Self.shown(store, tv: tv, pairsHere: pairsHere)
        let state = Self.headerState(store, tv: tv, shown: shown)
        VStack(alignment: .leading, spacing: 6) {
            header(state, tryAgain: Self.offersTryAgain(store, tv: tv))
            if let line = Self.readyTeamLine(shown?.status, rowsWhenReady: rowsWhenReady) {
                Text(line)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .lineLimit(1)
                    .help(line)
            }
            if let line = Self.sameAppleIDLine(shown?.status) {
                Text(line)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.warn)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(line)
            }
            AtOnceFailureLine(text: store.saveFailure)
            AtOnceFailureLine(text: store.checkFailure(for: tv))
            // Where the rows don't show once ready, they don't while its
            // team is saved either.
            if let shown, rowsWhenReady || state == .needsSetup {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(shown.rows) { row in
                        rowView(row, teamID: shown.status.teamID, teams: shown.status.teamChoices)
                    }
                }
            }
        }
        .task(id: tv) { await store.refresh(tv: tv) }
    }

    private func header(_ state: HeaderState, tryAgain: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
            Text(XcodeTVText.title)
                .font(AppFont.bodyMedium)
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .help(XcodeTVText.title)
            switch state {
            case .ready, .needsSetup:
                Text(XcodeTVText.state(ready: state == .ready))
                    .font(AppFont.monoSmall)
                    .foregroundStyle(state == .ready ? Palette.success : Palette.warn)
            case .checking:
                ProgressView().controlSize(.small)
            case .failed:
                EmptyView()
            }
            Spacer(minLength: 0)
            if tryAgain { tryAgainButton }
        }
    }

    /// Checks `tv` again at once, past the 5 s (`XcodeTVStore.refresh`'s
    /// `force`). Off while a check of it runs.
    private var tryAgainButton: some View {
        Button(XcodeTVText.tryAgain) {
            Task { await store.refresh(tv: tv, force: true) }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Palette.accent)
        .controlSize(.small)
        .fixedSize()
        .disabled(store.isChecking(tv))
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
                Button(label) { store.open(action, tv: tv) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Palette.accent)
                    .controlSize(.small)
                    .fixedSize()
            } else if row.asksToTryAgain {
                tryAgainButton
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
                try await store.chooseTeam(team, tv: tv)
            } catch {
                chooseFailure = error.localizedDescription
            }
            choosing = nil
        }
    }
}
