import SwiftUI
import UniformTypeIdentifiers

/// Settings › Account and signing's App Store Connect key row: the API key
/// Graft uses to make an app's provisioning profile for it (`auto_profile`).
///
/// The row says what's set — "ABC123 · issuer 69a6…" with Replace… and
/// Remove…, or "Not set up" with Add key… — and the Key ID, Issuer ID and .p8
/// form shows only while a key is being added or replaced (D§6.3). Save and
/// test runs `--set-portal`, the non-interactive twin of the Terminal wizard
/// `graft --setup-portal`: it checks the key by listing devices, copies the
/// .p8 beside config.yaml, and writes the section. A key App Store Connect
/// turns away is written nowhere, and the row says why under the form.
///
/// Setting a key is paid only: on a free Apple ID the row stays shown,
/// grayed, under the shared line (`PaidOnly.settings`), with no form, as the
/// signing rows are — there is no provisioning profile to make without a
/// paid account. Removing a stored key is not paid only (`offersRemove`).
struct AppStoreConnectSection: View {
    @ObservedObject var store: SettingsStore
    /// `ConfigStore.account`; nil disables nothing (`AccountMode`).
    let account: AccountMode?

    @State private var choosingKey = false
    @State private var confirmingRemove = false
    /// Add key… or Replace… was clicked: the form shows until Cancel or a
    /// key that works.
    @State private var editing = false

    /// Where keys are made: Users and Access › Integrations › App Store
    /// Connect API. The wizard's first sentence names the same page.
    static let keysURL = URL(string: "https://appstoreconnect.apple.com/access/integrations/api")!

    static let rowLabel = "App Store Connect key"
    static let addLabel = "Add key…"
    static let replaceLabel = "Replace…"
    static let removeLabel = "Remove…"
    static let cancelLabel = "Cancel"
    /// The link to the page where keys are made.
    static let linkLabel = "App Store Connect"

    /// What config.yaml says about the key, read off `--settings`.
    enum Status: Equatable {
        /// No settings yet, or a CLI too old to report the key.
        case unknown(String)
        case notSet
        case set(AppStoreConnectSummary)
    }

    /// What the row says while config.yaml doesn't parse. The CLI leaves
    /// the key out of `settings` then, on purpose (`_do_settings`), and read
    /// as "a CLI too old to report it" that told the user to update a graft
    /// that was current, under the notice saying the file is what's broken.
    static let parseErrorLine = "Shown once config.yaml parses again (see above)."

    static func status(of settings: SettingsRecord?) -> Status {
        guard let settings else { return .unknown("Shown once Graft has read your settings.") }
        if settings.parseError != nil { return .unknown(parseErrorLine) }
        guard settings.reportsAppStoreConnect else {
            return .unknown("This version of Graft can't show the App Store Connect key. "
                + "Update Graft to set one here.")
        }
        guard let key = settings.appStoreConnect else { return .notSet }
        return .set(key)
    }

    /// "ABC123 · issuer 69a6…": the Key ID, and the Issuer ID's first
    /// characters (the tooltip has all of it, `keyHelp`).
    static func keyLine(_ key: AppStoreConnectSummary) -> String {
        let issuer = key.issuerId.map { $0.count > 4 ? String($0.prefix(4)) + "…" : $0 } ?? "?"
        return "\(key.keyId ?? "?") · issuer \(issuer)"
    }

    /// The key line's tooltip: the line's whole text, which a row too narrow
    /// for the line on its own cuts in its middle, then the whole Issuer ID,
    /// and where the .p8 is.
    static func keyHelp(_ key: AppStoreConnectSummary) -> String {
        [keyLine(key), "Issuer ID \(key.issuerId ?? "?")", key.keyFile].compactMap { $0 }.joined(separator: "\n")
    }

    static let missingKeyLine = "The .p8 file is missing: click Replace… to choose it again."

    /// How the result line reads: green, amber, or red.
    enum ResultTone: Equatable {
        case success, warning, failure
    }

    /// The line under the row after Save and test, or a Remove that warned
    /// or failed.
    static func resultLine(_ result: SettingsStore.PortalResult?) -> (text: String, tone: ResultTone)? {
        switch result {
        case nil:
            return nil
        case let .connected(devices, warnings):
            let connected = "✓ Connected. \(pluralized(devices, "iOS device")) in App Store Connect."
            // Saved, and the CLI still had something to say: amber, so the
            // line about a leftover key isn't read as part of the all-clear.
            if warnings.isEmpty { return (connected, .success) }
            return (([connected] + warningLines(warnings)).joined(separator: "\n"), .warning)
        case let .removed(warnings):
            return (warningLines(warnings).joined(separator: "\n"), .warning)
        case let .failed(message):
            return (message, .failure)
        }
    }

    /// In the app page's words for a CLI warning, one per line.
    private static func warningLines(_ warnings: [String]) -> [String] {
        warnings.map { "warning: \($0)" }
    }

    static let notSetLine = "Not set up. With a key, Graft can make an app's provisioning profile."

    static let removeTitle = "Remove the App Store Connect key?"
    static let removeMessage = "Graft stops making provisioning profiles. Apps set to make "
        + "theirs automatically won't build until you add a key again. The .p8 file stays "
        + "in your config folder."

    /// On a free Apple ID: the key can't make a profile there, so removing it
    /// changes nothing about builds.
    static let removeMessageFree = "A free Apple ID doesn't use the key, so builds don't "
        + "change. The .p8 file stays in your config folder."

    static func removeMessage(account: AccountMode?) -> String {
        account.isFree ? removeMessageFree : removeMessage
    }

    /// Remove… is offered on any account, unlike Add key… and Replace….
    /// Setting a key is paid-only, but the CLI deliberately allows
    /// `--clear-portal` on a free config: a key left over from a paid
    /// account is the user's to take out. Only a save in flight holds it.
    static func offersRemove(saving: Bool) -> Bool { !saving }

    /// The Key ID, Issuer ID and .p8 form: only while adding or replacing a
    /// key, only for a CLI that reports the key (one that doesn't predates
    /// `--set-portal`, and Save would fail with a usage error), and never on
    /// a free Apple ID.
    static func offersForm(_ status: Status, editing: Bool, account: AccountMode?) -> Bool {
        if case .unknown = status { return false }
        return editing && !account.isFree
    }

    private var paidReason: String? { account.isFree ? PaidOnly.settings : nil }

    var body: some View {
        let status = Self.status(of: store.settings)
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            settingRow(Self.rowLabel, focus: .appStoreConnectKey) {
                if case .set = status {
                    // The key line beside the buttons where the row has room
                    // for the whole line, else alone on its line with the
                    // buttons under it, so the key's name is never cut.
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: Metrics.cardPadding) {
                            current(status)
                            Spacer(minLength: Metrics.controlGap)
                            controls(status)
                        }
                        VStack(alignment: .leading, spacing: Metrics.rowGap) {
                            current(status)
                            HStack(alignment: .firstTextBaseline, spacing: Metrics.cardPadding) {
                                controls(status)
                            }
                        }
                    }
                } else {
                    current(status)
                    Spacer(minLength: Metrics.controlGap)
                    controls(status)
                }
            }
            if Self.offersForm(status, editing: editing, account: account) {
                form
            }
            if let line = Self.resultLine(store.portalResult) {
                Text(line.text)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Self.color(of: line.tone))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fileImporter(
            isPresented: $choosingKey,
            allowedContentTypes: [UTType(filenameExtension: "p8") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            store.portalForm.keyFile = url.path
            if store.portalForm.keyId.trimmingCharacters(in: .whitespaces).isEmpty,
               let id = SettingsStore.PortalForm.keyId(fromFilename: url.lastPathComponent) {
                store.portalForm.keyId = id
            }
        }
        .alert(Self.removeTitle, isPresented: $confirmingRemove) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                Task { await store.clearPortal() }
            }
        } message: {
            Text(Self.removeMessage(account: account))
        }
        // A key that works closes the form: the row says what's set.
        .onChange(of: store.portalResult) { result in
            if case .connected = result { editing = false }
        }
    }

    private static func color(of tone: ResultTone) -> Color {
        switch tone {
        case .success: return Palette.success
        case .warning: return Palette.warn
        case .failure: return Palette.danger
        }
    }

    /// What is set: the key, "Not set up", or why the row can't say.
    @ViewBuilder
    private func current(_ status: Status) -> some View {
        switch status {
        case let .unknown(sentence):
            Text(sentence)
                .font(AppFont.body)
                .foregroundStyle(Palette.textDim)
                .fixedSize(horizontal: false, vertical: true)
        case .notSet:
            Text(Self.notSetLine)
                .font(AppFont.body)
                .foregroundStyle(account.isFree ? Palette.textDim : Palette.text)
                .fixedSize(horizontal: false, vertical: true)
        case let .set(key):
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.keyLine(key))
                    .font(AppFont.body)
                    .foregroundStyle(account.isFree ? Palette.textDim : Palette.text)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(Self.keyHelp(key))
                if !key.keyFileExists {
                    Text(Self.missingKeyLine)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// The row's buttons, then the link to the page where keys are made.
    @ViewBuilder
    private func controls(_ status: Status) -> some View {
        buttons(status)
        Link(Self.linkLabel, destination: Self.keysURL)
            .linkText()
            .controlSize(.small)
            .fixedSize()
            .help(Self.keysURL.absoluteString)
    }

    /// Add key…, or Replace… and Remove…. Add key… and Replace… are paid
    /// only; Remove… isn't (`offersRemove`).
    @ViewBuilder
    private func buttons(_ status: Status) -> some View {
        switch status {
        case .unknown:
            EmptyView()
        case .notSet:
            Button(Self.addLabel) { editing = true }
                .controlSize(.small)
                .fixedSize()
                .disabled(editing || store.isSavingPortal)
                .paidOnly(paidReason)
        case .set:
            Button(Self.replaceLabel) { editing = true }
                .controlSize(.small)
                .fixedSize()
                .disabled(editing || store.isSavingPortal)
                .paidOnly(paidReason)
            Button(Self.removeLabel) { confirmingRemove = true }
                .controlSize(.small)
                .fixedSize()
                .disabled(!Self.offersRemove(saving: store.isSavingPortal))
        }
    }

    /// Key ID, Issuer ID, the .p8, Cancel and Save and test.
    private var form: some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            field("Key ID", $store.portalForm.keyId, prompt: "10 characters")
            field("Issuer ID", $store.portalForm.issuerId, prompt: "shown above your keys")
            keyFileRow
            HStack {
                Spacer()
                Button(Self.cancelLabel) { editing = false }
                    .controlSize(.small)
                Button(store.isSavingPortal ? "Testing…" : "Save and test") {
                    let form = store.portalForm
                    Task {
                        await store.setPortal(
                            keyId: form.keyId, issuerId: form.issuerId, keyFile: form.keyFile
                        )
                    }
                }
                .controlSize(.small)
                .disabled(!store.portalForm.isReady || store.isSavingPortal)
            }
        }
        .disabled(store.isSavingPortal)
    }

    private func field(_ title: String, _ value: Binding<String>, prompt: String) -> some View {
        settingRow(title) {
            TextField("", text: value, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .font(AppFont.monoSmall)
        }
    }

    private var keyFileRow: some View {
        settingRow("Key file (.p8)") {
            Text(store.portalForm.keyFile.isEmpty ? "None chosen" : store.portalForm.keyFile)
                .font(AppFont.monoSmall)
                .foregroundStyle(store.portalForm.keyFile.isEmpty ? Palette.textDim : Palette.text)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            Button("Choose…") { choosingKey = true }
                .controlSize(.small)
        }
    }
}
