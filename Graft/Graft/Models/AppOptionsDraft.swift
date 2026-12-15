import Foundation

/// A pending edit to an app's options: what config said when the sheet opened,
/// and what the user has typed since.
///
/// The seven fields used to be written out four times over in EditAppSheet —
/// `@State` declarations, `init` seeds, the `hasChanges` disjunction, and the
/// `save()` ternaries — so adding an eighth meant four correct edits with
/// nothing to catch a miss. Forgetting `hasChanges` greys Save out forever on a
/// real change; forgetting `save()` drops the field silently. Neither is a
/// compile error and neither shows up in a test of the view.
///
/// Here the list exists once, `==` is synthesized, and both questions the sheet
/// asks — "is Save enabled" and "what goes on the wire" — are derived from the
/// same pair of values.
struct AppOptionsDraft: Equatable {
    /// The editable fields, as one `Equatable` value. Adding a field is an
    /// edit here and a line in `init(app:)`; everything else follows.
    struct Fields: Equatable {
        var displayName: String
        var preferredVersion: String
        var delivery: DeliveryMode
        var keepBundleId: Bool
        var stripExtensions: Bool
        var stripSupportedDevices: Bool
        var compressionLevel: Int
        /// Which LiveContainer a push goes into. See `LCPin`.
        var lcPin: LCPin
        /// Make the provisioning profile through App Store Connect
        /// (`auto_profile`, C-AUTOPROFILE).
        var autoProfile: Bool
        /// The App Store region the app's lookups use (`store_country`); nil
        /// while unset. The picker offers nil only to an app that has none,
        /// so an edit can set or change it but never send a clear.
        var storeCountry: String? = nil
        // The advanced options (spec §6). Each starts at its unset value for
        // a CLI that doesn't report them, so nothing is sent for them.
        var appVersion: String = ""
        var minimumIOS: String = ""
        var icon: IconChoice = .keep
        var infoPlist = PlistList()
        var exportEntitlements = PlistList()
        var removeWatchApp: Bool = false
        var enableDocuments: Bool = false
        var exportFakesign: Bool = false
        var thin: Bool = false

        /// `preferredVersion` as Edit App's version field holds it (D§6.4):
        /// App Store version, or IPA version for an Apple TV app. Its
        /// placeholder is Latest (Newest), so "latest" is an empty field,
        /// and a field left empty is "latest" again.
        var appStoreVersion: String {
            get { preferredVersion == AppOptionsDraft.latest ? "" : preferredVersion }
            set {
                preferredVersion = newValue.trimmingCharacters(in: .whitespaces).isEmpty
                    ? AppOptionsDraft.latest : newValue
            }
        }
    }

    /// The CLI's `preferred_version` for "no hold".
    static let latest = "latest"

    /// The icon, as the picker holds it. An enum for `LCPin`'s reason.
    enum IconChoice: Hashable {
        /// What config says: nothing to send.
        case keep
        /// Remove Graft's copy (an empty icon path).
        case remove
        /// A new image, which the CLI copies.
        case file(URL)
    }

    /// The app's LiveContainer pin, as the Edit sheet's picker holds it.
    ///
    /// An enum rather than a `String?` because `changed(_:)` already returns
    /// an optional — "unchanged" — and `String??` would make "changed to
    /// Automatic" and "unchanged" one `nil` apart. `automatic` is
    /// `--no-lc-bundle-id`; `bundleId` is `--lc-bundle-id <id>` (C-LCPIN).
    enum LCPin: Hashable {
        case automatic
        case bundleId(String)

        init(_ bundleId: String?) {
            self = bundleId.map { .bundleId($0) } ?? .automatic
        }
    }

    /// What config.yaml holds: what the app record said when the sheet
    /// opened, or what a save the sheet stayed open after has just written
    /// (`afterSaving(_:)`). The write-back baseline.
    let original: Fields
    /// What the user has typed since. Bound directly by the form.
    var edited: Fields

    init(app: AppRecord) {
        // The one `?? ""` in the codebase: an app with no display name edits as
        // an empty field, and leaving it empty must read as "unchanged", not as
        // "set it to the empty string".
        original = Fields(
            displayName: app.displayName ?? "",
            preferredVersion: app.preferredVersion,
            delivery: app.delivery,
            keepBundleId: app.keepBundleId,
            stripExtensions: app.stripExtensions,
            stripSupportedDevices: app.stripSupportedDevices,
            compressionLevel: app.compressionLevel,
            lcPin: LCPin(app.lcBundleId),
            autoProfile: app.autoProfile,
            storeCountry: app.storeCountry,
            appVersion: app.appVersion ?? "",
            minimumIOS: app.minimumIOS ?? "",
            icon: .keep,
            infoPlist: PlistList(app.infoPlist),
            exportEntitlements: PlistList(app.exportEntitlements),
            removeWatchApp: app.removeWatchApp,
            enableDocuments: app.enableDocuments,
            exportFakesign: app.exportFakesign,
            thin: app.thin
        )
        edited = original
    }

    /// This draft once `fields` are saved: they're its baseline, so
    /// `hasChanges`, `problem` and the write compare against what was just
    /// saved, not against what the sheet opened with. What's typed stays as
    /// it is, a change made while the save ran included. Edit App stays open
    /// after a save with warnings, and a change typed after it is the only
    /// one left to save.
    func afterSaving(_ fields: Fields) -> AppOptionsDraft {
        var draft = AppOptionsDraft(baseline: fields)
        draft.edited = edited
        return draft
    }

    private init(baseline: Fields) {
        original = baseline
        edited = baseline
    }

    /// Whether anything at all differs — Save's enablement, and the guard on
    /// starting a write at all.
    var hasChanges: Bool { edited != original }

    /// Take back the edits the delivery now in the picker hides or locks, so
    /// none of them goes out on Save unseen. The Edit sheet calls this on
    /// every delivery switch.
    ///
    /// - The LiveContainer pin, whenever its picker is off the sheet
    ///   (`lcPinShown` false, `EditAppSheet.offersLCPin`): a switch to
    ///   Sideload hides it.
    /// - `auto_profile`, on a switch to LiveContainer, which hides its toggle
    ///   (`EditAppSheet.offersAutoProfile`): one turned on under Sideload
    ///   would otherwise go out on Save as `--auto-profile`, out of sight.
    /// - Minimum iOS and Show its Documents in Files, on a switch to
    ///   LiveContainer, which locks both (`AdvancedOptionsSection`).
    ///
    /// Each goes back to `original`, what config holds, so only an unsaved
    /// edit is dropped. A saved value is never changed by the switch.
    mutating func revertEditsHiddenByDelivery(lcPinShown: Bool) {
        if !lcPinShown { edited.lcPin = original.lcPin }
        if edited.delivery == .livecontainer {
            edited.autoProfile = original.autoProfile
            edited.minimumIOS = original.minimumIOS
            edited.enableDocuments = original.enableDocuments
        }
    }

    /// Keep bundle ID off locks Remove the Apple Watch app on (a new bundle
    /// ID always removes it), so an unsaved edit to it is taken back.
    mutating func revertEditsLockedByBundleId() {
        if !edited.keepBundleId { edited.removeWatchApp = original.removeWatchApp }
    }

    /// Why Save can't send this edit, or nil: a version or minimum iOS the
    /// CLI would refuse, a key row with a problem (spec §7), or a list past
    /// the CLI's limits (reviewer S5). Save waits on it.
    var problem: String? { blockingProblem?.text }

    /// A key list of the form: Info.plist keys, or Export IPA…'s
    /// entitlements.
    enum KeyList: Hashable { case infoPlist, exportEntitlements }

    /// Where the form says a problem Save waits on: under Version number,
    /// under Minimum iOS, under a key row, or under a key list.
    enum ProblemPlace: Hashable {
        case version
        case minimumIOS
        case row(UUID)
        case list(KeyList)
    }

    /// The problem Save waits on (`problem`), and where the form says it.
    /// The first, in the form's order.
    var blockingProblem: (place: ProblemPlace, text: String)? {
        if !edited.appVersion.isEmpty, edited.appVersion != original.appVersion,
           !AdvancedOptions.isVersion(edited.appVersion) { return (.version, AdvancedOptions.versionProblem) }
        if !edited.minimumIOS.isEmpty, edited.minimumIOS != original.minimumIOS,
           !AdvancedOptions.isMinimumIOS(edited.minimumIOS) { return (.minimumIOS, AdvancedOptions.minimumIOSProblem) }
        let lists: [(KeyList, KeyPath<Fields, PlistList>, Bool)] = [
            (.infoPlist, \.infoPlist, true), (.exportEntitlements, \.exportEntitlements, false),
        ]
        for (name, field, refusing) in lists {
            // Only a list this edit changed, as for version and minimum iOS:
            // one left as the CLI stored it can't block a Save of something
            // else (a hand edit an older CLI loaded, a value it accepts).
            guard let list = changed(field) else { continue }
            for row in list.rows {
                if let p = AdvancedOptions.problem(of: row, in: list, refusing: refusing) { return (.row(row.id), p) }
            }
            if let p = AdvancedOptions.problem(of: list, refusing: refusing) { return (.list(name), p) }
        }
        return nil
    }

    /// The edited value of `field`, or nil when it still matches the original.
    ///
    /// nil is precisely what `ConfigStore.updateAppOptions` reads as "don't
    /// send this flag", and sending an unchanged field is not merely wasteful:
    /// the CLI writes every field it receives, so an unchanged `delivery` or
    /// `preferred_version` rewrites itself for no reason, and the store throws
    /// if the CLI's reported `changed` list doesn't match what was asked for.
    func changed<Value: Equatable>(_ field: KeyPath<Fields, Value>) -> Value? {
        let value = edited[keyPath: field]
        return value == original[keyPath: field] ? nil : value
    }
}
