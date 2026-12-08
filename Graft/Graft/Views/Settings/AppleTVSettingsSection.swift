import SwiftUI

/// Settings › Apple TV (2.6): what only someone with an Apple TV needs, in a
/// section of its own, as jailbreak dumping has one. Add Apple TV… (the
/// pairing sheet), the tvOS profile Apple TV apps sign with, and the Default
/// Apple TV once a TV is paired. The paired TVs themselves are listed in the
/// sidebar's devices, not here.
///
/// **Nothing here looks for a TV.** Only Add Apple TV…'s sheet searches the
/// network. A search when Settings opens, or at launch, would show macOS's
/// Local Network prompt to everyone, Apple TV or not.
///
/// **On a free Apple ID it's shown disabled, never hidden**, with the reason
/// (`PaidOnly.appleTV`), as the signing fields are: an Apple TV build signs.
///
/// **The fields are the Settings card's draft** (`SettingsStore.draft`), so an
/// edit here lights both cards' Save, and either one saves everything pending.
/// This card's Save is the Settings card's own (`save`), so a save that moved
/// the Default Apple TV re-reads the device list from here too.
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
    /// The Settings card's Save: `SettingsView.saveAndRescanIfDefaultDeviceMoved`.
    let save: () async -> Void

    /// The section's own title: what anything pointing here names
    /// ("Settings › Apple TV").
    static let sectionTitle = "Apple TV"
    static let note = "Install Apple TV apps on a TV paired over Wi-Fi."
    static let addLabel = "Add Apple TV…"

    private var paidReason: String? { account.isFree ? PaidOnly.appleTV : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.titleGap) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(text: Self.sectionTitle)
                Spacer()
                // The Settings card's Revert and Save, with an edit pending
                // in either card: it's one draft.
                if store.draft.hasChanges {
                    SettingsDraftButtons(store: store, save: save)
                }
            }
            VStack(alignment: .leading, spacing: Metrics.rowGap) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Self.note)
                        .font(AppFont.body)
                        .foregroundStyle(Palette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let onAddAppleTV {
                        Button(Self.addLabel, action: onAddAppleTV)
                            .controlSize(.small)
                            .paidOnly(paidReason)
                    }
                }
                if let paidReason {
                    Text(paidReason)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // The Settings card's gate: with no settings read there's no
                // draft to edit, and that card says why.
                if store.settings != nil {
                    Group {
                        if SettingsView.showsDefaultTV(devices: devicesStore.devices,
                                                       saved: store.settings?.defaultTVUDID) {
                            defaultTVPicker
                        }
                        // A tvOS App Development profile, which the iPhone
                        // one can't stand in for.
                        signingField("tvOS profile", $store.draft.edited.signingTvosProfile)
                    }
                    .paidOnly(paidReason)
                    // Frozen for a save's round trip, and while config.yaml
                    // doesn't parse, as the Settings card's rows are.
                    .disabled(store.isSaving || store.parseError != nil)
                }
            }
            .padding(Metrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
        }
    }

    /// Where a tvOS app's build goes when none is picked. With none set, the
    /// CLI uses the only paired TV, and asks when there are several.
    private var defaultTVPicker: some View {
        settingRow("Default Apple TV") {
            Picker("", selection: $store.draft.edited.defaultTVUDID) {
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
        }
    }
}
