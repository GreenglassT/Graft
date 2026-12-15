import SwiftUI

/// Settings › Other's Apple TV row (2.6, D§6.3): what only someone with an
/// Apple TV needs. Add Apple TV… (the pairing sheet), the tvOS profile Apple
/// TV apps sign with, and the Default Apple TV once a TV is paired, inside
/// the row. The paired TVs themselves are listed in the sidebar's devices,
/// not here.
///
/// **Nothing here looks for a TV.** Only Add Apple TV…'s sheet searches the
/// network. A search when Settings opens, or at launch, would show macOS's
/// Local Network prompt to everyone, Apple TV or not.
///
/// **On a free Apple ID it's shown disabled, never hidden**, as the signing
/// rows are: an Apple TV build signs. The reason is the one shared line under
/// Settings' account row (`PaidOnly.settings`), and each control's tooltip.
///
/// **The Default Apple TV applies at once**, as Settings' other pickers do
/// (`SettingsView.appliedAtOnce`), and a pick that moves it re-reads the
/// device list. **The tvOS profile is Settings' draft**
/// (`SettingsStore.draft`): a typed path waits for the Save under it, with
/// Revert beside it, which act on this row's field alone.
struct AppleTVSettingsSection: View {
    @ObservedObject var store: SettingsStore
    /// The paired TVs, for the Default Apple TV row: `ContentView`'s store,
    /// read here and never loaded.
    @ObservedObject var devicesStore: DevicesStore
    /// `ConfigStore.account`; nil disables nothing (`AccountMode`).
    let account: AccountMode?
    /// Add Apple TV…, which opens the pairing sheet. Nil hides the button
    /// (`SettingsView.onAddAppleTV`).
    var onAddAppleTV: (() -> Void)?

    /// The row's name: what anything pointing here names ("Settings › Apple
    /// TV").
    static let sectionTitle = "Apple TV"
    static let note = "Install Apple TV apps on a TV paired over Wi-Fi."
    static let addLabel = "Add Apple TV…"

    private var paidReason: String? { account.isFree ? PaidOnly.settings : nil }

    var body: some View {
        settingRow(Self.sectionTitle) {
            VStack(alignment: .leading, spacing: Metrics.rowGap) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Self.note)
                        .font(AppFont.body)
                        .foregroundStyle(account.isFree ? Palette.textDim : Palette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let onAddAppleTV {
                        Button(Self.addLabel, action: onAddAppleTV)
                            .controlSize(.small)
                            .paidOnly(paidReason)
                    }
                }
                // With no settings read there's nothing to edit, and the
                // account group says why.
                if store.settings != nil {
                    if SettingsView.showsDefaultTV(devices: devicesStore.devices,
                                                   saved: store.settings?.defaultTVUDID) {
                        defaultTVPicker
                            .paidOnly(paidReason)
                            // Usable while a write runs, as Builds' controls
                            // are; frozen while config.yaml doesn't parse.
                            .disabled(store.parseError != nil)
                    }
                    Group {
                        // A tvOS App Development profile, which the iPhone
                        // one can't stand in for.
                        signingField("tvOS profile", $store.draft.edited.signingTvosProfile)
                        SettingsDraftButtons(store: store, group: .appleTV)
                    }
                    .paidOnly(paidReason)
                    // Frozen for a save's round trip, and while config.yaml
                    // doesn't parse, as the other rows are.
                    .disabled(store.isSaving || store.parseError != nil)
                }
            }
        }
    }

    /// Where a tvOS app's build goes when none is chosen. With none set, the
    /// CLI uses the only paired TV, and asks when there are several. A pick
    /// is written at once.
    private var defaultTVPicker: some View {
        settingRow("Default Apple TV") {
            VStack(alignment: .leading, spacing: 4) {
                Picker("", selection: SettingsView.appliedAtOnce(
                    store, devicesStore, shown: { store.shownDefaultTV }, as: { .defaultTV($0) }
                )) {
                    Text("Ask each time").tag("")
                    ForEach(SettingsView.defaultTVChoices(devicesStore.devices)) { device in
                        Text(device.name).tag(device.udid)
                    }
                    if let saved = store.settings?.defaultTVUDID, !saved.isEmpty,
                       !SettingsView.defaultTVChoices(devicesStore.devices).contains(where: { $0.udid == saved }) {
                        Text(SettingsView.notConnectedLabel(saved, remembered: devicesStore.remembered))
                            .tag(saved)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                AtOnceFailureLine(text: store.atOnceFailure[.defaultTV])
            }
        }
    }
}
