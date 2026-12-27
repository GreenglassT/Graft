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
/// **Except through the person's own Xcode** (spec §5.1), when the window has
/// that route (`xcodeTV`): the row says "Free Apple ID through Xcode", Ready
/// or Needs setup, with the setup checklist until it's ready. Add Apple TV…
/// opens at once, since its sheet holds the checklist; the Default Apple TV
/// once Xcode and its Apple ID are set up (or the checklist asks for one). **The tvOS
/// profile isn't shown on a free Apple ID** (spec §5.2's amendment): Xcode
/// makes a free Apple ID's profiles, so the field could only show grayed
/// out, which read as locked.
///
/// **The Default Apple TV applies at once**, as Settings' other pickers do
/// (`SettingsView.appliedAtOnce`), and a pick that changes it re-reads the
/// device list. On a free Apple ID, a saved change also checks Xcode's setup
/// for the default again (`rechecksXcodeTV`). **The tvOS profile is
/// Settings' draft** (`SettingsStore.draft`): a typed path waits for the Save
/// under it, with Revert beside it, which act on this row's field alone.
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
    /// A free Apple ID's Apple TV through Xcode: `ContentView`'s store. Nil,
    /// in a test of something else, keeps every control paid-only.
    @ObservedOptionalObject var xcodeTV: XcodeTVStore? = nil

    /// The row's name: what anything pointing here names ("Settings › Apple
    /// TV").
    static let sectionTitle = "Apple TV"
    static let note = "Install Apple TV apps on a TV paired over Wi-Fi."
    static let addLabel = "Add Apple TV…"

    /// Why Add Apple TV… is disabled, or nil: on a free Apple ID with no
    /// Xcode route here. With one, it opens before the setup is ready: its
    /// sheet holds the checklist (spec §5.1).
    static func addLock(account: AccountMode?, xcodeTVRoute: Bool) -> String? {
        account.isFree && !xcodeTVRoute ? PaidOnly.settings : nil
    }

    /// Why the Default Apple TV is disabled, or nil: a free Apple ID's opens
    /// once `xcodeTV`, the rows about Xcode and its Apple ID, is ready (a row
    /// about a TV never locks it: choosing a TV that is set up is the way past
    /// one that isn't), and while the checklist asks for a default (several
    /// Apple TVs paired, none the default), since this picker is how.
    /// `xcodeTV` nil: no Xcode route, so the paid-only reason.
    static func defaultTVLock(account: AccountMode?, xcodeTV: XcodeTVReadiness?, asksForDefaultTV: Bool = false) -> String? {
        if asksForDefaultTV, xcodeTV != nil { return nil }
        return PaidOnly.appleTV(account, xcodeTV: xcodeTV, otherwise: PaidOnly.settings)
    }

    /// `defaultTVLock` from the window's store: the rows about Xcode and its
    /// Apple ID (`XcodeTVStore.accountReadiness`), never the default TV's own.
    static func defaultTVLock(account: AccountMode?, store: XcodeTVStore?) -> String? {
        defaultTVLock(account: account, xcodeTV: store?.accountReadiness,
                      asksForDefaultTV: store?.asksForDefaultTV ?? false)
    }

    /// Whether the saved Default Apple TV changing from `previous` to
    /// `current` (each nil before the settings were read) checks Xcode's
    /// setup for the default again: on a free Apple ID, once the settings
    /// were read. The checklist's answer for the default is the old
    /// default's ("Choose a Default Apple TV" under the picker, or another
    /// TV's Ready), so it's checked again at once, past the 5 s, "Ask each
    /// time" included. It goes by the saved value, so a pick written by
    /// another control's call (`SettingsStore.writeWanted`) counts too.
    static func rechecksXcodeTV(from previous: String??, to current: String??, account: AccountMode?) -> Bool {
        account.isFree && previous != nil && current != nil && previous != current
    }

    /// Whether the tvOS profile shows: on a paid account (or one not known
    /// yet), never on a free Apple ID, whose Apple TV apps get their profile
    /// from Xcode.
    static func showsProfile(account: AccountMode?) -> Bool {
        !account.isFree
    }

    var body: some View {
        settingRow(Self.sectionTitle) {
            VStack(alignment: .leading, spacing: Metrics.rowGap) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Self.note)
                        .font(AppFont.body)
                        // Dim while the row is a paid account's alone.
                        .foregroundStyle(Self.addLock(account: account, xcodeTVRoute: xcodeTV != nil) != nil
                                         ? Palette.textDim : Palette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let onAddAppleTV {
                        Button(Self.addLabel, action: onAddAppleTV)
                            .controlSize(.small)
                            .paidOnly(Self.addLock(account: account, xcodeTVRoute: xcodeTV != nil))
                    }
                }
                // A free Apple ID's way to an Apple TV: Ready, or the
                // checklist that says what's left.
                if account.isFree, let xcodeTV {
                    XcodeTVChecklistView(store: xcodeTV, tv: nil, rowsWhenReady: false)
                }
                // With no settings read there's nothing to edit, and the
                // account group says why.
                if store.settings != nil {
                    if SettingsView.showsDefaultTV(devices: devicesStore.devices,
                                                   saved: store.settings?.defaultTVUDID) {
                        defaultTVPicker
                            .paidOnly(Self.defaultTVLock(account: account, store: xcodeTV))
                            // Usable while a write runs, as Builds' controls
                            // are; frozen while config.yaml doesn't parse.
                            .disabled(store.parseError != nil)
                    }
                    if Self.showsProfile(account: account) {
                        Group {
                            // A tvOS App Development profile, which the
                            // iPhone one can't stand in for.
                            signingField("tvOS profile", $store.draft.edited.signingTvosProfile)
                            SettingsDraftButtons(store: store, group: .appleTV)
                        }
                        // Frozen for a save's round trip, and while
                        // config.yaml doesn't parse, as the other rows are.
                        .disabled(store.isSaving || store.parseError != nil)
                    }
                }
            }
        }
        // The saved Default Apple TV changed, whichever call wrote it: Xcode's
        // setup for the default, checked again at once (`rechecksXcodeTV`).
        .onChangeWithPrevious(of: store.settings.map(\.defaultTVUDID)) { previous, current in
            guard Self.rechecksXcodeTV(from: previous, to: current, account: account), let xcodeTV else { return }
            Task { await xcodeTV.refresh(tv: nil, force: true) }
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
                .controlText()
                .labelsHidden()
                .pickerStyle(.menu)
                AtOnceFailureLine(text: store.atOnceFailure[.defaultTV])
            }
        }
    }
}
