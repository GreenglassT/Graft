import AppKit
import SwiftUI

/// Add Apple TV… (2.6, spec §2.1): pair an Apple TV over Wi-Fi. The TV shows
/// a PIN; the person types it here, and it goes to the CLI's stdin
/// (`AppleTVStore`), never in an argument. Graft never fills it in.
///
/// Then the developer account. Graft never registers a device (Decision 4
/// reversed, 2026-12-01: a registration takes a yearly device slot that
/// removing the device doesn't give back). The sheet shows the UDID with
/// Copy, and unless the account has the TV, the developer-portal steps; with
/// no App Store Connect key, a tvOS profile picker too.
///
/// **A free Apple ID** (spec §5.1) opens it before Xcode's setup is ready:
/// the setup checklist is above pairing, and pairing is still the PIN on the
/// TV. Its row for the TV paired in Graft (`tv-in-graft`) says to pair it
/// below, not to open this sheet. While it hasn't paired, it shows no other
/// TV's rows or Ready (`XcodeTVChecklistView.rowsBeforePairing`). Once
/// paired, the checklist asks about that TV and draws its own answer;
/// there are no developer-portal steps and no tvOS profile, since the
/// person's own Xcode registers the TV and signs.
///
/// With the checklist above, the sheet stops at the room a sheet has and
/// its content scrolls. The PIN field and Pair, the choice of Apple TV, and
/// why pairing failed are scrolled into view above the footer
/// (`scrollsToState`); the other states show from the top. While the
/// checklist waits for the paired TV's answer it has no rows, and the sheet
/// keeps the height it had when pairing ended until that answer, or a
/// failure for it, lands (`shownHeight`).
struct AddAppleTVSheet: View {
    @ObservedObject var store: AppleTVStore
    @ObservedObject var settings: SettingsStore
    /// `ConfigStore.account`: a free Apple ID's sheet holds the checklist.
    var account: AccountMode? = nil
    /// The window's Xcode route (`XcodeTVStore`). Nil, in a test of
    /// something else, shows the sheet as before it.
    @ObservedOptionalObject var xcodeTV: XcodeTVStore? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var pin = ""
    /// A tvOS profile Settings refused, in its words (review S4).
    @State private var profileError: String?
    @FocusState private var pinFocused: Bool
    /// The content's own height, measured inside the scroll view, and the
    /// footer's (its divider and buttons): what the sheet's height follows.
    /// Nil until the first layout measures them.
    @State private var contentHeight: CGFloat?
    @State private var footerHeight: CGFloat?
    /// The PIN, the choices or the failure were scrolled into view
    /// (`scrollsToState`): the next state scrolls back to the top.
    @State private var scrolledToState = false
    /// The sheet's height at its last measure before pairing ended: what a
    /// free Apple ID's sheet keeps until the paired TV's answer lands
    /// (`shownHeight`).
    @State private var heightBeforePaired: CGFloat?

    static let title = "Add Apple TV"
    /// The sheet's width. Fixed, as the app's other sheets are: a sheet
    /// with a range opened at the narrow end of it (520 of 520 to 560).
    static let width: CGFloat = 560
    /// The tallest the sheet grows: the room a sheet has in Graft's window
    /// at its smallest (`Metrics.sheetRoom`), so its footer stays in the
    /// window. Past it, the content scrolls above the footer.
    static let maxHeight: CGFloat = Metrics.sheetRoom

    /// The sheet's height: its content's and its footer's, so a short state
    /// (searching, a PIN) leaves no empty space and a long one (the
    /// developer-portal steps) shows whole, up to `maxHeight`; a free Apple
    /// ID's checklist with pairing below it scrolls there. Rounded up, so
    /// the content never scrolls by a fraction of a point. `maxHeight` until
    /// both are measured.
    static func height(content: CGFloat?, footer: CGFloat?) -> CGFloat {
        guard let content, let footer else { return maxHeight }
        return min((content + footer).rounded(.up), maxHeight)
    }
    static let instructions = "On the Apple TV, open Settings › Remotes and Devices › Remote App and Devices "
        + "and leave it open. Keep this Mac on the same network."
    static let searchingLine = "Looking for an Apple TV waiting to pair…"

    /// The searching line: what was found, by name, once something was.
    static func searchLine(found: [AppleTVStore.FoundTV]) -> String {
        found.first.map { "Found \($0.name). Requesting a PIN…" } ?? searchingLine
    }
    static func pinPrompt(tv: String) -> String { "Type the PIN shown on \(tv)." }
    static let choosePrompt = "Several Apple TVs are waiting to pair. Choose one:"

    /// How the person adds the TV to their developer account, for a TV it
    /// doesn't have (or with no key, can't be told): a lead and three
    /// numbered steps. With a key, automatic profiles make the profile in
    /// step 2. The page and this sheet draw the same `PortalStepsView`.
    static let portalLead = "Add this Apple TV to your developer account (Graft never registers devices):"
    static func portalSteps(hasKey: Bool) -> [String] {
        [
            "developer.apple.com › Devices › +: platform tvOS, this UDID.",
            hasKey
                ? "Graft makes the profile with your App Store Connect key."
                : "Profiles › +: tvOS App Development, your wildcard App ID, your Apple Development "
                    + "certificate, this Apple TV. Generate and download it.",
            "Choose it in Settings › Apple TV › tvOS profile.",
        ]
    }
    static let copyUDIDLabel = "Copy UDID"
    static let openPortalLabel = "Open developer.apple.com"
    static let registeredLine = "This Apple TV is registered in your developer account."
    static let chooseProfileLabel = "Choose tvOS profile…"
    static let tryAgainLabel = "Try again"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                        Text(Self.title)
                            .font(AppFont.title)
                            .foregroundStyle(Palette.text)
                            .accessibilityAddTraits(.isHeader)
                        if let checklist = freeChecklist {
                            XcodeTVChecklistView(store: checklist, tv: pairedUDID, pairsHere: true)
                            Divider().background(Palette.line)
                        }
                        Text(Self.instructions)
                            .font(AppFont.body)
                            .foregroundStyle(Palette.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                        // With the bottom margin under it, so a scroll to it
                        // shows that margin above the footer, as a sheet
                        // that fits does.
                        stateView
                            .padding(.bottom, Metrics.paneGutter)
                            .id(ScrollTarget.state)
                    }
                    .padding([.top, .horizontal], Metrics.paneGutter)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(ScrollTarget.top)
                    // Measured inside the scroll view, at its whole height:
                    // what the sheet would need to show it all.
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: AddAppleTVContentHeight.self, value: proxy.size.height)
                    })
                }
                .onPreferenceChange(AddAppleTVContentHeight.self) { height in
                    contentHeight = height
                    noteHeight(content: height, footer: footerHeight)
                }
                // The first measure, as the sheet opens, and any change
                // above the state view while it waits on the person.
                .onChange(of: contentHeight) { _ in
                    if Self.scrollsToState(store.pairing) { scrollToState(reader, store.pairing) }
                }
                .onChange(of: store.pairing) { pairing in
                    if Self.scrollsToState(pairing) {
                        scrollToState(reader, pairing)
                    } else if scrolledToState {
                        // The other states show from the top, as they do
                        // when nothing scrolled.
                        scrolledToState = false
                        reader.scrollTo(ScrollTarget.top, anchor: .top)
                    }
                }
            }
            VStack(spacing: 0) {
                Divider().background(Palette.line)
                HStack {
                    if case .failed = store.pairing {
                        Button(Self.tryAgainLabel) { pin = ""; store.startPairing() }
                    }
                    Spacer()
                    Button(store.isPairing ? "Cancel" : "Close") {
                        if store.isPairing { store.cancelPairing() }
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
                .padding(Metrics.paneGutter)
            }
            .background(GeometryReader { proxy in
                Color.clear.preference(key: AddAppleTVFooterHeight.self, value: proxy.size.height)
            })
            .onPreferenceChange(AddAppleTVFooterHeight.self) { height in
                footerHeight = height
                noteHeight(content: contentHeight, footer: height)
            }
        }
        .frame(width: Self.width, height: shownHeight)
        .background(Palette.bg)
        .task {
            store.reset()
            if store.pairing == .idle { store.startPairing() }
        }
    }

    /// Where the scroll view scrolls to: the content's top, and the state
    /// view with the bottom margin under it.
    private enum ScrollTarget: Hashable {
        case top, state
    }

    /// The states that wait on the person below the content's fold: the PIN
    /// field and Pair, a button for each Apple TV waiting, or why pairing
    /// failed, which Try again and Close in the footer act on. They scroll
    /// into view (`stateAnchor`) on any account. A sheet that fits its
    /// content doesn't scroll, so there it changes nothing; a free Apple
    /// ID's checklist above them, or a long failure, is what takes them past
    /// the fold. Searching and pairing show the top.
    static func scrollsToState(_ pairing: AppleTVStore.Pairing) -> Bool {
        switch pairing {
        case .needsPIN, .choosing, .failed: return true
        default: return false
        }
    }

    /// Where the state view sits once scrolled into view: its bottom at the
    /// footer's divider for the PIN and the choices, which are short. A
    /// failure's top at the visible part's top, so a long one shows how it
    /// starts. The state view is the content's last part, so the scroll
    /// stops at the content's end: a short failure sits right above the
    /// footer, as the PIN does.
    static func stateAnchor(_ pairing: AppleTVStore.Pairing) -> UnitPoint {
        if case .failed = pairing { return .top }
        return .bottom
    }

    /// Each scroll is the last thing its closure does, and happens during
    /// the update that changed the state. A state written after it in that
    /// update can lose it (a test saw one run in three); one asked for on
    /// the next turn of the run loop was lost in most runs.
    private func scrollToState(_ reader: ScrollViewProxy, _ pairing: AppleTVStore.Pairing) {
        scrolledToState = true
        reader.scrollTo(ScrollTarget.state, anchor: Self.stateAnchor(pairing))
    }

    /// The sheet's height as drawn: its content's and footer's, but while a
    /// free Apple ID's checklist waits for the paired TV's answer, no less
    /// than the height it had when pairing ended (`heightBeforePaired`).
    private var shownHeight: CGFloat {
        let height = Self.height(content: contentHeight, footer: footerHeight)
        guard let held = heightBeforePaired, awaitsPairedAnswer else { return height }
        return max(height, held)
    }

    /// Once a free Apple ID's sheet has paired, its checklist asks about the
    /// new TV and draws no rows until that TV's answer, or a failure for it,
    /// lands. True until then. A failure counts only while no check of the
    /// TV runs: the store keeps a TV's failure until an answer comes, so the
    /// one from an earlier check (before the TV was forgotten and added
    /// again, say) is still there while the new check runs.
    private var awaitsPairedAnswer: Bool {
        guard let checklist = freeChecklist, let udid = pairedUDID,
              checklist.status(for: udid) == nil else { return false }
        return checklist.checkFailure(for: udid) == nil || checklist.isChecking(udid)
    }

    /// Keeps the height a measure gives the sheet while it hasn't paired.
    /// The measure of the paired content comes with the store already
    /// paired, so it's left out, and the height before it is kept.
    private func noteHeight(content: CGFloat?, footer: CGFloat?) {
        guard pairedUDID == nil else { return }
        heightBeforePaired = Self.height(content: content, footer: footer)
    }

    /// The Xcode route's store on a free Apple ID; nil otherwise.
    private var freeChecklist: XcodeTVStore? {
        account.isFree ? xcodeTV : nil
    }

    /// The TV this run paired, once it has: the checklist asks about it
    /// then, and draws its answer, checking until it lands (each TV has its
    /// own 5 s between checks). Nil while it hasn't paired: the default's
    /// answer, without another TV's rows.
    private var pairedUDID: String? {
        if case let .paired(udid, _, _, _) = store.pairing { return udid }
        return nil
    }

    @ViewBuilder
    private var stateView: some View {
        switch store.pairing {
        case .idle, .searching:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(Self.searchLine(found: store.found))
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textDim)
            }
        case let .choosing(tvs):
            VStack(alignment: .leading, spacing: 8) {
                Text(Self.choosePrompt).font(AppFont.body).foregroundStyle(Palette.text)
                ForEach(tvs, id: \.identifier) { tv in
                    Button(AppleTVStore.choiceLabel(tv, among: tvs)) { store.startPairing(tv: tv) }
                }
            }
        case let .needsPIN(tv):
            VStack(alignment: .leading, spacing: 8) {
                Text(Self.pinPrompt(tv: tv))
                    .font(AppFont.body)
                    .foregroundStyle(Palette.text)
                HStack {
                    TextField("PIN", text: $pin)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                        .focused($pinFocused)
                        .onSubmit(submit)
                        .accessibilityLabel("PIN")
                        .onAppear { pinFocused = true }
                    Button("Pair", action: submit)
                        .defaultButton()
                        .disabled(!AppleTVStore.isPIN(pin))
                }
            }
        case let .pairing(tv):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Pairing with \(tv)…").font(AppFont.body).foregroundStyle(Palette.textDim)
            }
        case let .paired(udid, name, replaced, registered):
            pairedView(udid: udid, name: name, replaced: replaced, registered: registered)
        case let .failed(_, message):
            Text(message)
                .font(AppFont.body)
                .foregroundStyle(Palette.danger)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func pairedView(udid: String, name: String, replaced: Bool, registered: Bool?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(replaced ? "Paired with \(name). This replaced the earlier pairing."
                          : "Paired with \(name).")
                .font(AppFont.bodyMedium)
                .foregroundStyle(Palette.success)
            let hasKey = settings.settings?.appStoreConnect != nil
            // A free Apple ID's TV: Xcode registers it, as the checklist
            // above says; no portal steps and no tvOS profile.
            let free = freeChecklist != nil
            HStack(spacing: 6) {
                Text("UDID \(udid)").font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                    .textSelection(.enabled)
                // With the steps showing, Copy UDID is in step 1.
                if registered == true || free { Button("Copy") { Pasteboard.copy(udid) } }
            }
            if !free {
                if registered == true {
                    Text(Self.registeredLine).font(AppFont.body).foregroundStyle(Palette.textMuted)
                } else {
                    PortalStepsView(hasKey: hasKey, udid: udid)
                }
            }
            if !hasKey, !free {
                Button(Self.chooseProfileLabel, action: chooseProfile)
                if let profileError {
                    Text(profileError).font(AppFont.monoSmall).foregroundStyle(Palette.danger)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let profile = settings.settings?.signingTvosProfile {
                    Text(profile).font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }

    private func submit() {
        if store.submitPIN(pin) { pin = "" }
    }

    private func chooseProfile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a tvOS App Development profile (.mobileprovision)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            do {
                try await settings.setTvosProfile(url.path)
                profileError = nil
            } catch {
                profileError = error.localizedDescription
            }
        }
    }
}

/// The developer portal's page, opened in the browser.
enum DeveloperPortal {
    static let url = URL(string: "https://developer.apple.com/account/resources/devices/list")!

    /// Never in a test host (`AdminShell.insideTests`): the first run's
    /// Open developer.apple.com takes its opener from `GraftApp`, and a
    /// test's opens nothing; a press of a button that calls this directly
    /// (Add Apple TV, an Apple TV's page) opens nothing there either,
    /// whatever the code under test does. Never mutate the check
    /// (`NoRealDefaultsTests`).
    static func open() {
        guard !AdminShell.insideTests else { return }
        NSWorkspace.shared.open(url)
    }
}

/// The steps that add an Apple TV to the developer account: the lead, then
/// three numbered steps, with Copy UDID and Open developer.apple.com in the
/// first. Graft never registers a device. The TV's page and Add Apple TV
/// draw this one view.
struct PortalStepsView: View {
    let hasKey: Bool
    let udid: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AddAppleTVSheet.portalLead)
                .font(AppFont.body)
                .foregroundStyle(Palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(AddAppleTVSheet.portalSteps(hasKey: hasKey).enumerated()), id: \.offset) { index, step in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(index + 1). \(step)")
                        .font(AppFont.body)
                        .foregroundStyle(Palette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if index == 0 {
                        HStack(spacing: Metrics.controlGap) {
                            Button(AddAppleTVSheet.copyUDIDLabel) { Pasteboard.copy(udid) }
                            Button(AddAppleTVSheet.openPortalLabel) { DeveloperPortal.open() }
                        }
                    }
                }
            }
        }
    }
}

/// Add Apple TV's content's own height, from inside its scroll view.
private struct AddAppleTVContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Add Apple TV's footer's height: its divider and its buttons.
private struct AddAppleTVFooterHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
