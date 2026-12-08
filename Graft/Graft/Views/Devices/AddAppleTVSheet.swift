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
struct AddAppleTVSheet: View {
    @ObservedObject var store: AppleTVStore
    @ObservedObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var pin = ""
    /// A tvOS profile Settings refused, in its words (review S4).
    @State private var profileError: String?
    @FocusState private var pinFocused: Bool

    static let title = "Add Apple TV"
    static let instructions = "On the Apple TV, open Settings › Remotes and Devices › Remote App "
        + "and Devices, and keep that screen open. The Mac and the TV need to be on the same network."
    static let searchingLine = "Looking for an Apple TV waiting to pair…"

    /// The searching line: what was found, by name, once something was.
    static func searchLine(found: [AppleTVStore.FoundTV]) -> String {
        found.first.map { "Found \($0.name). Asking it for a PIN…" } ?? searchingLine
    }
    static let pinPrompt = "Type the PIN the Apple TV shows."
    static let choosePrompt = "Several Apple TVs are waiting to pair. Choose one:"
    /// How the person adds the TV to their developer account, for a TV it
    /// doesn't have (or with no key, can't be told): with a key, automatic
    /// profiles take it from there; without one, they make the profile too.
    /// `picker`: the sheet's Choose tvOS Profile… is below the steps; the
    /// TV's page has none, so they point at Settings.
    static func portalSteps(hasKey: Bool, picker: Bool = true) -> String {
        let add = "Graft never registers a device. To build for this Apple TV, add it at "
            + "developer.apple.com under Devices › +, with the platform that includes tvOS and "
            + "its UDID"
        return hasKey
            ? add + ". Then turn on automatic profiles for the app, and Graft makes a tvOS profile for it."
            : add + "; then under Profiles › +, make a tvOS App Development profile with your wildcard "
                + "App ID, your Apple Development certificate and this Apple TV. Name it, choose "
                + "Generate, download it, and choose it "
                + (picker ? "below." : "in Settings as the tvOS profile.")
    }
    static let registeredLine = "Your developer account has this Apple TV."
    static let chooseProfileLabel = "Choose tvOS Profile…"
    static let laterInSettings = "You can also choose it later in Settings, as the tvOS profile."

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                    Text(Self.title)
                        .font(AppFont.title)
                        .foregroundStyle(Palette.text)
                        .accessibilityAddTraits(.isHeader)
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
                    Button("Try Again") { pin = ""; store.startPairing() }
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
        .frame(minWidth: 520, idealWidth: 560, minHeight: 380, idealHeight: 460)
        .background(Palette.bg)
        .task {
            store.reset()
            if store.pairing == .idle { store.startPairing() }
        }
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
                Text("\(tv) is showing a PIN. \(Self.pinPrompt)")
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
                        .keyboardShortcut(.defaultAction)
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
            Text(replaced ? "Paired with \(name). This replaced the earlier pairing with it."
                          : "Paired with \(name).")
                .font(AppFont.bodyMedium)
                .foregroundStyle(Palette.success)
            HStack(spacing: 6) {
                Text("UDID \(udid)").font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                    .textSelection(.enabled)
                Button("Copy") { Pasteboard.copy(udid) }
            }
            let hasKey = settings.settings?.appStoreConnect != nil
            if registered == true {
                Text(Self.registeredLine).font(AppFont.body).foregroundStyle(Palette.textMuted)
            } else {
                Text(Self.portalSteps(hasKey: hasKey))
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !hasKey {
                Button(Self.chooseProfileLabel, action: chooseProfile)
                if let profileError {
                    Text(profileError).font(AppFont.monoSmall).foregroundStyle(Palette.danger)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let profile = settings.settings?.signingTvosProfile {
                    Text(profile).font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                        .lineLimit(1).truncationMode(.middle)
                }
                Text(Self.laterInSettings).font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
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
