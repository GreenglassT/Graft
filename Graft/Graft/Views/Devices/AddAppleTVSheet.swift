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
/// below, not to open this sheet. Once paired, the checklist is read again;
/// there are no developer-portal steps and no tvOS profile, since the
/// person's own Xcode registers the TV and signs.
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

    static let title = "Add Apple TV"
    /// The sheet's width. Fixed, as the app's other sheets are: a sheet
    /// with a range opened at the narrow end of it (520 of 520 to 560).
    static let width: CGFloat = 560
    /// The height it opens at. A free Apple ID's sheet before pairing (the
    /// checklist, with Xcode's pairing how-to whole, then the instructions
    /// and "Looking for an Apple TV…") needs about 496; 520 leaves room, and
    /// fits under the window's toolbar at its minimum size (560 high).
    static let idealHeight: CGFloat = 520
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
                    stateView
                }
                .padding(Metrics.paneGutter)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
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
        .frame(width: Self.width)
        .frame(minHeight: 380, idealHeight: Self.idealHeight)
        .background(Palette.bg)
        .task {
            store.reset()
            if store.pairing == .idle { store.startPairing() }
        }
    }

    /// The Xcode route's store on a free Apple ID; nil otherwise.
    private var freeChecklist: XcodeTVStore? {
        account.isFree ? xcodeTV : nil
    }

    /// The TV this run paired, once it has: the checklist asks about it
    /// then, which reads it again (a TV not asked about yet isn't held back
    /// by the 5 s between checks).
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
