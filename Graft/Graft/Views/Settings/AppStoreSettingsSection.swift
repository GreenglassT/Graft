import SwiftUI

/// Settings › App Store: whether this Mac can download and decrypt App Store
/// apps.
///
/// Two rows (D§6.3) — the sign-in, ipatool's ("Signed in · name@example.com",
/// and the 2.8.1 warning), and Decrypt downloads, UnfairPlay's ("set up", and
/// why a model can't be used) — with each tool's version on its row's
/// tooltip, and, when a tool is missing, the Terminal commands that fix it,
/// for copying. The rows say what each is for, not the tool's name (2.3.2).
///
/// **Signing in and enrolling happen here.** Sign in… opens
/// `AppStoreSignInSheet`, and so does Sign in again… beside Sign out; the
/// Apple ID, the password and the code go to the CLI's stdin and are never
/// kept. Set up decryption… runs the CLI's
/// enrollment script behind macOS's administrator prompt
/// (`AppStoreEnrollSheet`). The Terminal block remains only for a missing
/// tool, which in Graft.app means a damaged bundle.
///
/// **Without Apple silicon** (`MacSupport.appStoreLine`): one neutral card in
/// place of the rows, their buttons and the Terminal block, saying what can
/// get apps and what to do instead. Every App Store sign-in runs ipatool's
/// emulator, which the Intel build can't run
/// (`appstore.store_requests_blocker`), and nothing a sign-in is for (a get,
/// a free claim, older versions) can be decrypted there. Searching the App
/// Store and adding an app by name need no sign-in: they use Apple's public
/// lookup. The rows' red dots and grayed Sign in, with the reason only in a
/// tooltip, read as something to fix (a user's report). Sign out stays
/// on the card for a sign-in that's there: it only forgets it in the login
/// keychain.
struct AppStoreSettingsSection: View {
    @ObservedObject var store: AppStoreStore
    /// The row a button elsewhere opened Settings at, if any
    /// (`SettingsStore.highlightedRow`): a landing on this group
    /// (`SettingsRow.appStoreGroup`) outlines its cards, inside their edges,
    /// as every landing does; the title and the lines under the rows stay
    /// outside it.
    var highlighted: SettingsRow? = nil
    @State private var showSignIn = false
    @State private var showEnroll = false
    @Environment(\.macSupport) private var mac

    /// What the section shows, read off the store's three load facts.
    enum State: Equatable {
        case checking
        case failed(String)
        case loaded(AppStoreStatusRecord)
    }

    /// Decided on `hasLoaded`, never on `status == nil`: nil is both "not
    /// asked yet" and "asked, and it failed", and the second must say why
    /// rather than claim to still be checking (memory
    /// `empty-collection-is-not-a-load-state`).
    static func state(hasLoaded: Bool, status: AppStoreStatusRecord?, error: String?) -> State {
        if let status { return .loaded(status) }
        guard hasLoaded else { return .checking }
        return .failed(error ?? "Graft couldn't check the App Store sign-in. Press Refresh to try again.")
    }

    struct Row: Equatable {
        /// Which row this is, whatever it says.
        enum Kind: Equatable { case signIn, decryption }
        let kind: Kind
        /// The row's first words: "Signed in", "Decrypt downloads".
        let name: String
        let ok: Bool
        /// After the name: the Apple ID, "set up", or what's wrong.
        let detail: String
        let warning: String?
        /// The CLI's one-string install command for this tool
        /// (`appstore-status`'s `install`), which the row's Copy puts on the
        /// pasteboard: the command, and nothing to edit out of it first. The
        /// "Run in Terminal" block below still holds every step, comments and
        /// all, for its own Copy.
        var install: String? = nil
        /// Status is being read again: the row says so, and shows nothing of
        /// the last answer, so a stale "signed in" never shows while a new
        /// read runs (the owner's try12 run: green for a second, then legacy).
        var checking = false
        /// The tool and its version, on the row's tooltip (D§6.3).
        var help: String? = nil
    }

    /// A row's detail while status is read again.
    static let checkingDetail = "Checking\u{2026}"

    /// The rows' names: what each is for, not the tool behind it. Signed
    /// in, the sign-in row says so ("Signed in · name@example.com").
    static let signInRowName = "App Store sign-in"
    static let signedInRowName = "Signed in"
    static let decryptionRowName = "Decrypt downloads"
    /// What the section says before its first status read lands.
    static let checkingLine = "Checking App Store sign-in and decryption\u{2026}"

    /// Under the ipatool row when status couldn't tell whether it is signed
    /// in (not a legacy sign-in): the CLI's own sentence (`unknown_message`),
    /// else this app's words for a reason it knows, else the reason itself.
    static func unknownLine(_ ipa: AppStoreStatusRecord.IPATool) -> String? {
        guard ipa.present, ipa.signedIn == nil, ipa.legacySignin != true else { return nil }
        if let message = ipa.unknownMessage, !message.isEmpty { return message }
        switch ipa.unknownReason {
        case CLIContract.UnknownSignIn.keychainNoAnswer?:
            return "Your login keychain didn't answer when Graft checked it for your App Store sign-in. Unlock it in Keychain Access, then press Refresh."
        case CLIContract.UnknownSignIn.noVerdict?:
            return "Graft couldn't tell whether you're signed in to the App Store. Press Refresh to check again."
        case CLIContract.UnknownSignIn.graftIpatoolSignin?:
            return "This App Store sign-in is Graft's own, and the ipatool you set at \(ipa.path) can't read it without Keychain dialogs. \(CLIContract.SettingsLabel.signIn) gives that ipatool a sign-in of its own."
        case let reason?:
            return "Graft couldn't tell whether you're signed in to the App Store (\(reason))."
        case nil:
            return nil
        }
    }

    /// How the last decryption setup ended, under the rows once its
    /// sheet has closed. In the owner's try12 run, Cancel in macOS's dialog
    /// closed the sheet too, so its "Canceled: nothing was changed." was
    /// never seen; this line doesn't depend on the sheet staying up. nil for
    /// a run that worked (the UnfairPlay row says enrolled) and before any.
    static func enrolOutcomeLine(_ enrol: AppStoreAccountStore.Enrol) -> String? {
        switch enrol {
        case .cancelled: return "Setting up decryption was canceled: nothing was changed."
        case .stopped: return "Setting up decryption was stopped: nothing was changed."
        case let .timedOut(limit): return AppStoreEnrollSheet.timedOutLine(limitSeconds: limit)
        case let .noFairPlayState(appName):
            return "Setting up decryption stopped before it began: nothing was changed.\n"
                + AppStoreEnrollSheet.noStateAdvice(appName: appName)
        case let .failed(message):
            // The error first, after the colon, then the sheet's advice on a
            // line of its own, so neither reads as a sentence spliced in.
            let advice = AppStoreEnrollSheet.advice(for: message, appName: nil).map { "\n\($0)" } ?? ""
            return "Setting up decryption failed: \(message)\(advice)"
        default: return nil
        }
    }

    /// The sign-in row for a sign-in Graft.app's own ipatool can't read,
    /// one another ipatool made: what's wrong, and the way on.
    static let legacyLine = "a sign-in Graft can't read: sign in again"

    private static func account(_ ipa: AppStoreStatusRecord.IPATool) -> String {
        // Graft.app's own ipatool says what's wrong with the sign-in, as the
        // CLI's status line and the sign-in sheet do
        // (`AppStoreSignInSheet.legacyText`), naming no tool. Any other, or a
        // CLI too old to name its source, can't read a sign-in another
        // ipatool made, and its line names the ipatool you set (delta audit
        // try15, d15-app-1).
        if ipa.legacySignin == true {
            guard ipa.source == CLIContract.ToolSource.bundled else {
                return "a sign-in this ipatool can't read, likely another ipatool's: sign in again"
            }
            return legacyLine
        }
        switch ipa.signedIn {
        case true?: return ipa.email ?? ""
        case false?: return "not signed in"
        case nil: return "couldn't tell whether it's signed in"
        }
    }

    enum AccountAction: Equatable { case signIn, signOut }

    /// The buttons beside the ipatool row, in order.
    enum AccountButton: Equatable {
        case signIn
        /// The same sheet as Sign in…, while signed in (fix-check #13).
        case signInAgain
        case signOut

        var label: String {
            switch self {
            case .signIn: return CLIContract.SettingsLabel.signIn
            case .signInAgain: return CLIContract.SettingsLabel.signInAgain
            case .signOut: return "Sign out"
            }
        }
    }

    /// Signed in, Sign in again… comes with Sign out: an expired sign-in
    /// whose renewal needs a 2FA code still reads as signed in (ipatool's
    /// `auth info` reads only what it stored), and the CLI's hint then sends
    /// the user here to sign in again, over the stored one (fix-check #13).
    static func accountButtons(for status: AppStoreStatusRecord) -> [AccountButton] {
        switch accountAction(for: status) {
        case .signIn?: return [.signIn]
        case .signOut?: return [.signInAgain, .signOut]
        case nil: return []
        }
    }

    static let signInAgainHelp = "Replace the current sign-in, when it has expired or Apple requests a new code."

    /// Whether Sign in…, Sign in again…, Sign out and Set up… can be pressed
    /// now. Not while status is read again: the rows say Checking…, and the
    /// buttons still stand for the last answer. Not while a get or Get (free)
    /// runs (`AppStoreStore.accountBlockedReason`, which their help says).
    /// Sign out also waits for a sign-out already running.
    static func accountActionsEnabled(checking: Bool, blockedReason: String?) -> Bool {
        !checking && blockedReason == nil
    }

    /// Sign in… or Sign out beside the ipatool row, or neither: nothing to
    /// sign in with, or ipatool couldn't say either way.
    static func accountAction(for status: AppStoreStatusRecord) -> AccountAction? {
        let ipa = status.ipatool
        guard ipa.present else { return nil }
        if ipa.legacySignin == true { return .signIn }
        switch ipa.signedIn {
        case true?: return .signOut
        case false?: return .signIn
        // The CLI's own answer that another ipatool can't read Graft's
        // sign-in: its sentence says Sign in… fixes that, so offer it.
        case nil: return ipa.unknownReason == CLIContract.UnknownSignIn.graftIpatoolSignin ? .signIn : nil
        }
    }

    enum EnrollAction: Equatable { case setUp, setUpAgain }

    /// The button beside the UnfairPlay row, when it's there: Set up
    /// decryption… with no model this user can use, and Set up again… with
    /// one. The model works only for the Apple ID the Mac App Store installed
    /// its app with, so after a switch of Apple ID every decrypt fails; Set up
    /// again… is the way out that needs no Terminal (the review's critic).
    ///
    /// Where this Mac can't decrypt (`unavailable`), the button is there
    /// anyway, disabled, so the line beside it has something to explain:
    /// with no UnfairPlay in this download it would otherwise just vanish.
    static func enrollAction(_ status: AppStoreStatusRecord, unavailable: String? = nil) -> EnrollAction? {
        guard status.unfairplay.present || unavailable != nil else { return nil }
        return status.unfairplay.enrolled ? .setUpAgain : .setUp
    }

    static let setUpAgainHelp = "Enroll this Mac again: needed after the Mac App Store, or Graft, changes to another Apple ID."

    /// Whether Sign in… or Sign in again… can be pressed: when the account's
    /// buttons can (`accountActionsEnabled`), and only where this Mac and
    /// this download can make App Store requests (`unavailable`,
    /// `MacSupport.unavailableLine`, is nil).
    static func signInEnabled(actionsEnabled: Bool, unavailable: String?) -> Bool {
        actionsEnabled && unavailable == nil
    }

    /// Whether Set up decryption… or Set up again… can be pressed: when the
    /// account's buttons can (`accountActionsEnabled`), and only where this
    /// Mac can decrypt (`unavailable`, `MacSupport.unavailableLine`, is nil).
    static func enrollEnabled(actionsEnabled: Bool, unavailable: String?) -> Bool {
        actionsEnabled && unavailable == nil
    }

    /// The Terminal block is for a tool that isn't there. Signing in and
    /// enrolling have buttons, so their command lines aren't shown.
    ///
    /// Not for UnfairPlay where this Mac can't decrypt (`unavailable`): its
    /// commands there are an Intel Mac's "can't be set up here", or, for the
    /// Intel download on Apple silicon, a build from source the Apple silicon
    /// download makes unnecessary. The line under the row says which.
    static func showsTerminalCommands(_ status: AppStoreStatusRecord, unavailable: String? = nil) -> Bool {
        !status.setupCommands.isEmpty
            && (!status.ipatool.present || (!status.unfairplay.present && unavailable == nil))
    }

    /// A row's warning: each thing it has to say, one per line, or nil.
    /// What the CLI says goes under the row it is about, in its own words:
    /// a broken version, why status couldn't tell, a model that can't be
    /// used, and a configured path that gave way to Graft.app's own copy
    /// (`note`, delta audit try13, #7), which the CLI used to send only as a
    /// log line the app never showed.
    static func lines(_ parts: [String?]) -> String? {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n").nilIfEmpty
    }

    /// UnfairPlay's detail where this Mac can't decrypt and this download
    /// has none: not a path that looks like a damaged app.
    static let notInThisDownload = "not part of this download"

    static func rows(for status: AppStoreStatusRecord, checking: Bool = false, unavailable: String? = nil) -> [Row] {
        let ipa = status.ipatool
        let up = status.unfairplay
        if checking {
            return [
                Row(kind: .signIn, name: signInRowName, ok: false, detail: checkingDetail, warning: nil,
                    checking: true),
                Row(kind: .decryption, name: decryptionRowName, ok: false, detail: checkingDetail, warning: nil,
                    checking: true),
            ]
        }
        let signedIn = ipa.present && ipa.signedIn == true && ipa.legacySignin != true
        return [
            Row(
                kind: .signIn,
                name: signedIn ? signedInRowName : signInRowName,
                // Signed in is not enough: 2.8.1 signs in and then cannot
                // download, so a warning keeps the dot red.
                ok: signedIn && ipa.warning == nil,
                detail: ipa.present ? Self.account(ipa) : "not found at \(ipa.path)",
                warning: Self.lines([ipa.warning, unknownLine(ipa), ipa.note]),
                install: ipa.install,
                help: ipa.version.map { "ipatool \($0)" }
            ),
            Row(
                kind: .decryption,
                name: decryptionRowName,
                ok: up.present && up.enrolled && unavailable == nil,
                detail: up.present
                    ? (up.enrolled ? "set up" : "not set up")
                    : unavailable == nil ? "not found at \(up.path)" : notInThisDownload,
                // Why Set up decryption… is grayed out, first.
                warning: Self.lines([unavailable, up.modelProblem, up.note]),
                install: unavailable == nil ? up.install : nil,
                help: up.version.map { "UnfairPlay \($0)" }
            ),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(text: "App Store")
                    .settingsRowFocus(.appStoreGroup)
                Spacer()
                Button {
                    Task { await store.loadStatus() }
                } label: {
                    if store.isLoadingStatus {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Checking…")
                        }
                    } else {
                        Symbols.refresh.label("Refresh")
                    }
                }
                .disabled(store.isLoadingStatus)
            }
            content
        }
        // Here, not inside the loaded status: the sheet reads status again
        // as it opens, and a read that fails must not take the sheet away.
        .sheet(isPresented: $showSignIn) {
            AppStoreSignInSheet(store: store)
        }
        // Once per store, not per appearance: the store is ContentView's and
        // outlives this pane, and Refresh is there for "I just ran the command".
        .task {
            if !store.hasLoadedStatus { await store.loadStatus() }
        }
    }

    /// The card where no App Store get can run here: its line, and whether
    /// it offers Sign out (a sign-in status has read as there). Nil where
    /// gets can run: the rows, as they are. Doesn't wait for status: only
    /// Sign out does, and with no status there's none.
    static let signingOutLabel = "Signing out…"

    struct UnavailableCard: Equatable {
        let line: String
        let signOut: Bool
    }

    static func unavailableCard(_ mac: MacSupport, status: AppStoreStatusRecord?) -> UnavailableCard? {
        guard let line = mac.appStoreLine else { return nil }
        return UnavailableCard(line: line, signOut: status?.ipatool.signedIn == true)
    }

    @ViewBuilder
    private var content: some View {
        if let card = Self.unavailableCard(mac, status: store.status) {
            unavailable(card)
                .settingsLanding(.appStoreGroup, highlighted: highlighted)
        } else {
            rowsContent
        }
    }

    /// `UnavailableCard`, drawn: the line, in the card's body text, one
    /// element for VoiceOver, and Sign out beside it when there's a sign-in.
    private func unavailable(_ card: UnavailableCard) -> some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            HStack(alignment: .top, spacing: 12) {
                Text(card.line)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                if card.signOut {
                    Button(store.account.isSigningOut ? Self.signingOutLabel : AccountButton.signOut.label) {
                        Task { await store.account.signOut() }
                    }
                    .disabled(store.account.isSigningOut || !actionsEnabled)
                    .help(store.accountBlockedReason ?? "")
                }
            }
            if card.signOut, let error = store.account.signOutError {
                Text(error)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.danger)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(Metrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    @ViewBuilder
    private var rowsContent: some View {
        switch Self.state(
            hasLoaded: store.hasLoadedStatus, status: store.status, error: store.statusError
        ) {
        case .checking:
            Text(Self.checkingLine)
                .font(AppFont.body)
                .foregroundStyle(Palette.textDim)
                .padding(Metrics.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle()
                .settingsLanding(.appStoreGroup, highlighted: highlighted)
        case let .failed(message):
            Text(message)
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.danger)
                .textSelection(.enabled)
                .padding(Metrics.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle()
                .settingsLanding(.appStoreGroup, highlighted: highlighted)
        case let .loaded(status):
            VStack(spacing: Metrics.rowGap) {
                VStack(spacing: Metrics.rowGap) {
                    ForEach(Self.rows(for: status, checking: store.isLoadingStatus, unavailable: mac.unavailableLine),
                            id: \.kind) { row in
                        StatusRow(row: row, accessory: accessory(for: row, in: status))
                    }
                }
                .settingsLanding(.appStoreGroup, highlighted: highlighted)
                if !showEnroll, let outcome = Self.enrolOutcomeLine(store.account.enrol) {
                    Text(outcome)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(store.account.enrol == .cancelled || store.account.enrol == .stopped
                                         ? Palette.textDim : Palette.warn)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Sign in, Sign out and Set up wait for a running download: say why
                // they're grayed out.
                if let reason = store.accountBlockedReason {
                    Text(reason)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let error = store.account.signOutError {
                    Text(error)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.danger)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if Self.showsTerminalCommands(status, unavailable: mac.unavailableLine) {
                    SetupCommands(commands: status.setupCommands)
                }
            }
            .sheet(isPresented: $showEnroll) {
                AppStoreEnrollSheet(account: store.account, store: store)
            }
        }
    }

    private func accessory(for row: Row, in status: AppStoreStatusRecord) -> AnyView? {
        if row.kind == .signIn { return AnyView(accountButton(status)) }
        if row.kind == .decryption, let action = Self.enrollAction(status, unavailable: mac.unavailableLine) {
            return AnyView(
                Button(action == .setUp ? CLIContract.SettingsLabel.setUpDecryption : CLIContract.SettingsLabel.setUpAgain) {
                    showEnroll = true
                }
                    .disabled(!Self.enrollEnabled(actionsEnabled: actionsEnabled, unavailable: mac.unavailableLine))
                    .help(mac.unavailableLine ?? store.accountBlockedReason
                          ?? (action == .setUpAgain ? Self.setUpAgainHelp : ""))
            )
        }
        return nil
    }

    private var actionsEnabled: Bool {
        Self.accountActionsEnabled(checking: store.isLoadingStatus, blockedReason: store.accountBlockedReason)
    }

    private func accountButton(_ status: AppStoreStatusRecord) -> some View {
        HStack(spacing: Metrics.controlGap) {
            ForEach(Self.accountButtons(for: status), id: \.label) { button in
                switch button {
                case .signIn, .signInAgain:
                    Button(button.label) { showSignIn = true }
                        .disabled(!Self.signInEnabled(actionsEnabled: actionsEnabled, unavailable: mac.unavailableLine))
                        .help(mac.unavailableLine ?? store.accountBlockedReason
                              ?? (button == .signInAgain ? Self.signInAgainHelp : ""))
                case .signOut:
                    Button(store.account.isSigningOut ? Self.signingOutLabel : button.label) {
                        Task { await store.account.signOut() }
                    }
                    .disabled(store.account.isSigningOut || !actionsEnabled)
                    .help(store.accountBlockedReason ?? "")
                }
            }
        }
    }

    private struct StatusRow: View {
        let row: Row
        var accessory: AnyView? = nil

        /// "Signed in · name@example.com", "Decrypt downloads · set up"
        /// (D§6.3): the name, the dot, then what it says, as one text, so the
        /// line reads as one to VoiceOver too. The name alone when there's
        /// nothing after it.
        private var line: Text {
            let name = Text(row.name).font(AppFont.bodyMedium).foregroundColor(Palette.text)
            guard !row.detail.isEmpty else { return name }
            return name + Text(" · " + row.detail).font(AppFont.monoSmall).foregroundColor(Palette.textMuted)
        }

        var body: some View {
            HStack(alignment: .top, spacing: 12) {
                if row.checking {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 9, height: 9)
                        .padding(.top, 6)
                } else {
                    Circle()
                        .fill(row.ok ? Palette.success : Palette.danger)
                        .frame(width: 9, height: 9)
                        .padding(.top, 6)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if row.checking {
                        // Plain, not selectable: a distinct view, so the last
                        // answer's selectable text goes with it. Kept as one
                        // text whose string changes, the accessibility tree
                        // still read the last answer beside "Checking…".
                        line
                            .help(row.help ?? row.detail)
                    } else {
                        line
                            .textSelection(.enabled)
                            .help(row.help ?? row.detail)
                    }
                    if let warning = row.warning {
                        Text(warning)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.warn)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if let accessory { accessory }
                if let install = row.install {
                    Button("Copy install command") { Pasteboard.copy(install) }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .foregroundStyle(Palette.accent)
                        .help(install)
                }
            }
            .padding(Metrics.cardPadding)
            .cardStyle()
        }
    }

    /// The commands to run in Terminal, as the CLI wrote them. Lines starting
    /// `#` are instructions the CLI could not reduce to one command (fetch a
    /// release, build from source); they stay comments so the whole block is
    /// safe to paste. Also the frida-server steps' block in "Set up jailbreak
    /// dumping" (`SetupJailbreakDumpingSheet`), so the app's Terminal commands
    /// look like one thing.
    struct SetupCommands: View {
        let commands: [String]

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Run in Terminal")
                        .font(AppFont.label)
                        .labelCaps()
                        .foregroundStyle(Palette.textDim)
                    Spacer()
                    Button("Copy") { Pasteboard.copy(commands.joined(separator: "\n")) }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .foregroundStyle(Palette.accent)
                }
                ForEach(commands, id: \.self) { command in
                    Text(command)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(command.hasPrefix("#") ? Palette.textDim : Palette.warn)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Metrics.innerPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface2.opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusInner))
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
