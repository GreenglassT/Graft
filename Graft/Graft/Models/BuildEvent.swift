import Foundation

struct AppRecord: Decodable, Identifiable, Hashable {
    let name: String
    let bundleId: String
    let preferredVersion: String
    let tweaks: [String]
    let displayName: String?
    let delivery: DeliveryMode
    let autoProfile: Bool
    // Cyan options. Required, like every other field here — see init(from:).
    let keepBundleId: Bool
    let stripExtensions: Bool
    let stripSupportedDevices: Bool
    let compressionLevel: Int
    /// The config's account, repeated on every app. `ConfigStore.account`
    /// reads `--list`'s own `account` event first; this is what it falls back
    /// on for a CLI that predates that event and still has apps to describe.
    /// Optional, unlike the rest: it is config-wide rather than this app's, a
    /// CLI from before free mode never sends it, and an app must not stop
    /// decoding over a field that is not about the app.
    let account: AccountMode?
    /// The LiveContainer this app is pinned to (`lc_bundle_id:`), or nil when
    /// it is not: the CLI then picks one per push (`lc_discovery.choose`).
    let lcBundleId: String?
    /// Whether the CLI reported the pin at all (C-LCPIN). Separate from
    /// `lcBundleId == nil`, which on its own cannot tell "unpinned" from "a
    /// CLI too old to say" — and the second also has no `--lc-bundle-id` to
    /// send, so the Edit sheet offers the picker only when this is true.
    let reportsLCPin: Bool
    /// The app's own `profile:` path in config.yaml, or nil. It outranks
    /// `autoProfile` (`signer._plan_profile`), so the Profile cell names it
    /// rather than saying "auto" for a build that signs with this file.
    /// Optional: no CLI before it sends it.
    let profileOverride: String?
    /// The App Store this app was found in (`store_country:`), which its
    /// update check and artwork ask; nil when unset (this Mac's region's
    /// store, then the US: `host.look_up`).
    let storeCountry: String?
    /// Whether the CLI reported the store at all, for `reportsLCPin`'s
    /// reason: only then is there a `--store-country` to send, so only then
    /// does the Edit sheet show its store picker.
    let reportsStoreCountry: Bool
    /// Whether installing it needs Developer Mode on the phone: true when it
    /// is signed with a development profile, which the app can't read for
    /// itself (the CLI's `developer_mode.needed`); false for ad hoc,
    /// enterprise or LiveContainer; nil when its profile couldn't be read, or
    /// from a CLI before 2.3. The device page's Developer Mode row reads it
    /// (`DeviceStatStrip.developerModeMatters`).
    let needsDeveloperMode: Bool?
    // The advanced options (`app_options.FIELDS`).
    let appVersion: String?
    let minimumIOS: String?
    /// The full path of Graft's copy of the chosen icon, or nil.
    let icon: String?
    /// As JSONSerialization reads them once decoded (`readListsExactly`), so
    /// a stored real stays a real.
    private(set) var infoPlist: [String: PlistValue]
    private(set) var exportEntitlements: [String: PlistValue]
    let removeWatchApp: Bool
    let enableDocuments: Bool
    let exportFakesign: Bool
    let thin: Bool
    /// iPhone and iPad, or Apple TV (2.6). iOS from a CLI before 2.6, which
    /// had only iOS apps.
    let platform: AppPlatform
    /// Whether the CLI reported them at all (`reportsLCPin`'s reason): Edit
    /// App shows their rows only then, since an older CLI has no flags to
    /// send for them.
    let reportsAdvancedOptions: Bool

    var id: String { name }

    /// The name a person reads: the display name, or the config's short name
    /// (`name`, which the CLI and its commands take) when there's none. What
    /// the sidebar shows, and every title and sentence that names the app.
    var shownName: String {
        guard let displayName, !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return name }
        return displayName
    }

    enum CodingKeys: String, CodingKey {
        case name, tweaks, delivery, account
        case storeCountry = "store_country"
        case lcBundleId = "lc_bundle_id"
        case profileOverride = "profile_override"
        case bundleId = "bundle_id"
        case preferredVersion = "preferred_version"
        case displayName = "display_name"
        case autoProfile = "auto_profile"
        case keepBundleId = "keep_bundle_id"
        case stripExtensions = "strip_extensions"
        case stripSupportedDevices = "strip_supported_devices"
        case compressionLevel = "compression_level"
        case needsDeveloperMode = "needs_developer_mode"
        case appVersion = "app_version"
        case minimumIOS = "minimum_ios"
        case icon
        case infoPlist = "info_plist"
        case exportEntitlements = "export_entitlements"
        case removeWatchApp = "remove_watch_app"
        case enableDocuments = "enable_documents"
        case exportFakesign = "export_fakesign"
        case thin
        case platform
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        bundleId = try c.decode(String.self, forKey: .bundleId)
        // Every remaining field is required. AppRecord is no longer
        // display-only: EditAppSheet seeds its state from it, diffs against it
        // in hasChanges, and writes the diff back. A defaulted value would be
        // indistinguishable from a real one and could get written back as a
        // lie — a missing `delivery` silently "becoming" sideload, or a
        // missing `compression_level` showing 6 next to a config that says 9,
        // so that nudging the stepper to 7 writes 9 → 7. That applies to the
        // four cyan keys exactly as it does to the other four; the CLI's
        // --list handler emits all eight unconditionally, so an absent key
        // means a real mismatch, and failing the decode surfaces it instead of
        // quietly seeding the editor with a fabricated baseline.
        //
        // displayName is the one true optional: `null` is a meaningful value
        // (no custom name), not a missing key.
        preferredVersion = try c.decode(String.self, forKey: .preferredVersion)
        tweaks = try c.decode([String].self, forKey: .tweaks)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        delivery = try c.decode(DeliveryMode.self, forKey: .delivery)
        autoProfile = try c.decode(Bool.self, forKey: .autoProfile)
        keepBundleId = try c.decode(Bool.self, forKey: .keepBundleId)
        stripExtensions = try c.decode(Bool.self, forKey: .stripExtensions)
        stripSupportedDevices = try c.decode(Bool.self, forKey: .stripSupportedDevices)
        compressionLevel = try c.decode(Int.self, forKey: .compressionLevel)
        // `try?`: an account spelling this app does not know reads as "not
        // known", which disables nothing, rather than dropping the app.
        account = (try? c.decodeIfPresent(AccountMode.self, forKey: .account)) ?? nil
        // Optional like `account`, and for the same reason: absent from every
        // CLI before C-LCPIN, and not worth dropping the app over.
        reportsLCPin = c.contains(.lcBundleId)
        lcBundleId = (try? c.decodeIfPresent(String.self, forKey: .lcBundleId)) ?? nil
        profileOverride = (try? c.decodeIfPresent(String.self, forKey: .profileOverride)) ?? nil
        reportsStoreCountry = c.contains(.storeCountry)
        storeCountry = (try? c.decodeIfPresent(String.self, forKey: .storeCountry)) ?? nil
        // Optional, for `account`'s reason: no CLI before 2.3 sends it.
        needsDeveloperMode = (try? c.decodeIfPresent(Bool.self, forKey: .needsDeveloperMode)) ?? nil
        // Present together from a CLI that has them, and decoded strictly
        // there, not with `try?`: a list defaulted to empty would go back
        // whole on the next save, without the keys it lost (the eight
        // fields' reason above). From an older CLI, each reads as unset.
        reportsAdvancedOptions = c.contains(.infoPlist)
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion)
        minimumIOS = try c.decodeIfPresent(String.self, forKey: .minimumIOS)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        infoPlist = try c.decodeIfPresent([String: PlistValue].self, forKey: .infoPlist) ?? [:]
        exportEntitlements = try c.decodeIfPresent([String: PlistValue].self, forKey: .exportEntitlements) ?? [:]
        removeWatchApp = try c.decodeIfPresent(Bool.self, forKey: .removeWatchApp) ?? false
        enableDocuments = try c.decodeIfPresent(Bool.self, forKey: .enableDocuments) ?? false
        exportFakesign = try c.decodeIfPresent(Bool.self, forKey: .exportFakesign) ?? false
        thin = try c.decodeIfPresent(Bool.self, forKey: .thin) ?? false
        // `try?`: a platform this copy doesn't know costs the platform (read
        // as iOS), never the app.
        platform = (try? c.decodeIfPresent(AppPlatform.self, forKey: .platform)) ?? .ios
    }
}

/// Which devices an app of each platform builds for (2.6).
enum DevicePlatformFilter {
    /// `devices` an app of `platform` builds for: Apple TVs for tvOS,
    /// everything else (iPhones and iPads) for iOS.
    static func devices(_ devices: [DeviceRecord], for platform: AppPlatform) -> [DeviceRecord] {
        devices.filter { $0.platform == platform }
    }
}

/// What an app runs on (2.6): `AppRecord.platform`, `DeviceRecord.platform`.
enum AppPlatform: String, Decodable, Hashable {
    case ios
    case tvos

    /// How a sentence names the devices it builds for.
    var devicesLabel: String { self == .tvos ? "Apple TV" : "iPhone or iPad" }
}

struct AppAddedRecord: Decodable, Hashable {
    let name: String
    let bundleId: String
    let displayName: String
    let delivery: DeliveryMode

    enum CodingKeys: String, CodingKey {
        case name, delivery
        case bundleId = "bundle_id"
        case displayName = "display_name"
    }
}

struct AppRemovedRecord: Decodable, Hashable {
    let name: String
    let bundleId: String

    enum CodingKeys: String, CodingKey {
        case name
        case bundleId = "bundle_id"
    }
}

struct AppUpdatedRecord: Decodable, Hashable {
    let name: String
    let changed: [String]
    /// What the CLI warned about on the way (`log` events sourced
    /// `warning`), such as a per-app `profile:` that outranks the
    /// `auto_profile` just turned on. Not part of the event: filled in by
    /// `ConfigStore.updateAppOptions` from the same run.
    var warnings: [String] = []

    enum CodingKeys: String, CodingKey {
        case name, changed
    }
}

struct CachedIPARecord: Decodable, Hashable {
    /// True if the build pipeline would have a file to use. When false, all
    /// other fields are empty/zero — the CLI omits them in the "missing" event.
    let exists: Bool
    let app: String
    let bundleId: String
    let version: String
    let filename: String
    let path: String
    let sizeBytes: Int
    /// The app's platform as the staging left it (`ipa-provided`, 2.6): a
    /// new app's first IPA can make it an Apple TV app. nil otherwise.
    var platform: AppPlatform? = nil
    /// From `--provide-ipa`'s `ipa-provided` only: the version builds use
    /// rather than this IPA (a newer copy staged, or the version the app is
    /// held at), nil when they use it. The app's page offers the hold then
    /// (`AppStoreStore.Staged.holdOffer`, the 2.6 hands-on's F1).
    var buildsFromInstead: String? = nil
    /// From `--cached-ipa`: the CLI can `--save-ipa` this file. An older CLI,
    /// without the verb, says nothing, and the page offers no Save IPA…
    /// (`SaveIPA.offers`).
    var savesIPA: Bool = false

    enum CodingKeys: String, CodingKey {
        case exists, app, version, filename, path, platform
        case bundleId = "bundle_id"
        case sizeBytes = "size_bytes"
    }
}

/// Why Graft can't use an IPA (`ipa-info`'s `reason`). `unknown` is one a
/// later CLI added; the From IPA tab says its damaged line for it.
enum IPAInfoReason: Hashable {
    case missing, notAllowed, notIPA, damaged, noApp, badInfo, unsafeLinks, badLayout, unknown

    init(wire: String) {
        switch wire {
        case CLIContract.IPAUnusable.missing: self = .missing
        case CLIContract.IPAUnusable.notAllowed: self = .notAllowed
        case CLIContract.IPAUnusable.notIPA: self = .notIPA
        case CLIContract.IPAUnusable.damaged: self = .damaged
        case CLIContract.IPAUnusable.noApp: self = .noApp
        case CLIContract.IPAUnusable.badInfo: self = .badInfo
        case CLIContract.IPAUnusable.unsafeLinks: self = .unsafeLinks
        case CLIContract.IPAUnusable.badLayout: self = .badLayout
        default: self = .unknown
        }
    }
}

/// `--inspect-ipa`'s answer about an IPA on disk (`ipa-info`): what it is,
/// read without unzipping it, and what adding it would do; or, `ok` false,
/// why Graft can't use it. Everything but `ok`, `path` and `filename` is
/// optional, so a field a later CLI drops or adds never fails the decode.
struct IPAInfoRecord: Decodable, Hashable {
    let ok: Bool
    let path: String
    let filename: String
    var reason: IPAInfoReason? = nil
    var sizeBytes: Int? = nil
    var bundleId: String? = nil
    var version: String? = nil
    var displayName: String? = nil
    var nameSource: String? = nil
    /// The key the add would write now, de-duplicated by the CLI
    /// (`config.free_app_key`), so the sheet shows the name it will make.
    var suggestedName: String? = nil
    var minimumIOS: String? = nil
    var deviceFamily: [String]? = nil
    var encrypted: Bool? = nil
    var decryptReady: Bool? = nil
    var configuredAs: String? = nil
    /// `configuredAs` matched only ignoring case: this file can't be that
    /// app's IPA (`--provide-ipa` compares exactly).
    var bundleIdCaseDiffers: Bool? = nil
    var buildsFromInstead: String? = nil
    /// iPhone and iPad, or Apple TV (2.6); nil from an older CLI (iOS).
    var platform: AppPlatform? = nil
    /// `ok` false: the CLI's line, written for Terminal. The app shows it
    /// only for `badLayout` (`FromIPAText.line(for:message:)`).
    var message: String? = nil

    /// What the From IPA tab needs to fill itself in.
    var isUsable: Bool { ok && bundleId != nil && displayName != nil && suggestedName != nil }

    /// The IPA names the app neither way, so its name is the bundle id.
    var namedByBundleID: Bool { nameSource == "bundle_id" }

    enum CodingKeys: String, CodingKey {
        case ok, path, filename, reason, version, encrypted
        case sizeBytes = "size_bytes"
        case bundleId = "bundle_id"
        case displayName = "display_name"
        case nameSource = "name_source"
        case suggestedName = "suggested_name"
        case minimumIOS = "minimum_ios"
        case deviceFamily = "device_family"
        case decryptReady = "decrypt_ready"
        case configuredAs = "configured_as"
        case bundleIdCaseDiffers = "bundle_id_case_differs"
        case buildsFromInstead = "builds_from_instead"
        case platform, message
    }

    /// An Apple TV app's IPA (2.6).
    var isAppleTV: Bool { platform == .tvos }
}

extension IPAInfoRecord {
    // In an extension, so the memberwise initializer (tests, renders) stays.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            ok: try c.decode(Bool.self, forKey: .ok),
            path: try c.decode(String.self, forKey: .path),
            filename: try c.decode(String.self, forKey: .filename),
            reason: try c.decodeIfPresent(String.self, forKey: .reason).map(IPAInfoReason.init(wire:)),
            sizeBytes: try c.decodeIfPresent(Int.self, forKey: .sizeBytes),
            bundleId: try c.decodeIfPresent(String.self, forKey: .bundleId),
            version: try c.decodeIfPresent(String.self, forKey: .version),
            displayName: try c.decodeIfPresent(String.self, forKey: .displayName),
            nameSource: try c.decodeIfPresent(String.self, forKey: .nameSource),
            suggestedName: try c.decodeIfPresent(String.self, forKey: .suggestedName),
            minimumIOS: try c.decodeIfPresent(String.self, forKey: .minimumIOS),
            deviceFamily: try c.decodeIfPresent([String].self, forKey: .deviceFamily),
            encrypted: try c.decodeIfPresent(Bool.self, forKey: .encrypted),
            decryptReady: try c.decodeIfPresent(Bool.self, forKey: .decryptReady),
            configuredAs: try c.decodeIfPresent(String.self, forKey: .configuredAs),
            bundleIdCaseDiffers: try c.decodeIfPresent(Bool.self, forKey: .bundleIdCaseDiffers),
            buildsFromInstead: try c.decodeIfPresent(String.self, forKey: .buildsFromInstead),
            platform: (try? c.decodeIfPresent(AppPlatform.self, forKey: .platform)) ?? nil,
            message: try c.decodeIfPresent(String.self, forKey: .message)
        )
    }
}

/// One IPA sitting in the cache, as its own Info.plist describes it.
///
/// The cache half of the device pane's join: the phone says what is installed,
/// this says what is staged, and a row with both can be added and built with
/// no network. `CachedIPARecord` cannot serve this — it answers for a *config
/// app name*, and every app this is asked about is one that is not in the
/// config yet.
struct StagedIPARecord: Decodable, Hashable {
    let bundleId: String
    let version: String
    /// From the IPA's own plist, so the prefilled sheet reads "ExamplePlayer"
    /// rather than a slug — and so the decrypt card, which has no device
    /// listing behind it, can prefill at all.
    let displayName: String
    let filename: String
    let path: String
    let sizeBytes: Int
    /// Whether this is the file a build would reach for. Decided by the CLI,
    /// which owns `find_in_cache`'s version rule; two versions of one app can
    /// both be staged.
    let preferred: Bool
    /// Bundle paths a dump removed to make this IPA verify.
    let stripped: [String]
    /// The plain-language capabilities that went with them.
    ///
    /// **nil is not empty.** `[]` means something looked and found no
    /// capability worth naming — a widget that goes missing is visibly
    /// missing. `nil` covers three things this side cannot tell apart on its
    /// own: no sidecar at all (a complete dump), one that will not parse, and
    /// one that predates this field. `stripped` is the tell — empty alongside
    /// a nil `lost` means the first two, non-empty alongside a nil `lost`
    /// means the sidecar is just old. Only the `[]` case may ever carry a
    /// reassurance to the user, so it is kept apart from the wire all the way
    /// to the copy.
    let lost: [String]?
    /// Removed bundle path → `"essential"` / `"major"` / `"cosmetic"`.
    ///
    /// Empty when unrecorded — and, on this side only, also when the key is
    /// renamed away: `decodeIfPresent` returns nil for an absent key or an
    /// explicit null, so `?? [:]` swallows those two indistinguishably. A
    /// present value of the *wrong type* throws instead and takes the whole
    /// record down, which is the louder and better outcome. Either way, empty
    /// must be read the way `StrippedNote`'s docstring on the Python side says:
    /// "nobody recorded one," never "nothing essential was lost." A reader
    /// joining this against `stripped` hunting an `"essential"` match has to
    /// fall through to the same neutral line for an empty map, not treat it
    /// as cleared.
    let importance: [String: String]
    /// iPhone and iPad, or Apple TV (2.6); nil from an older CLI (iOS).
    var platform: AppPlatform? = nil

    enum CodingKeys: String, CodingKey {
        case version, filename, path, preferred, stripped, lost, importance, platform
        case bundleId = "bundle_id"
        case displayName = "display_name"
        case sizeBytes = "size_bytes"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bundleId = try c.decode(String.self, forKey: .bundleId)
        version = try c.decode(String.self, forKey: .version)
        displayName = try c.decode(String.self, forKey: .displayName)
        filename = try c.decode(String.self, forKey: .filename)
        path = try c.decode(String.self, forKey: .path)
        sizeBytes = try c.decode(Int.self, forKey: .sizeBytes)
        preferred = try c.decode(Bool.self, forKey: .preferred)
        stripped = try c.decodeIfPresent([String].self, forKey: .stripped) ?? []
        lost = try c.decodeIfPresent([String].self, forKey: .lost)
        importance = try c.decodeIfPresent([String: String].self, forKey: .importance) ?? [:]
        platform = (try? c.decodeIfPresent(AppPlatform.self, forKey: .platform)) ?? nil
    }
}

/// One staged IPA removed from the cache.
///
/// `alsoRemoved` names the `.stripped.json` sidecar when there was one — the
/// deletion is two files and the event says so, rather than leaving the caller
/// to infer that a sidecar went with it.
struct StagedIPADeletedRecord: Decodable, Hashable {
    let filename: String
    let alsoRemoved: [String]

    enum CodingKeys: String, CodingKey {
        case filename
        case alsoRemoved = "also_removed"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filename = try c.decode(String.self, forKey: .filename)
        alsoRemoved = try c.decodeIfPresent([String].self, forKey: .alsoRemoved) ?? []
    }
}

/// `--delete-staged` refused: `filename` is the last staged IPA some
/// configured app can build from, and `usedBy` names which — the same shape
/// `TweakInUseRecord.usedBy` carries, and for the same reason: recovering
/// this list by scraping the "is the only staged IPA for: ..." sentence out
/// of stderr was `--delete-tweak`'s own shipped defect before it had this
/// event. Emitted just before the CLI's refusal is raised.
struct StagedIPAInUseRecord: Decodable, Hashable {
    let filename: String
    let usedBy: [String]

    enum CodingKeys: String, CodingKey {
        case filename
        case usedBy = "used_by"
    }
}

/// One staged IPA handed to PlayCover for installation on this Mac.
///
/// Emitted the moment `open -b io.playcover.PlayCover` succeeds — which means
/// the file was handed over, **not** that PlayCover finished installing it.
/// The CLI then waits for the install, up to two minutes, and ends with
/// `playcover-installed` or `playcover-install-unconfirmed`; in between the
/// app says "Waiting for PlayCover to install <displayName>…".
///
/// Named `handed-to-playcover` on the wire, not `installed-to-mac` — the verb
/// that triggers this (`--install-to-mac`) describes the user's intent, which
/// is fine for a command, but that same word as an *event* name would assert
/// a finished install nothing here can observe. This app renders off the
/// event name, not off this comment.
struct HandedToPlayCoverRecord: Decodable, Hashable {
    let filename: String
    let path: String
    let bundleId: String
    /// The app's name, from the archive. Optional: a CLI before 2.3 didn't
    /// send it.
    let displayName: String?

    enum CodingKeys: String, CodingKey {
        case filename, path
        case bundleId = "bundle_id"
        case displayName = "display_name"
    }
}

/// What Graft did to an app's two PlayCover settings once it was installed
/// (spec 5d item 1): the keys its first-handoff defaults turned off, and the
/// keys PlayCover changed that Graft put back. Key names as the CLI sends
/// them, "keymapping" and "playChain"; empty when nothing.
struct PlayCoverSettingsChange: Hashable {
    var disabled: [String] = []
    var restored: [String] = []

    init(disabled: [String] = [], restored: [String] = []) {
        self.disabled = disabled
        self.restored = restored
    }

    fileprivate init<K: CodingKey>(
        _ c: KeyedDecodingContainer<K>, disabled: K, restored: K
    ) throws {
        self.disabled = try c.decodeIfPresent([String].self, forKey: disabled) ?? []
        self.restored = try c.decodeIfPresent([String].self, forKey: restored) ?? []
    }
}

/// PlayCover installed the handed app: its copy carries the handed version
/// and build, written since the handoff began.
struct PlayCoverInstalledRecord: Decodable, Hashable {
    let bundleId: String
    let version: String
    let displayName: String?
    let settings: PlayCoverSettingsChange

    enum CodingKeys: String, CodingKey {
        case version
        case bundleId = "bundle_id"
        case displayName = "display_name"
        case settingsDisabled = "settings_disabled"
        case settingsRestored = "settings_restored"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bundleId = try c.decode(String.self, forKey: .bundleId)
        version = try c.decode(String.self, forKey: .version)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        settings = try PlayCoverSettingsChange(c, disabled: .settingsDisabled, restored: .settingsRestored)
    }
}

/// The wait for PlayCover's install ran out (`waitedSeconds`), with PlayCover
/// still installing or failed. Not a failure: the CLI exits 0.
struct PlayCoverInstallUnconfirmedRecord: Decodable, Hashable {
    let bundleId: String
    let waitedSeconds: Double
    let displayName: String?
    let settings: PlayCoverSettingsChange

    enum CodingKeys: String, CodingKey {
        case bundleId = "bundle_id"
        case waitedSeconds = "waited_s"
        case displayName = "display_name"
        case settingsDisabled = "settings_disabled"
        case settingsRestored = "settings_restored"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bundleId = try c.decode(String.self, forKey: .bundleId)
        waitedSeconds = try c.decode(Double.self, forKey: .waitedSeconds)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        settings = try PlayCoverSettingsChange(c, disabled: .settingsDisabled, restored: .settingsRestored)
    }
}

/// What `--export-ipa` wrote: the app's tweak-injected IPA, at the path the
/// Save panel chose: unsigned, unless the app's export options had cyan
/// fakesign it or sign its main binary with entitlements (`signing`). The
/// export's last event before `build-end`.
///
/// `dryRun` is a preview's: it names where the file would go, `sizeBytes` is
/// nil and nothing was written, so nothing should offer to show it.
struct IPAExportedRecord: Decodable, Hashable {
    let app: String
    let version: String
    /// Absolute.
    let path: String
    let filename: String
    let sizeBytes: Int?
    /// The app's tweaks, as config.yaml lists them.
    let tweaks: [String]
    /// A file was already there, and the export replaced it (`--overwrite`).
    let replaced: Bool
    let dryRun: Bool
    /// cyan fakesigned it (the app's `export_fakesign`); nil from a CLI
    /// before the export options, which never did.
    let fakesigned: Bool?
    /// cyan merged the app's `export_entitlements` into the main binary,
    /// which signs it ad hoc, fakesigned or not; nil from an older CLI.
    let signedWithEntitlements: Bool?

    enum CodingKeys: String, CodingKey {
        case app, version, path, filename, tweaks, replaced, fakesigned
        case sizeBytes = "size_bytes"
        case dryRun = "dry_run"
        case signedWithEntitlements = "signed_with_entitlements"
    }

    /// How the file is signed, in the CLI's words (`_export_ipa`'s stage
    /// line). Never "unsigned" once entitlements went in: cyan's `-x` signs
    /// the main binary ad hoc with them.
    static func signing(fakesigned: Bool, withEntitlements: Bool) -> String {
        switch (fakesigned, withEntitlements) {
        case (true, true): return "fakesigned, with the entitlements"
        case (true, false): return "fakesigned"
        case (false, true): return "its main binary signed ad hoc with the entitlements"
        case (false, false): return "unsigned"
        }
    }

    var signing: String {
        Self.signing(fakesigned: fakesigned == true, withEntitlements: signedWithEntitlements == true)
    }
}

/// What `--save-ipa` wrote: the staged IPA a build would use, byte for byte,
/// at the path it was given (the app page's Save IPA…, `SaveIPA`). Not part
/// of a build stream.
///
/// `dryRun` is a preview's: it names the staged file and where it would go,
/// `sha256` is nil and nothing was written.
struct IPASavedRecord: Decodable, Hashable {
    let app: String
    /// Absolute: where the CLI wrote it. For the app, a staging folder's
    /// file until it's placed (`placed(at:)`).
    let path: String
    let version: String
    let bundleId: String
    let size: Int
    /// Of the bytes written; nil for a dry run.
    let sha256: String?
    /// The staged file it copied. Optional so a record without it decodes.
    var source: String? = nil
    var replaced: Bool = false
    var dryRun: Bool = false

    enum CodingKeys: String, CodingKey {
        case app, path, version, size, sha256, source, replaced
        case bundleId = "bundle_id"
        case dryRun = "dry_run"
    }

    /// This record, for the file now at `url`: what the page's "Saved …"
    /// line and Show in Finder name, rather than the staging folder's.
    func placed(at url: URL, replaced: Bool) -> IPASavedRecord {
        IPASavedRecord(
            app: app, path: url.path, version: version, bundleId: bundleId, size: size,
            sha256: sha256, source: source, replaced: replaced, dryRun: dryRun
        )
    }

    /// The file's name, as Finder shows it.
    var filename: String { URL(fileURLWithPath: path).lastPathComponent }
}

// In an extension, so the memberwise initializer stays.
extension IPASavedRecord {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = try c.decode(String.self, forKey: .app)
        path = try c.decode(String.self, forKey: .path)
        version = try c.decode(String.self, forKey: .version)
        bundleId = try c.decode(String.self, forKey: .bundleId)
        size = try c.decode(Int.self, forKey: .size)
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        replaced = try c.decodeIfPresent(Bool.self, forKey: .replaced) ?? false
        dryRun = try c.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false
    }
}

/// What is published for one library file, against what it holds.
///
/// Emitted for *every* file, including ones nothing publishes — anything built
/// from source is in no index at all. "We looked and found nothing" and "we
/// never looked" have to be distinguishable from here, which is why `latest`
/// being nil is a real answer rather than a missing event.
struct TweakUpdateRecord: Decodable, Hashable {
    /// The library row this answers for. Keyed by filename, not package id:
    /// two files can carry the same package (`1.1.8` and `1.1.8-jailed` sit in
    /// this library today) and either may be the one attached to an app.
    let filename: String
    let packageId: String?
    let installed: String?
    let latest: String?
    /// A repo URL, or `canister`. Shown to the user, so it names somewhere
    /// they could go and look rather than just asserting an update exists.
    let source: String?
    /// The CLI's verdict, not something to re-derive here. Debian version
    /// comparison is `repo.version_key`'s job — `1.10` after `1.9`, `1.0~beta`
    /// before `1.0` — and a second implementation in Swift would be a second
    /// thing to be wrong.
    let updateAvailable: Bool
    /// The lookup could not be made at all — offline, or the service refused
    /// — which is not "nothing newer" (that is `latest` nil with this false).
    /// The summary already counts these (`TweakUpdatesEndRecord.unchecked`);
    /// this says *which* rows. False when absent, from a CLI too old to say.
    var unchecked: Bool = false
    /// The update comes from the tweak's own source, over HTTPS, with a
    /// published checksum (2.3.1 A1). One that isn't runs only on the
    /// person's OK (`--trust-tweak`); `unverifiedReason` says why. False
    /// when absent: what's missing never reads as verified.
    var verified: Bool = false
    var unverifiedReason: String? = nil
    /// What `--trust-tweak` takes to confirm exactly this update.
    var confirmKey: String? = nil

    enum CodingKeys: String, CodingKey {
        case filename, installed, latest, source, unchecked, verified
        case packageId = "package_id"
        case updateAvailable = "update_available"
        case unverifiedReason = "unverified_reason"
        case confirmKey = "confirm_key"
    }
}

extension TweakUpdateRecord {
    /// Written out for `unchecked` alone: a synthesised decoder reads a
    /// non-optional `Bool` with `decode`, default value or not, so a CLI that
    /// does not send it would fail the whole row. In an extension so the
    /// memberwise initialiser survives.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filename = try c.decode(String.self, forKey: .filename)
        packageId = try c.decodeIfPresent(String.self, forKey: .packageId)
        installed = try c.decodeIfPresent(String.self, forKey: .installed)
        latest = try c.decodeIfPresent(String.self, forKey: .latest)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        updateAvailable = try c.decode(Bool.self, forKey: .updateAvailable)
        unchecked = try c.decodeIfPresent(Bool.self, forKey: .unchecked) ?? false
        verified = try c.decodeIfPresent(Bool.self, forKey: .verified) ?? false
        unverifiedReason = try c.decodeIfPresent(String.self, forKey: .unverifiedReason)
        confirmKey = try c.decodeIfPresent(String.self, forKey: .confirmKey)
    }
}

struct TweakUpdatesEndRecord: Decodable, Hashable {
    let checked: Int
    let outdated: Int
    /// How many could not be looked up at all — offline, or the service
    /// refused. Never folded into "up to date": that is the one claim this
    /// feature must not make without evidence.
    let unchecked: Int
}

/// The result of actually performing one update.
///
/// `updated: false` is a real answer, not a failure: "there is nothing newer"
/// is what a caller acting on a badge from ten minutes ago deserves to be told
/// plainly rather than as an error.
struct TweakUpdatedRecord: Decodable, Hashable {
    let filename: String
    let newFilename: String?
    let updated: Bool
    let reason: String?
    let installed: String?
    let latest: String?
    /// The apps re-pointed from the old file to the new one. Empty for an
    /// orphan, and empty when the download replaced the file in place.
    let apps: [String]?
    /// The repo served the same filename, so every app already points at it
    /// and nothing needed re-attaching.
    let replacedInPlace: Bool?
    /// Where the previous build was kept, so a bad update can be undone.
    let rollback: String?
    /// Set when the swap got partway: the download landed and `apps` names the
    /// ones actually re-pointed. Not a failed update — a partial one.
    let error: String?

    enum CodingKeys: String, CodingKey {
        case filename, updated, reason, installed, latest, apps, rollback, error
        case newFilename = "new_filename"
        case replacedInPlace = "replaced_in_place"
    }
}

/// One app installed on a connected device — a candidate to decrypt.
///
/// `encrypted` is the whole point of listing them: a FairPlay-encrypted App
/// Store app is what a dump tool (bagbak, frida-ios-dump) attaches to, while a
/// sideload is already decrypted and dumping it does nothing. Derived on the
/// CLI side from `SignerIdentity`, verified against a real device.
struct DeviceAppRecord: Decodable, Hashable, Identifiable {
    let bundleId: String
    let name: String
    let version: String
    let encrypted: Bool
    /// Whether this app is on screen right now.
    ///
    /// Decoded with a `false` default rather than required, so a `graft`
    /// older than this field lists apps normally instead of failing to decode
    /// the whole row — the same treatment every other added field gets here.
    ///
    /// It decides which backend can dump the app: frida-ios-dump attaches, and
    /// only the frontmost app is reliably attachable (iOS freezes a
    /// backgrounded app, which keeps its pid and then times out the attach).
    let frontmost: Bool
    /// Where the app's real icon lives on disk, when `--with-icons` asked the
    /// CLI to resolve one. Absent, not null, when there is none — a
    /// LiveContainer-delivered app is not a top-level install, so SpringBoard
    /// has never had an icon for it to hand back.
    let iconPath: String?

    var id: String { bundleId }

    enum CodingKeys: String, CodingKey {
        case name, version, encrypted, frontmost
        case bundleId = "bundle_id"
        case iconPath = "icon_path"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bundleId = try c.decode(String.self, forKey: .bundleId)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decode(String.self, forKey: .version)
        encrypted = try c.decode(Bool.self, forKey: .encrypted)
        frontmost = try c.decodeIfPresent(Bool.self, forKey: .frontmost) ?? false
        iconPath = try c.decodeIfPresent(String.self, forKey: .iconPath)
    }

    init(
        bundleId: String, name: String, version: String, encrypted: Bool,
        frontmost: Bool = false, iconPath: String? = nil
    ) {
        self.bundleId = bundleId
        self.name = name
        self.version = version
        self.encrypted = encrypted
        self.frontmost = frontmost
        self.iconPath = iconPath
    }
}

struct DeviceAppsEndRecord: Decodable, Hashable {
    let count: Int
    let encrypted: Int
}

/// A finished decryption dump: where the decrypted IPA landed.
///
/// Emitted once bagbak has dumped the app *and* the CLI has verified every
/// binary is cryptid 0 — so a `decrypt-end` is a promise the staged IPA will
/// pass the build's own stage 2.5, not just that a file was written.
/// Whether the device can dump an app right now, and what is blocking it.
///
/// The answer to "why is decrypting so hit-or-miss": a dump has several
/// preconditions — jailbreak, SSH, an app actually in the foreground — and each
/// used to be discovered by starting one and waiting for a timeout that named
/// none of them. This is that list, checked up front.
struct DecryptCheckRecord: Decodable, Hashable {
    struct Check: Decodable, Hashable, Identifiable {
        let key: String
        let label: String
        let ok: Bool
        let detail: String
        /// What to do about it. nil when `ok`.
        let fix: String?
        /// Whether failing this stops *every* dump, or only one route to one.
        ///
        /// The CLI decides it — "App on screen" is non-blocking whenever a
        /// backend can still launch the app itself — and dropping it here made
        /// the pane draw an advisory line as a hard red failure, which is the
        /// misreading commit 79f6251 set out to remove. Defaults to true so an
        /// older CLI's checks stay conservative rather than silently softening.
        let blocking: Bool
        /// Which failure this is, as a stable word, for a check whose
        /// failures need different responses — today the `ssh` check's
        /// `CLIContract.DecryptCheck.SSHReason`. Nil when `ok`, for every
        /// other check, and from a CLI older than the field.
        let reason: String?

        var id: String { key }

        enum CodingKeys: String, CodingKey {
            case key, label, ok, detail, fix, blocking, reason
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decode(String.self, forKey: .key)
            label = try c.decode(String.self, forKey: .label)
            ok = try c.decode(Bool.self, forKey: .ok)
            detail = try c.decode(String.self, forKey: .detail)
            fix = try c.decodeIfPresent(String.self, forKey: .fix)
            blocking = try c.decodeIfPresent(Bool.self, forKey: .blocking) ?? true
            // `try?`: an unreadable reason costs the distinction, never the check.
            reason = (try? c.decodeIfPresent(String.self, forKey: .reason)) ?? nil
        }
    }

    struct Backend: Decodable, Hashable, Identifiable {
        let name: String
        let usable: Bool
        /// Why it cannot run. nil when `usable`.
        let reason: String?
        /// True and worth knowing, but not a reason it cannot run — kept apart
        /// so a suspicion is never rendered as a verdict.
        let note: String?
        /// False only when the device's frida-server major is known and this
        /// backend hasn't dumped an app against it on a real device: a dump
        /// still tries it, and the CLI's `summary` says "Ready to try".
        /// True when absent, from a CLI older than the field: that CLI
        /// claimed nothing either way.
        let proven: Bool

        var id: String { name }

        enum CodingKeys: String, CodingKey {
            case name, usable, reason, note, proven
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            usable = try c.decode(Bool.self, forKey: .usable)
            reason = try c.decodeIfPresent(String.self, forKey: .reason)
            note = try c.decodeIfPresent(String.self, forKey: .note)
            proven = (try? c.decodeIfPresent(Bool.self, forKey: .proven)) ?? true
        }
    }

    let device: String?
    let deviceName: String?
    let ready: Bool
    /// Whether *any* app could be dumped, foreground or not — both backends
    /// launch the app themselves, so `ready` (the on-screen route) being false
    /// does not mean decryption is unavailable.
    ///
    /// Absent from a CLI older than this field, and absence must not fail the
    /// whole event: the GUI ships separately from the pipx CLI, so a decoding
    /// error here would blank the readiness card — losing the checks that *did*
    /// arrive — over one missing key. False is the conservative reading: the
    /// CLI never said the list route works, and offering a dump that then fails
    /// is the exact thing this card exists to prevent.
    let canDumpFromList: Bool
    let recommendedBackend: String?
    let frontmostBundleId: String?
    let frontmostName: String?
    let checks: [Check]
    let backends: [Backend]
    /// The card's one line (spec 2.4 §3.2): "Ready", "Ready to try with …",
    /// or what's in the way and its short fix, at most 150 characters. Nil
    /// from a CLI older than the field.
    let summary: String?
    /// `rootless`, `rootful` or nil when neither frida-server's path nor the
    /// SSH login could say.
    let jailbreakType: String?
    /// The steps to the frida-server that has dumped, when the device is
    /// known to run another (`compat.frida_server_setup`). Graft shows them
    /// for the person to run; it never runs them.
    let fridaServerSetup: FridaServerSetup?

    enum CodingKeys: String, CodingKey {
        case device, ready, checks, backends, summary
        case deviceName = "device_name"
        case canDumpFromList = "can_dump_from_list"
        case recommendedBackend = "recommended_backend"
        case frontmostBundleId = "frontmost_bundle_id"
        case frontmostName = "frontmost_name"
        case jailbreakType = "jailbreak_type"
        case fridaServerSetup = "frida_server_setup"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        device = try c.decodeIfPresent(String.self, forKey: .device)
        deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName)
        ready = try c.decode(Bool.self, forKey: .ready)
        canDumpFromList = try c.decodeIfPresent(Bool.self, forKey: .canDumpFromList) ?? false
        recommendedBackend = try c.decodeIfPresent(String.self, forKey: .recommendedBackend)
        frontmostBundleId = try c.decodeIfPresent(String.self, forKey: .frontmostBundleId)
        frontmostName = try c.decodeIfPresent(String.self, forKey: .frontmostName)
        checks = try c.decode([Check].self, forKey: .checks)
        backends = try c.decode([Backend].self, forKey: .backends)
        // `try?` on each: a malformed one costs only itself, never the
        // checks that came with it.
        summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? nil
        jailbreakType = (try? c.decodeIfPresent(String.self, forKey: .jailbreakType)) ?? nil
        fridaServerSetup = (try? c.decodeIfPresent(FridaServerSetup.self, forKey: .fridaServerSetup)) ?? nil
    }
}

/// `decrypt-check`'s `frida_server_setup`: the deb for this device's
/// jailbreak type, its pinned SHA-256, whether it has been installed on a
/// real device, and the shell lines that install it, for the person to run.
struct FridaServerSetup: Decodable, Hashable {
    let deb: String
    let sha256: String
    let tested: Bool
    let steps: [String]
}

/// `--jailbreak-probe`: whether an SSH server answers on the device, read as
/// a banner only, with no login (spec 2.4 §3.1).
struct JailbreakProbeRecord: Decodable, Hashable {
    let device: String?
    let sshBanner: String?
    /// True when an SSH server answered, false when the tunnel came up and
    /// none did, nil when the CLI couldn't ask: unknown, not "not jailbroken".
    let jailbroken: Bool?
    /// Why it couldn't ask (`no_tunnel`), when `jailbroken` is nil.
    let reason: String?
    let checkedAt: Date

    enum CodingKeys: String, CodingKey {
        case device, jailbroken, reason
        case sshBanner = "ssh_banner"
        case checkedAt = "checked_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // The answer: one that isn't a yes, a no or null is no event, rather
        // than a jailbroken device read quietly as unknown.
        jailbroken = try c.decodeIfPresent(Bool.self, forKey: .jailbroken)
        // The rest is detail: a malformed one costs only itself, never the
        // answer.
        device = (try? c.decodeIfPresent(String.self, forKey: .device)) ?? nil
        sshBanner = (try? c.decodeIfPresent(String.self, forKey: .sshBanner)) ?? nil
        reason = (try? c.decodeIfPresent(String.self, forKey: .reason)) ?? nil
        // A missing or malformed time is when the app read the answer, which
        // is the probe's own run at most a moment later.
        let raw = (try? c.decodeIfPresent(String.self, forKey: .checkedAt)) ?? nil
        checkedAt = raw.flatMap(DateHelpers.parseISO8601) ?? Date()
    }
}

struct DecryptEndRecord: Decodable, Hashable {
    let bundleId: String
    let version: String
    let path: String
    /// How many Mach-O binaries were verified decrypted.
    let binaries: Int
    /// App extensions dropped to make the dump verify, as bundle paths.
    ///
    /// Dropping them is automatic — no tool can decrypt an extension built for
    /// a newer iOS than the phone runs, so the choice is a partial app or none.
    /// That makes showing it mandatory rather than nice: the CLI says so on
    /// stderr, but a `--json` run returns before that line, so the pane was the
    /// one front-end where "decrypted" could quietly mean "minus your widgets".
    /// Empty from a CLI that predates the field, which is the safe reading —
    /// that CLI never stripped anything without being asked.
    let stripped: [String]

    enum CodingKeys: String, CodingKey {
        case version, path, binaries, stripped
        case bundleId = "bundle_id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bundleId = try c.decode(String.self, forKey: .bundleId)
        version = try c.decode(String.self, forKey: .version)
        path = try c.decode(String.self, forKey: .path)
        binaries = try c.decode(Int.self, forKey: .binaries)
        stripped = try c.decodeIfPresent([String].self, forKey: .stripped) ?? []
    }
}

/// A dump that failed, as the CLI says it (`decrypt-failed`) before its error
/// on stderr: chiefly what a second run of the same dump can fix, as a word.
///
/// The card's one retry keys on `retry`
/// (`DeviceAppsStore.canRetryDroppingExtensions`), which is what lets the hint
/// name the button: the store used to look for the flag names in it.
struct DecryptFailedRecord: Decodable, Hashable {
    let bundleId: String?
    /// The error and the hint, in the app's words, as stderr says them.
    let error: String?
    let hint: String?
    /// The key of the CLI's rule that explained it (`dump.diagnose.RULES`),
    /// or nil for one no rule knows.
    let failure: String?
    /// What a second run of the same dump can fix (`CLIContract.DecryptRetry`),
    /// or nil for nothing.
    let retry: String?
    /// Whether the event carried `retry` at all, null included. The CLI
    /// always sends it; without it nothing was decided, and the store reads
    /// the hint's flag names as it does for a CLI older than the event.
    let saysRetry: Bool

    enum CodingKeys: String, CodingKey {
        case error, hint, failure, retry
        case bundleId = "bundle_id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bundleId = try c.decodeIfPresent(String.self, forKey: .bundleId)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        hint = try c.decodeIfPresent(String.self, forKey: .hint)
        failure = try c.decodeIfPresent(String.self, forKey: .failure)
        retry = try c.decodeIfPresent(String.self, forKey: .retry)
        saysRetry = c.contains(.retry)
    }
}

struct TweakMutationRecord: Decodable, Hashable {
    let app: String
    let filename: String
    let tweaks: [String]
}

/// The global settings the pane can edit, as the CLI currently has them.
///
/// The same five keys `--set-settings` writes, and only those. A pane that
/// shows a field it cannot edit is what this feature exists to remove; one
/// that edits a field it cannot show is worse, because the user types blind
/// over a value they never saw.
///
/// Every field is optional because `read_settings` is *deliberately* lenient:
/// it bypasses config validation so a half-filled `signing:` block reports the
/// fields it has and null for the ones it doesn't — which is the exact state
/// this editor exists to repair. Declaring them non-optional made that
/// leniency unreachable: a config missing `signing.team_id` emitted
/// `"signing_team_id":null`, the line failed to decode, `buildEvents()`'s
/// `try?` dropped it, and the pane rendered "Couldn't read your settings." for
/// the one config it was written to fix. A two-sided contract, widened on one
/// side only. `archiveKeep` is null for a value `_archive_keep` rejects, which
/// is not the same as absent — see `SettingsDraft`.
struct SettingsRecord: Decodable, Hashable, Equatable {
    let defaultDeviceUDID: String?
    let archiveKeep: Int?
    let signingCert: String?
    let signingProfile: String?
    let signingTeamId: String?
    /// Apple TV (2.6): the default Apple TV and the tvOS profile; nil when
    /// unset, and from a CLI before 2.6.
    var defaultTVUDID: String? = nil
    var signingTvosProfile: String? = nil
    /// Where this config puts everything, as the CLI resolves it. Only
    /// `--settings` reports it — `--set-settings`' echo does not — so nil means
    /// "not on this event", and `SettingsStore` keeps the last one it saw.
    var paths: SettingsPaths? = nil
    /// Why config.yaml could not be read, as the parser put it, or nil when it
    /// parsed (C-SETTINGS). Set, every setting above is null *because nothing
    /// was read*, not because nothing is set — and `--set-settings` refuses to
    /// write a file it cannot parse, so nothing here can be saved either.
    var parseError: String? = nil
    /// Whether `paths` are the defaults rather than what this config says,
    /// which is what they are when the config did not parse (C-SETTINGS).
    var pathsAreDefaults: Bool = false
    /// The App Store Connect key config.yaml names, or nil when it names none
    /// — or when the CLI is too old to say, which `reportsAppStoreConnect`
    /// tells apart. Who the key is and where its .p8 is; never the key.
    var appStoreConnect: AppStoreConnectSummary? = nil
    /// Whether the event carried `app_store_connect` at all. False from a CLI
    /// that predates `--set-portal`: then nothing is known about the key, and
    /// nothing is disabled for the lack of one (`AccountMode`'s rule for an
    /// unknown).
    var reportsAppStoreConnect: Bool = false
    /// The CLI's own version (`graft_version`), which Settings shows — read off
    /// the call the pane already makes rather than a `--version` of its own.
    /// nil from a CLI too old to send it.
    var cliVersion: String? = nil

    /// The contract enum itself, not a second copy of its five spellings —
    /// see `CLIContract.SettingField`.
    typealias CodingKeys = CLIContract.SettingField
}

extension SettingsRecord {
    private enum PathsKey: String, CodingKey {
        case paths
        case parseError = "parse_error"
        case pathsAreDefaults = "paths_are_defaults"
        case appStoreConnect = "app_store_connect"
        case cliVersion = "graft_version"
    }

    /// Written out because `paths` is not a setting: the five settings keep
    /// decoding through `CLIContract.SettingField`, and this one key is read
    /// beside them. In an extension so the memberwise initialiser survives.
    init(from decoder: Decoder) throws {
        let settings = try decoder.container(keyedBy: CLIContract.SettingField.self)
        defaultDeviceUDID = try settings.decodeIfPresent(String.self, forKey: .defaultDeviceUDID)
        archiveKeep = try settings.decodeIfPresent(Int.self, forKey: .archiveKeep)
        signingCert = try settings.decodeIfPresent(String.self, forKey: .signingCert)
        signingProfile = try settings.decodeIfPresent(String.self, forKey: .signingProfile)
        signingTeamId = try settings.decodeIfPresent(String.self, forKey: .signingTeamId)
        defaultTVUDID = (try? settings.decodeIfPresent(String.self, forKey: .defaultTVUDID)) ?? nil
        signingTvosProfile = (try? settings.decodeIfPresent(String.self, forKey: .signingTvosProfile)) ?? nil
        // `try?`: a malformed `paths` costs the Paths section, never the
        // settings editor beside it.
        let extra = try? decoder.container(keyedBy: PathsKey.self)
        paths = (try? extra?.decodeIfPresent(SettingsPaths.self, forKey: .paths)) ?? nil
        // Both optional, and both absent from every CLI before C-SETTINGS:
        // that CLI's answer to a broken file is the defaults with no word
        // about it, which is what decoding to nil/false reproduces.
        parseError = (try? extra?.decodeIfPresent(String.self, forKey: .parseError)) ?? nil
        pathsAreDefaults = (try? extra?.decodeIfPresent(Bool.self, forKey: .pathsAreDefaults)) ?? false
        // Present-and-null is "no key"; absent is "this CLI doesn't say".
        reportsAppStoreConnect = extra?.contains(.appStoreConnect) ?? false
        appStoreConnect = (try? extra?.decodeIfPresent(
            AppStoreConnectSummary.self, forKey: .appStoreConnect
        )) ?? nil
        cliVersion = (try? extra?.decodeIfPresent(String.self, forKey: .cliVersion)) ?? nil
    }
}

/// `settings`' `app_store_connect`: the key auto-provisioning signs in with,
/// as config.yaml names it. Optional fields because the CLI reports a
/// hand-edited section as it finds it, gaps and all.
struct AppStoreConnectSummary: Decodable, Hashable {
    let keyId: String?
    let issuerId: String?
    /// Where the .p8 is, `~` expanded.
    let keyFile: String?
    /// Whether that file is there. A key whose file went missing signs nothing.
    let keyFileExists: Bool

    enum CodingKeys: String, CodingKey {
        case keyId = "key_id"
        case issuerId = "issuer_id"
        case keyFile = "key_file"
        case keyFileExists = "key_file_exists"
    }

    /// Usable for auto-provisioning: named, and its file is on disk.
    var isUsable: Bool { keyId?.isEmpty == false && keyFileExists }
}

/// `portal-set`: `--set-portal` checked the key and wrote it.
struct PortalSetRecord: Decodable, Hashable {
    let keyId: String
    let issuerId: String
    /// Where the CLI copied the .p8, beside config.yaml.
    let keyFile: String
    /// How many iOS devices App Store Connect listed when the key was checked.
    let devices: Int

    enum CodingKeys: String, CodingKey {
        case devices
        case keyId = "key_id"
        case issuerId = "issuer_id"
        case keyFile = "key_file"
    }
}

/// `portal-cleared`: `--clear-portal` removed the setting (the .p8 stays).
struct PortalClearedRecord: Decodable, Hashable {
    /// False when there was no key to remove.
    let removed: Bool
    let keyFile: String?

    enum CodingKeys: String, CodingKey {
        case removed
        case keyFile = "key_file"
    }
}

/// The directories the CLI resolves for this config — `XDG_*_HOME`, and the
/// config's own `cache_dir` / `built_dir` / `state_dir` / `tweaks_dir`, all
/// applied. What Settings → Paths shows, so it names the directories a build
/// actually uses rather than the defaults it might not.
struct SettingsPaths: Decodable, Hashable {
    let configDir: String
    let cacheDir: String
    let builtDir: String
    let stateDir: String
    let tweaksDir: String

    enum CodingKeys: String, CodingKey {
        case configDir = "config_dir"
        case cacheDir = "cache_dir"
        case builtDir = "built_dir"
        case stateDir = "state_dir"
        case tweaksDir = "tweaks_dir"
    }
}

/// Which global settings a `--set-settings` call actually wrote.
///
/// `changed` is the point: the pane builds the set of fields it asked for and
/// refuses to report success for any that come back missing — the same
/// reconciliation `app-updated` gets, and for the same reason. A setting the
/// CLI silently declined is how a user ends up trusting a value that is not
/// on disk.
struct SettingsUpdatedRecord: Decodable, Hashable {
    let changed: [String]
}

/// Why `--delete-tweak` refused: the apps still holding the tweak, as data.
///
/// The GUI offers "Detach and Delete" off exactly this list and used to
/// recover it by finding "is attached to:" in stderr. That was the app's one
/// dependency on an English sentence, and the only CLI coupling with none of
/// the contract checking the rest get — rewording `cli.py`'s message would
/// have silently degraded the button while every Swift test kept passing,
/// because the test fakes carry the same sentence.
struct TweakInUseRecord: Decodable, Hashable {
    let filename: String
    let usedBy: [String]

    enum CodingKeys: String, CodingKey {
        case filename
        case usedBy = "used_by"
    }
}

struct TweakDeletedRecord: Decodable, Hashable {
    let filename: String
    let trashPath: String

    enum CodingKeys: String, CodingKey {
        case filename
        case trashPath = "trash_path"
    }
}

struct TweakRecord: Decodable, Identifiable, Hashable {
    let filename: String
    let sizeBytes: Int
    let usedBy: [String]

    /// Read out of the .deb's own control stanza by the CLI. All optional, and
    /// all absent together for a file it couldn't parse — a truncated
    /// download, a renamed zip, a compression the CLI's Python lacks. The
    /// library must keep listing those, so every one of these is `nil`-safe
    /// and the row falls back to the filename it always showed.
    ///
    /// Worth having because the Repos browser displays a package's name,
    /// version and section, and the moment it was downloaded the library
    /// showed a filename and a byte count — information the user had on screen
    /// one click earlier. Two builds of `d-tweak.deb` a month apart were
    /// indistinguishable.
    let name: String?
    let version: String?
    let section: String?
    let author: String?

    var id: String { filename }

    /// The row's headline: the tweak's own name when it has one, else the
    /// filename, which is all this list ever had.
    var displayName: String { name ?? filename }

    /// `1.2.3 · someone`, from whatever parts exist — nil when the
    /// CLI could read none of them, so the view can omit the line entirely
    /// rather than render a lonely separator.
    var detailLine: String? {
        let parts = [version, author].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    enum CodingKeys: String, CodingKey {
        case filename
        case sizeBytes = "size_bytes"
        case usedBy = "used_by"
        case name, version, section, author
    }

    /// Written out with defaults for the control fields, rather than left to
    /// the synthesized memberwise init: the four of them are absent together
    /// for any .deb the CLI couldn't read, so "just the three keys this event
    /// has always had" needs to stay the easy thing to construct — in a test
    /// and in a decode alike.
    init(
        filename: String,
        sizeBytes: Int,
        usedBy: [String],
        name: String? = nil,
        version: String? = nil,
        section: String? = nil,
        author: String? = nil
    ) {
        self.filename = filename
        self.sizeBytes = sizeBytes
        self.usedBy = usedBy
        self.name = name
        self.version = version
        self.section = section
        self.author = author
    }
}

struct CanisterPackage: Decodable, Identifiable, Hashable {
    let packageId: String
    let name: String
    let version: String
    let description: String
    let author: String
    let section: String
    let repositoryId: String
    let price: String
    let sizeBytes: Int?
    let depiction: String?

    var id: String { packageId }

    enum CodingKeys: String, CodingKey {
        case name, version, description, author, section, price, depiction
        case packageId = "package_id"
        case repositoryId = "repository_id"
        case sizeBytes = "size_bytes"
    }
}

struct RepoRecord: Decodable, Identifiable, Hashable {
    let url: String
    let name: String
    let origin: String?
    let packageCount: Int
    let lastRefreshed: String?

    var id: String { url }

    enum CodingKeys: String, CodingKey {
        case url, name, origin
        case packageCount = "package_count"
        case lastRefreshed = "last_refreshed"
    }
}

struct RepoPackage: Decodable, Identifiable, Hashable {
    let packageId: String
    let name: String
    let version: String
    let description: String
    let author: String
    let section: String
    let filename: String
    let sizeBytes: Int?
    let sha256: String?
    let depiction: String?
    let downloadURL: String

    var id: String { packageId }

    enum CodingKeys: String, CodingKey {
        case name, version, description, author, section, filename, sha256, depiction
        case packageId = "package_id"
        case sizeBytes = "size_bytes"
        case downloadURL = "download_url"
    }
}

/// One app's real icon, resolved by the CLI's artwork cascade.
///
/// `source` is a bare `String`, deliberately not an enum. The CLI emits
/// `"ipa"`, `"app-store"`, `"device"`, and also `"unknown"` for a cached hit
/// whose sidecar has no readable source — and nothing here branches on the
/// value. It exists so a person debugging a wrong-looking icon can see where
/// it came from, which a `String` already does. An enum would buy type safety
/// nothing decodes for: a fifth source the CLI adds later would fail to
/// decode on an older GUI build instead of just showing up as new text, and
/// `"unknown"` would need its own case meaning "we don't know" — exactly what
/// a plain `String` already says without one.
struct ArtworkRecord: Decodable, Hashable {
    let bundleId: String
    /// Where the resolved icon lives on disk. A `String`, not a `URL`: it
    /// comes off the wire as a string and is handed straight to
    /// `NSImage(contentsOfFile:)`, which itself takes a path.
    let path: String
    let source: String
    /// Whether this hit came from the cascade's on-disk cache rather than a
    /// fresh resolve this run.
    let cached: Bool

    enum CodingKeys: String, CodingKey {
        case bundleId = "bundle_id"
        case path, source, cached
    }
}

struct DeviceRecord: Decodable, Identifiable, Hashable {
    enum ConnectionType: String, Decodable, Hashable {
        case usb = "USB"
        case network = "Network"
    }

    let udid: String
    let name: String
    let model: String
    let iosVersion: String
    let connectionType: ConnectionType
    let livecontainerBundleId: String?
    /// Whether this is the phone builds are delivered to when no device is
    /// named explicitly — `default_device_udid` in config.yaml, echoed back
    /// onto the device's own event so `DeviceHeader` can draw its chip
    /// without cross-referencing a separate `--settings` read.
    ///
    /// Decoded with `decodeIfPresent(...) ?? false`, deliberately not
    /// `decode(...)`. An older `graft` on PATH does not emit this
    /// field, and `CLIRunner` decodes every event with `try?` — a required
    /// key a real installation doesn't send yet would fail decoding and drop
    /// the *entire* device from the list, not just its chip. The difference
    /// this default is buying is between a missing chip and a missing phone.
    let isDefault: Bool
    /// Whether `livecontainerBundleId == nil` means "not installed": false
    /// when the scan couldn't list the phone's apps (a locked phone lists
    /// none), and from a CLI before 2.3, which doesn't say. Only a known
    /// missing LiveContainer disables Build (`BuildTarget.liveContainerMissing`).
    let livecontainerKnown: Bool
    /// LiveContainer is known to be missing from this device: the listing
    /// could read its apps and found none. The rule the build bar uses
    /// (`BuildTarget.liveContainerMissing`), for a page with no delivery
    /// mode to hand.
    var liveContainerKnownMissing: Bool { livecontainerKnown && livecontainerBundleId == nil }
    /// The last Developer Mode reading Graft has for this device
    /// (`devices-seen.json`), read without opening a session: false is off.
    /// Nil when Graft has none, before iOS 16, and from a CLI before 2.4.
    /// The build bar says it's off before a build stops on it.
    let developerMode: Bool?
    /// `iphone`, `ipad`, `ipod` or `appletv` (2.6); nil from an older CLI.
    let deviceClass: String?
    /// Its OS version, whichever OS (2.6); nil from an older CLI, which
    /// says `ios_version`.
    let osVersion: String?
    /// Whether it answered: false for a paired Apple TV that didn't answer
    /// the listing's browse (2.6). nil from an older CLI: reachable.
    let reachable: Bool?
    /// An Apple TV's model in words ("Apple TV 4K (3rd generation)"), 2.6.
    let modelName: String?
    /// When Graft last reached this Apple TV, as an ISO 8601 time (2.6,
    /// `last_seen`); nil when it never has, and for an iPhone or iPad.
    let lastSeen: String?
    /// Whether the developer account has this Apple TV, by the saved list
    /// (`registered`, 2.6); nil with no App Store Connect key or no list yet,
    /// and for an iPhone or iPad.
    let registered: Bool?

    var id: String { udid }

    /// A paired Apple TV, reached over Wi-Fi (2.6).
    var isAppleTV: Bool { deviceClass == "appletv" }
    var platform: AppPlatform { isAppleTV ? .tvos : .ios }
    /// "tvOS 27.0" or "iOS 26.1".
    var osLabel: String { "\(isAppleTV ? "tvOS" : "iOS") \(osVersion ?? iosVersion)" }
    /// False only for a device the CLI said didn't answer.
    var isReachable: Bool { reachable ?? true }

    enum CodingKeys: String, CodingKey {
        case udid, name, model, reachable
        case iosVersion = "ios_version"
        case connectionType = "connection_type"
        case livecontainerBundleId = "livecontainer_bundle_id"
        case isDefault = "is_default"
        case livecontainerKnown = "livecontainer_known"
        case developerMode = "developer_mode"
        case deviceClass = "device_class"
        case osVersion = "os_version"
        case modelName = "model_name"
        case lastSeen = "last_seen"
        case registered
    }

    // Written out rather than left to the synthesised conformance:
    // `isDefault` needs `decodeIfPresent(...) ?? false` where every other
    // field keeps the exact behavior the synthesised initializer already
    // gave it — required keys stay required, and `livecontainerBundleId`
    // (an `Optional` stored property) keeps decoding via `decodeIfPresent`
    // under the hood, same as synthesis would produce.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        udid = try container.decode(String.self, forKey: .udid)
        name = try container.decode(String.self, forKey: .name)
        model = try container.decode(String.self, forKey: .model)
        // 2.6: an Apple TV's `ios_version` is null, so an app before 2.6
        // drops it; this one reads `os_version` for it. An iPhone without
        // either still fails, as before.
        deviceClass = (try? container.decodeIfPresent(String.self, forKey: .deviceClass)) ?? nil
        osVersion = (try? container.decodeIfPresent(String.self, forKey: .osVersion)) ?? nil
        if deviceClass == "appletv" {
            iosVersion = try container.decodeIfPresent(String.self, forKey: .iosVersion)
                ?? osVersion ?? "unknown"
        } else {
            iosVersion = try container.decode(String.self, forKey: .iosVersion)
        }
        reachable = (try? container.decodeIfPresent(Bool.self, forKey: .reachable)) ?? nil
        modelName = (try? container.decodeIfPresent(String.self, forKey: .modelName)) ?? nil
        lastSeen = (try? container.decodeIfPresent(String.self, forKey: .lastSeen)) ?? nil
        registered = (try? container.decodeIfPresent(Bool.self, forKey: .registered)) ?? nil
        connectionType = try container.decode(ConnectionType.self, forKey: .connectionType)
        livecontainerBundleId = try container.decodeIfPresent(
            String.self, forKey: .livecontainerBundleId
        )
        isDefault = try container.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        livecontainerKnown = try container.decodeIfPresent(
            Bool.self, forKey: .livecontainerKnown
        ) ?? false
        // `try?`: a reading in a shape this copy doesn't know costs the
        // reading, never the device.
        developerMode = (try? container.decodeIfPresent(Bool.self, forKey: .developerMode)) ?? nil
    }
}

/// One device, as `--devices --brief` reports it: identity and connection
/// only, none of the lockdown fields `DeviceRecord` carries.
///
/// A separate type, deliberately, not a `DeviceRecord` with `name` and the
/// rest made optional. A reviewer proposed exactly that — discriminate on
/// whether `name` is present — and it was rejected: it makes "this is a brief
/// event" and "this is a *malformed full* event" the same signal. Today a
/// full `device` event that lost `name` throws, hits `CLIRunner`'s `try?`, is
/// dropped, and the phone visibly vanishes from the list — the `device-error`
/// class of failure this codebase already spent months fixing. Under a
/// presence check, that same corrupt event would instead succeed as a brief
/// record and land in the poll's UDID set. Silent misclassification is worse
/// than a silent drop.
///
/// No invocation emits both shapes — `--devices --brief` emits only brief,
/// `--devices` only full — so no consumer ever wants "a device event, either
/// kind".
struct BriefDeviceRecord: Decodable, Hashable {
    let udid: String
    let connectionType: DeviceRecord.ConnectionType

    enum CodingKeys: String, CodingKey {
        case udid
        case connectionType = "connection_type"
    }
}

// MARK: - Apple TV pairing (2.6)

/// `--pair-apple-tv`: a TV showing its pairing screen.
struct AppleTVFoundRecord: Decodable, Hashable {
    let name: String
    let identifier: String
}

/// `--pair-apple-tv`: the TV shows its PIN, and the CLI now reads it as one
/// line on stdin. The PIN is never in an event.
struct AppleTVPinRecord: Decodable, Hashable {
    let name: String
}

/// `--pair-apple-tv`: paired; the TV's `device` event follows. `replaced`
/// is true when this replaced an earlier pairing with the same TV (nil from
/// a CLI that doesn't say).
struct AppleTVPairedRecord: Decodable, Hashable {
    let udid: String
    let replaced: Bool?
    /// Whether the developer account has the TV, by the saved list read
    /// again for a TV new to it; nil with no App Store Connect key, or when
    /// it couldn't be read. Graft never registers a device.
    var registered: Bool? = nil
}

/// `--pair-apple-tv` failed: `kind` says which way (`appletv-none-waiting`,
/// `appletv-several`, `appletv-pin-refused`, `appletv-pairing-timed-out`,
/// `appletv-pairing-canceled`, `appletv-unreachable`, `appletv-udid-conflict`),
/// `message` in words.
struct AppleTVPairFailedRecord: Decodable, Hashable {
    let kind: String
    let message: String
}

/// `--forget-device`: the TV's pairing and remembered facts are gone;
/// `note` says how to remove this Mac on the TV too.
struct DeviceForgottenRecord: Decodable, Hashable {
    let udid: String
    let note: String?
}

/// One device's lockdown-derived vitals: capacity and battery.
///
/// Every field but `udid` and `reachable` is optional, deliberately: a locked
/// or busy phone answers one lockdown domain and declines the other, so the
/// pane renders "—" per cell rather than failing the whole row.
/// `reachable: false` means the phone could not be reached at all — the CLI
/// emits the event anyway so that silence stays distinguishable from a
/// crashed CLI, and so a store can decline to overwrite a last-known-good
/// reading on a transient blip.
struct DeviceInfoRecord: Decodable, Hashable {
    let udid: String
    let reachable: Bool
    let totalBytes: Int?
    let freeBytes: Int?
    let batteryPercent: Int?
    let batteryCharging: Bool?
    /// Developer Mode, on iOS 16 and later; nil before, when it couldn't be
    /// read, or from a CLI before 2.3. The device page's row shows only a
    /// reading (`DeviceStatStrip`); a sideload build is stopped by the
    /// CLI, not here.
    let developerMode: Bool?

    enum CodingKeys: String, CodingKey {
        case udid, reachable
        case totalBytes = "total_bytes"
        case freeBytes = "free_bytes"
        case batteryPercent = "battery_percent"
        case batteryCharging = "battery_charging"
        case developerMode = "developer_mode"
    }
}

/// A device usbmux enumerated that the CLI then failed to describe.
///
/// The distinction this exists to preserve: an empty device list reads as "no
/// phone is plugged in" everywhere downstream — the Devices tab's empty state,
/// the build popover's picker, the "no iOS devices connected" the build itself
/// raises. A phone that *is* plugged in and paired but whose lockdown query
/// failed is a different problem with a different fix (unlock it, re-trust it,
/// restart usbmuxd), and reporting it as the first one sends the user looking
/// for a cable.
///
/// `--devices` exits 0 in this case, so there is no failure for a caller to
/// notice, and stderr never reaches one either: `runEvents` surfaces it only by
/// throwing, and `checkExit` throws only on a non-zero exit. This event is the
/// only channel that survives to the GUI.
struct DeviceErrorRecord: Decodable, Identifiable, Hashable {
    /// What usbmux listed the device by: its UDID, or, for a Wi-Fi device
    /// usbmux knows only by its network service name, that name
    /// (`<Wi-Fi MAC>@<IPv6 address>`, the 2.6 hands-on's F3).
    let udid: String
    /// The CLI's own words for what went wrong querying this device.
    let error: String
    /// The UDID of the device Graft has seen with that service name's Wi-Fi
    /// MAC (`seen_as`): what names it, from `device-seen`. Nil for a UDID,
    /// for a name no one remembered device matches, and from an older CLI.
    var seenAs: String? = nil

    var id: String { udid }

    /// The UDID to know this device by: the one it was seen as, else what
    /// usbmux listed.
    var knownUDID: String { seenAs ?? udid }

    enum CodingKeys: String, CodingKey {
        case udid, error
        case seenAs = "seen_as"
    }

    /// One line naming the device and the consequence. The UDID is all we
    /// have — the query that would have produced a name is the one that
    /// failed — so it is what identifies the row.
    var summary: String {
        "\(udid) is connected but couldn't be queried, so it isn't in the list: \(error)"
    }
}

/// A device Graft has seen before that the last full `--devices` didn't
/// describe (`device-seen`): what it said last time, from
/// `devices-seen.json`. It is unplugged, or connected and locked (then it is
/// in `deviceErrors` too). The default device is one whenever it is set and
/// not described. Every field but `udid` and `isDefault` can be nil: a
/// default never seen has only its UDID.
struct SeenDeviceRecord: Decodable, Identifiable, Hashable {
    let udid: String
    let name: String?
    let model: String?
    let iosVersion: String?
    let isDefault: Bool

    var id: String { udid }

    /// What to call it: its last-known name, else its UDID.
    var displayName: String { name ?? udid }

    enum CodingKeys: String, CodingKey {
        case udid, name, model
        case iosVersion = "ios_version"
        case isDefault = "is_default"
    }
}

struct PreflightCheck: Decodable, Identifiable, Hashable {
    let name: String
    let ok: Bool
    let detail: String?
    let hint: String?
    let actionKey: String?
    /// The row reports a fact rather than passing a test: a free Apple ID's
    /// `account` row, which is always `ok`, and the row that says no device
    /// is connected. Rendered as information, and counted as neither OK nor
    /// Fail: neither is a check that passed. Absent on the wire for every
    /// other row.
    let info: Bool?
    /// The exact command that installs this row's tool, or nil when there is
    /// none to give — a row that is not a tool (no phone connected), or a
    /// tool with no one-line install.
    let install: String?
    /// Whether the CLI sent `install` at all, null included. A CLI from
    /// before the field existed did not, and for it the command is read back
    /// out of the hint instead; see `installCommand`.
    let reportsInstall: Bool

    var id: String { name }
    var isInfo: Bool { info == true }

    /// The `action_key`s of a row that waits for the person to do something
    /// on the device rather than for a fix (`preflight.WAITS_FOR_UNLOCK`,
    /// `WAITS_FOR_DEVELOPER_MODE`): a locked device, Developer Mode off.
    static let waitingKeys: Set<String> = ["unlock-device", "developer-mode"]

    /// A row that didn't pass because it waits for the person: shown and
    /// counted as Waiting, not Fail. Nothing failed: the device is locked, or
    /// a switch on it is off.
    var waitsForYou: Bool { !ok && !isInfo && actionKey.map(Self.waitingKeys.contains) == true }

    /// The command to show beside this row with a Copy button.
    ///
    /// `install` when the CLI reports it — including its null, which is the
    /// CLI saying there is no command, and is not second-guessed from prose.
    /// From an older CLI, the hint's own `install with: <command>` shape,
    /// which is how `--check` has phrased every tool row's hint since the
    /// first release; any other hint is advice, not a command.
    var installCommand: String? {
        if reportsInstall { return install.flatMap { $0.isEmpty ? nil : $0 } }
        guard let hint, hint.hasPrefix(Self.installHintPrefix) else { return nil }
        let command = hint.dropFirst(Self.installHintPrefix.count)
            .trimmingCharacters(in: .whitespaces)
        return command.isEmpty ? nil : command
    }

    static let installHintPrefix = "install with: "

    enum CodingKeys: String, CodingKey {
        case name, ok, detail, hint, info, install
        case actionKey = "action_key"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        ok = try c.decode(Bool.self, forKey: .ok)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        hint = try c.decodeIfPresent(String.self, forKey: .hint)
        actionKey = try c.decodeIfPresent(String.self, forKey: .actionKey)
        info = try c.decodeIfPresent(Bool.self, forKey: .info)
        reportsInstall = c.contains(.install)
        // `try?`: a malformed `install` costs the Copy button, never the row.
        install = (try? c.decodeIfPresent(String.self, forKey: .install)) ?? nil
    }

    init(
        name: String, ok: Bool, detail: String? = nil, hint: String? = nil,
        actionKey: String? = nil, info: Bool? = nil, install: String?? = .none
    ) {
        self.name = name
        self.ok = ok
        self.detail = detail
        self.hint = hint
        self.actionKey = actionKey
        self.info = info
        self.reportsInstall = install != nil
        self.install = install ?? nil
    }
}

struct BuildRecord: Decodable, Identifiable, Hashable {
    let id: Int
    let timestamp: String
    let app: String
    let bundleId: String
    let version: String
    let tweaks: [String]
    let ipaPath: String?
    let ipaSha256: String?
    let logPath: String?
    let signingTeam: String?
    let udid: String?
    /// `"device"` or `"mac"` — which target this artifact was prepared for.
    ///
    /// Never optional, and deliberately so. The CLI normalizes the column on
    /// read (`build_log._target_of`): a row written before the column existed
    /// reads NULL and comes back `"device"`, as does any spelling other than
    /// the exact string `"mac"`. So every row `--builds --json` emits carries
    /// a populated `target`, and this side needs no "missing means phone"
    /// rule of its own to get wrong.
    ///
    /// The optional-with-default alternative fails in the wrong direction.
    /// `buildEvents()` drops an undecodable line with `try?`, so if the key
    /// ever went missing a non-optional field empties the Builds list —
    /// visible, and nothing is offered. A `?? "device"` default would instead
    /// label Mac builds as phone builds and offer the phone install on them,
    /// which is precisely the confusion `isForThisMac` exists to prevent.
    let target: String
    let success: Bool
    let error: String?
    /// A failed build that stopped at the person's step, as its `build-end`
    /// said (`CLIContract.NextStep`, D1): the pane keeps its card neutral
    /// after a relaunch too. Nil for any other row, and from a CLI before
    /// 2.3.2.
    var nextStep: String? = nil

    /// It stopped at the person's step, one this app knows (D1): Builds and
    /// its log show it neutral, not as a failure.
    var stoppedAtNextStep: Bool { !success && BuildNextStep(kind: nextStep, said: error) != nil }

    enum CodingKeys: String, CodingKey {
        case id, timestamp, app, version, tweaks, success, error, udid, target
        case nextStep = "next_step"
        case bundleId = "bundle_id"
        case ipaPath = "ipa_path"
        case ipaSha256 = "ipa_sha256"
        case logPath = "log_path"
        case signingTeam = "signing_team"
    }

    /// `timestamp` as a `Date`, parsed once.
    ///
    /// Three call sites parsed this string by hand — two in `AppDetailView`
    /// within a single `body` pass, one in `BuildsView` — and
    /// `ISO8601DateFormatter.date(from:)` costs ~26 µs, which on a repainting
    /// build log is real. It also papered over failure inconsistently: one site
    /// fell back to `.distantPast`, another passed nil through.
    var date: Date? { DateHelpers.parseISO8601(timestamp) }

    /// Whether this artifact is for this Mac rather than a phone.
    ///
    /// A Mac build has a tweak dylib retargeted at a bundled *stub*
    /// framework, because macOS lacks the private framework it wants. iOS has
    /// the real one, so installing a Mac build on a phone points the tweak at
    /// the stub and breaks it silently. The two actions must never be offered
    /// on the same row.
    var isForThisMac: Bool { target == "mac" }
}

/// One archived IPA the CLI's retention sweep moved to the Trash.
///
/// Emitted once per file, ahead of the `prune-end` summary. Decoded but not
/// rendered line-by-line: a sweep after a build routinely removes several
/// archives at once, and a line each would bury the build's own output under
/// housekeeping. The summary is what the log shows; this exists so the detail
/// is typed and available when something wants it (and so the event isn't a
/// `.unknown` the contract test can't reason about).
struct BuildPrunedRecord: Decodable, Hashable {
    let app: String
    let filename: String
    let path: String
    let sizeBytes: Int
    /// Where the archive landed, or nil on a dry run — nothing moved.
    let trashPath: String?
    /// Build-log rows whose `ipa_path` was cleared because it pointed here.
    /// Those rows lose their "Re-install" button, which is the point: the file
    /// it would have shipped is gone.
    let buildIds: [Int]
    let dryRun: Bool

    enum CodingKeys: String, CodingKey {
        case app, filename, path
        case sizeBytes = "size_bytes"
        case trashPath = "trash_path"
        case buildIds = "build_ids"
        case dryRun = "dry_run"
    }
}

/// The `prune-end` summary that closes a retention sweep.
struct PruneSummary: Decodable, Hashable {
    /// Archives-per-app the policy kept.
    let keep: Int
    let dryRun: Bool
    let removed: Int
    let kept: Int
    let bytesRemoved: Int
    /// Files in built_dir whose name didn't parse as an archive, so the policy
    /// left them alone.
    let unparsed: Int
    /// Archives the sweep tried and failed to move. The CLI emits a `log`
    /// event with `source: "retention"` naming each one and why, so the
    /// specifics are already in the log above this line.
    let failed: Int

    enum CodingKeys: String, CodingKey {
        case keep, removed, kept, unparsed, failed
        case dryRun = "dry_run"
        case bytesRemoved = "bytes_removed"
    }

    /// The single line a build log shows for this sweep, or nil when the sweep
    /// did nothing — the common case after a build, and not worth a line.
    var logSummary: String? {
        guard removed > 0 || failed > 0 else { return nil }
        var text: String
        if removed > 0 {
            let size = fileSize(bytesRemoved)
            let noun = removed == 1 ? "archive" : "archives"
            text = "→ retention: \(dryRun ? "would move" : "moved") \(removed) "
                + "\(noun) to the Trash — \(size) (keeping the newest \(keep) per app)"
        } else {
            text = "→ retention: nothing moved"
        }
        if failed > 0 {
            text += ", \(failed) couldn't be moved"
        }
        return text
    }
}

/// Mach-O binaries the build's decryption check found still encrypted.
///
/// The build does not fail on this. The CLI prints a warning, carries on, and
/// ends `ok: true` — and the archive it produces is real, signed and installed.
/// It just cannot run: LiveContainer will not load an encrypted binary, and a
/// re-signed one has no FairPlay key either, so the app dies on launch.
///
/// That combination is why this event exists at all and why it gets a surface
/// of its own rather than a log line. The only machine-readable trace used to
/// be a `bad=<n>` field on the `stage` event, which `BuildEvent.progress`
/// drops, and console text on the same stdout as the JSON stream, which
/// `String.buildEvents()` throws away — so the panel showed `✓ verify`,
/// `✓ done in 84.3s`, and nothing else, while the user pushed an app that
/// crashes to their phone.
struct EncryptedBinariesRecord: Decodable, Hashable {
    struct Binary: Decodable, Hashable {
        let path: String
        /// One cryptid per arch slice; a non-zero one is what put this binary
        /// in the list. Carried so the log and a bug report can name it —
        /// never rendered at the user as "cryptid 1", which is the tool's
        /// vocabulary and says nothing about what to do next.
        let cryptids: [Int]
    }

    /// The app's config key — the CLI spells it `app` here, the same as on a
    /// `delivery-state` event and for the same reason: it is what `--list`
    /// calls `name`.
    let app: String
    /// How many binaries the CLI found. Kept alongside `binaries` rather than
    /// derived from it: the count is the CLI's own claim about the whole IPA,
    /// and if a future CLI ever caps the list it names, the headline should
    /// still say how many there really are.
    let count: Int
    let binaries: [Binary]

    /// The headline: the consequence, in the user's vocabulary (D§6.1 item
    /// 13), naming the app by its config key.
    ///
    /// Deliberately not "cryptid 1", not "verify failed", not "N of M Mach-O
    /// binaries". None of those tell someone staring at a green build why the
    /// app they just installed bounces off the home screen.
    var summary: String { summary(appName: app) }

    /// The headline, naming the app as the page does: "1 binary is still
    /// encrypted, so Photos would crash on launch."
    func summary(appName: String) -> String { headline(appName) + "." }

    private func headline(_ appName: String) -> String {
        let noun = count == 1 ? "binary is" : "binaries are"
        return "\(count) \(noun) still encrypted, so \(appName) would crash on launch"
    }

    /// What to do about it, which is the half the user actually needs. The
    /// cause is always the same one thing: the IPA this build started from was
    /// never decrypted. The page's card has Get latest from App Store beside it.
    var advice: String {
        "Use a decrypted IPA: download it from the App Store, or drop one dumped from a jailbroken device."
    }

    /// The offending binaries, named. nil when the CLI counted without naming
    /// any, so a caller renders nothing rather than an empty row.
    var pathLine: String? {
        binaries.isEmpty ? nil : binaries.map(\.path).joined(separator: " · ")
    }

    /// The build transcript's one line for this, marker included — the same
    /// shape `PruneSummary.logSummary` uses, so the two panels that render a
    /// build stream can't punctuate it two different ways.
    var logLine: String {
        pathLine.map { "✗ \(headline(app)): \($0)" } ?? "✗ \(headline(app))"
    }
}

/// Which LiveContainer a livecontainer build actually pushed into, when more
/// than one is installed.
///
/// The gotcha this closes: LiveContainer has shipped under several bundle ids
/// (`com.kdt.livecontainer`, `com.kdt.LiveContainer2`, …, each with a team-id
/// suffix) and they can sit side by side on one phone. A push writes the IPA
/// into *one* container's Documents/, and the import that installs it is
/// manual — so opening the other one shows no new IPA and the build looks like
/// it silently did nothing.
///
/// Emitted only when there is a real choice to report; a single installed
/// LiveContainer produces no event, because a line on every push would train
/// the user to skip it.
struct LiveContainerChoiceRecord: Decodable, Hashable {
    let app: String
    /// The container the IPA was written into — the one to import from.
    let bundleId: String
    /// The other LiveContainers installed, which do *not* have this build.
    let others: [String]

    enum CodingKeys: String, CodingKey {
        case app, others
        case bundleId = "bundle_id"
    }

    /// The build transcript's one line for this, marker included — same shape
    /// as `PruneSummary.logSummary` and `EncryptedBinariesRecord.logLine`, so
    /// the panels that render a build stream can't punctuate it three ways.
    ///
    /// Leads with the instruction rather than the count: the user is looking
    /// at their phone deciding which icon to tap, and "2 other LiveContainers
    /// installed" does not tell them which one to open.
    var logLine: String {
        let noun = others.count == 1 ? "LiveContainer" : "LiveContainers"
        return "→ import \(app) from \(bundleId) — \(others.count) other \(noun) "
            + "installed (\(others.joined(separator: ", "))) and this build is not in "
            + (others.count == 1 ? "it" : "them")
    }
}

/// `update-check`: what `--check-update` found, exactly once per run, with
/// the same keys whether it worked or not.
///
/// Encodable too: `UpdateStore` keeps the last successful one, so the banner
/// is back after a relaunch without asking GitHub again that day.
struct UpdateCheckRecord: Codable, Hashable {
    let ok: Bool
    /// The version compared against: the app's own, which it passes.
    let current: String
    /// The latest published release, without its "v" ("2.0.1"); nil when the
    /// check failed.
    let latest: String?
    /// That release's page on GitHub; nil when the check failed. Decoded,
    /// and never opened: the app builds the page from `latest`
    /// (`UpdateStore.releasePage`), since this one is also read back from
    /// `defaults`, which any process running as the user can write.
    let url: String?
    let updateAvailable: Bool
    /// Why it failed (offline, timeout, http, malformed); nil when it didn't.
    let reason: String?
    /// The HTTP status of a failure GitHub answered; nil otherwise.
    let status: Int?
    /// The CLI's sentence for a failure, which Check for Updates… shows.
    let message: String?
    /// The macOS the latest release needs ("15.0"), when this Mac's is older:
    /// `updateAvailable` is then false, as this Mac can't run it. Nil when
    /// this Mac can, or the CLI doesn't know, or is from before the field.
    var needsMacos: String? = nil

    enum CodingKeys: String, CodingKey {
        case ok, current, latest, url, reason, status, message
        case updateAvailable = "update_available"
        case needsMacos = "needs_macos"
    }
}

/// `update-progress`: `--download-update` at work, the same keys every time.
struct UpdateProgressRecord: Codable, Hashable {
    /// "download" or "verify".
    let step: String
    /// The release's version.
    let version: String?
    /// Bytes so far and in all, while downloading; nil while verifying.
    let received: Int?
    let total: Int?
    /// While verifying, the check that is running (archive, bundle,
    /// architecture, signature, requirement, notarization); nil while
    /// downloading.
    let check: String?

    static let download = "download"
    static let verify = "verify"

    /// How far the download is, 0 to 1, when it says.
    var fraction: Double? {
        guard step == Self.download, let received, let total, total > 0 else { return nil }
        return min(1, Double(received) / Double(total))
    }
}

/// `update-download-end`: what `--download-update` ended with, exactly once,
/// with the same keys whether it worked or not.
struct UpdateDownloadRecord: Codable, Hashable {
    let ok: Bool
    let current: String
    /// The checked download's version and the Graft.app waiting in Graft's
    /// cache; nil when it failed, having deleted it.
    let version: String?
    let appPath: String?
    /// The release's page: where to download it by hand. Never opened, as
    /// `UpdateCheckRecord.url`.
    let url: String?
    /// Why it failed (`app_update`'s names), and the CLI's sentence for it.
    let reason: String?
    let message: String?
    /// With `not-for-this-mac`, the macOS the release needs, when that is
    /// why: absent from a CLI that says it only in `message`.
    var needsMacos: String? = nil

    enum CodingKeys: String, CodingKey {
        case ok, current, version, url, reason, message
        case appPath = "app_path"
        case needsMacos = "needs_macos"
    }
}

/// `update-install`: whether `--install-update` started the helper that
/// installs the download once Graft has quit. Exactly once.
struct UpdateInstallRecord: Codable, Hashable {
    let ok: Bool
    let version: String?
    /// The helper's log file.
    let log: String?
    let relaunch: Bool
    let url: String?
    let reason: String?
    let message: String?
    /// The helper's pid, which leads its own session (2.4.1): what
    /// `UpdateStore.handOver` stops if work begins before the quit goes
    /// ahead. Absent from an older CLI's, and null when none was started.
    var helperPid: Int32? = nil

    enum CodingKeys: String, CodingKey {
        case ok, version, log, relaunch, url, reason, message
        case helperPid = "helper_pid"
    }
}

/// `update-target-dropped`: `--drop-update-target` stopped `graft --update`
/// installing `app` on the device `udid` (its `deviceName`, if Graft knows
/// it) until the app is delivered there again (spec §11.3, "Devices that are
/// gone").
struct UpdateTargetDroppedRecord: Decodable, Equatable {
    let app: String
    let udid: String
    let deviceName: String?

    enum CodingKeys: String, CodingKey {
        case app, udid
        case deviceName = "device_name"
    }
}

/// `reconcile-checked`: Check device (`--reconcile`) asked the device
/// `udid` about `app`'s last delivery and it answered: `deviceName`, what
/// Graft knows it as, if anything, and whether the delivered file was there
/// (`found`). None when no device was asked (2.3.1 §3.5).
struct ReconcileCheckedRecord: Decodable, Equatable {
    let app: String
    let udid: String
    let deviceName: String?
    let found: Bool

    enum CodingKeys: String, CodingKey {
        case app, udid, found
        case deviceName = "device_name"
    }
}

enum CanisterFetchResult: Equatable {
    case success(filename: String, sizeBytes: Int, path: String?)
    case failure(error: String)
}

enum BuildEvent {
    /// `--list`'s first line: which account config.yaml is for. Its own event
    /// because a config with no apps has no `app` to carry it.
    case account(AccountMode)
    case app(AppRecord)
    case tweak(TweakRecord)
    case tweakUpdate(TweakUpdateRecord)
    case tweakUpdatesEnd(TweakUpdatesEndRecord)
    case tweakUpdated(TweakUpdatedRecord)
    case deviceApp(DeviceAppRecord)
    case deviceAppsEnd(DeviceAppsEndRecord)
    case decryptStart(String)
    case decryptEnd(DecryptEndRecord)
    case decryptFailed(DecryptFailedRecord)
    case decryptCheck(DecryptCheckRecord)
    case jailbreakProbe(JailbreakProbeRecord)
    /// Open with JIT (`graft_ipa/jit/command.py`).
    case jitCheck(JITCheckRecord)
    case jitStep(JITStepRecord)
    case jitAttached(JITAttachedRecord)
    case jitWaiting
    case jitRequest(JITRequestRecord)
    case jitRegion(JITRegionRecord)
    case jitStopping(JITStoppingRecord)
    case jitEnd(JITEndRecord)
    case jitDDIRemoved(JITDDIRemovedRecord)
    /// `delivery` is optional because the CLI declines to name one for a
    /// re-install of an app that has since been removed from config.yaml —
    /// see `BuildStartPayload`.
    case buildStart(app: String, bundleId: String, delivery: DeliveryMode?)
    case stage(name: String, status: String, fields: [String: Any])
    case log(source: String, line: String)
    /// `stopped` is the CLI saying the build ended because it was told to
    /// stop (SIGTERM/SIGINT), not because anything went wrong: C-STOP. False
    /// when absent, which is every CLI from before that contract.
    /// `waiting`: under `graft --update`, its device went away during the
    /// build or its install, and `error` is the update's waiting sentence
    /// (T2-B7). Not a failure, as the update's own events say. Under
    /// `--resign-tv`, its Apple TV didn't answer before anything was signed
    /// (`XcodeTVStore.waitingSentence`).
    /// `nextStep`: the build stopped at a step only the person can take
    /// (`CLIContract.NextStep`), which `error` describes. Nil for every other
    /// ending, and from a CLI before 2.3.2.
    case buildEnd(app: String, ok: Bool, error: String?, elapsedSeconds: Double?, stopped: Bool = false,
                  waiting: Bool = false, nextStep: String? = nil)
    case canisterResult(CanisterPackage)
    case canisterSearchEnd(count: Int)
    case canisterFetchStart(target: String)
    case canisterFetchEnd(CanisterFetchResult)
    case repoAdded(RepoRecord)
    case repoRemoved(url: String)
    case repo(RepoRecord)
    case repoRefreshStart(url: String)
    case repoPackage(RepoPackage)
    case repoPackagesEnd(url: String, count: Int)
    case reposEnd(count: Int)
    case appAdded(AppAddedRecord)
    case appRemoved(AppRemovedRecord)
    case appUpdated(AppUpdatedRecord)
    case deliveryState(DeliveryStateRecord)
    case reconcileChecked(ReconcileCheckedRecord)
    case cachedIPA(CachedIPARecord)
    case ipaProvided(CachedIPARecord)
    case ipaInfo(IPAInfoRecord)
    case stagedIPA(StagedIPARecord)
    case stagedIPAsEnd(count: Int)
    case stagedIPADeleted(StagedIPADeletedRecord)
    case stagedIPAInUse(StagedIPAInUseRecord)
    case handedToPlayCover(HandedToPlayCoverRecord)
    case playCoverInstalled(PlayCoverInstalledRecord)
    case playCoverInstallUnconfirmed(PlayCoverInstallUnconfirmedRecord)
    case ipaExported(IPAExportedRecord)
    case ipaSaved(IPASavedRecord)
    case tweakAttached(TweakMutationRecord)
    case tweakDetached(TweakMutationRecord)
    case tweakDeleted(TweakDeletedRecord)
    case tweakInUse(TweakInUseRecord)
    case settingsUpdated(SettingsUpdatedRecord)
    case settings(SettingsRecord)
    case portalSet(PortalSetRecord)
    case portalCleared(PortalClearedRecord)
    /// `--init --account …` (`AccountSetupStore`): one thing done, then the result.
    case initStep(InitStepRecord)
    case initResult(InitResultRecord)
    case buildRecord(BuildRecord)
    case buildPruned(BuildPrunedRecord)
    case pruneEnd(PruneSummary)
    case encryptedBinaries(EncryptedBinariesRecord)
    case liveContainerChoice(LiveContainerChoiceRecord)
    case device(DeviceRecord)
    case deviceBrief(BriefDeviceRecord)
    case deviceInfo(DeviceInfoRecord)
    case lcStatus(LCStatusRecord)
    case lcInstallProgress(LCInstallProgressRecord)
    case lcInstallWaiting(LCInstallWaitingRecord)
    case lcInstalled(LCInstalledRecord)
    case lcCertPushed(LCCertPushedRecord)
    case lcCleaned(LCCleanedRecord)
    case artwork(ArtworkRecord)
    case deviceError(DeviceErrorRecord)
    case deviceSeen(SeenDeviceRecord)
    // Apple TV (2.6): `--pair-apple-tv` and `--forget-device`.
    case appleTVFound(AppleTVFoundRecord)
    case appleTVPin(AppleTVPinRecord)
    case appleTVPaired(AppleTVPairedRecord)
    case appleTVPairFailed(AppleTVPairFailedRecord)
    case deviceForgotten(DeviceForgottenRecord)
    /// `--xcode-tv-status`: a free Apple ID's Apple TV setup through Xcode
    /// (`XcodeTVRecords.swift`).
    case xcodeTVStatus(XcodeTVStatus)
    case devicesEnd(count: Int)
    case preflightCheck(PreflightCheck)
    /// `account` is nil from a CLI that predates free mode.
    case preflightEnd(okCount: Int, failCount: Int, account: AccountMode?)
    // App Store acquisition — records in `AppStoreRecords.swift`.
    case appStoreStatus(AppStoreStatusRecord)
    case appStoreVersion(AppStoreVersionRecord)
    case appStoreStage(AppStoreStageRecord)
    case appStoreDecrypted(AppStoreDecryptedRecord)
    case appStoreAlreadyStaged(AppStoreAlreadyStagedRecord)
    case appStoreRefused(AppStoreRefusalRecord)
    case appStoreLogin(AppStoreLoginRecord)
    case appStoreLogout(AppStoreLogoutRecord)
    case appStoreEnrollCandidate(EnrollCandidateRecord)
    case appStoreEnrollCandidatesEnd(EnrollCandidatesEndRecord)
    case appStoreEnrollCommand(EnrollCommandRecord)
    case appStoreEnrolled(EnrolledRecord)
    case appStoreClaimed(AppStoreClaimedRecord)
    case appStoreSearchResult(AppStoreSearchResult)
    case appStoreSearchEnd(AppStoreSearchEndRecord)
    case appStoreSearchFailed(AppStoreSearchFailedRecord)
    /// `--appstore-versions`: one version the App Store serves, then the sentinel.
    case appStoreRelease(AppStoreReleaseRecord)
    case appStoreReleasesEnd(AppStoreReleasesEndRecord)
    /// A get held the app at a version, or let go (`version` nil).
    case appStoreHold(AppStoreHoldRecord)
    case updateCheck(UpdateCheckRecord)
    // What Graft keeps outside Graft.app (`--remove-data`); records in
    // `RemoveDataRecords.swift`.
    case dataItem(DataItemRecord)
    case dataItemsEnd(DataItemsEndRecord)
    case dataRemoved(DataRemovedRecord)
    case dataRemovalEnd(DataRemovalEndRecord)
    case updateProgress(UpdateProgressRecord)
    case updateDownloadEnd(UpdateDownloadRecord)
    case updateInstall(UpdateInstallRecord)
    /// `graft --update` (`UpdateRecords.swift`).
    case updatePlan(UpdatePlanRecord)
    case updateStep(UpdateStepRecord)
    case updateStopping(UpdateStoppingRecord)
    case updateAppEnd(UpdateAppEndRecord)
    case updateEnd(UpdateEndRecord)
    case updateTargetDropped(UpdateTargetDroppedRecord)
    case unknown(type: String, raw: [String: Any])

    enum DecodeError: Error {
        case missingType
        case notJsonObject
    }

    private struct TypeOnly: Decodable { let type: String }

    /// `delivery` is `null` on the wire when the CLI genuinely does not know
    /// which mode this build would use: `_do_reinstall_build` emits it that
    /// way for an app that has been removed from config.yaml, deliberately, so
    /// that the guard which raises "no longer in config.yaml" can still run
    /// *inside* the build envelope and be reported as a build-end.
    ///
    /// Carried through as nil rather than defaulted. A `?? .sideload` here
    /// turned "we don't know" into a confident claim the CLI had explicitly
    /// declined to make — and, for the livecontainer apps this tool mostly
    /// builds, a confident claim of the opposite mode, printed one line above
    /// the error saying the app is gone.
    private struct BuildStartPayload: Decodable {
        let app: String?
        let bundleId: String?
        let delivery: DeliveryMode?
        enum CodingKeys: String, CodingKey {
            case app, delivery
            case bundleId = "bundle_id"
        }
    }

    private struct LogPayload: Decodable {
        let source: String?
        let line: String?
    }

    private struct BuildEndPayload: Decodable {
        let app: String?
        let ok: Bool?
        let error: String?
        let elapsedSeconds: Double?
        /// Optional on the wire: a CLI from before C-STOP never sends it.
        let stopped: Bool?
        /// Only under `graft --update`, and only when true (T2-B7).
        let waiting: Bool?
        /// Only on a failure that is the person's step to take (2.3.2 D1).
        let nextStep: String?
        enum CodingKeys: String, CodingKey {
            case app, ok, error, stopped, waiting
            case elapsedSeconds = "elapsed_seconds"
            case nextStep = "next_step"
        }
    }

    private struct CanisterSearchEndPayload: Decodable {
        let count: Int?
    }

    private struct DevicesEndPayload: Decodable {
        let count: Int?
    }

    private struct PreflightEndPayload: Decodable {
        let okCount: Int?
        let failCount: Int?
        let account: AccountMode?
        enum CodingKeys: String, CodingKey {
            case okCount = "ok_count"
            case failCount = "fail_count"
            case account
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            okCount = try c.decodeIfPresent(Int.self, forKey: .okCount)
            failCount = try c.decodeIfPresent(Int.self, forKey: .failCount)
            // An unknown spelling is "not known", as on `AppRecord`.
            account = (try? c.decodeIfPresent(AccountMode.self, forKey: .account)) ?? nil
        }
    }

    private struct AccountPayload: Decodable {
        let account: AccountMode
    }

    private struct CanisterFetchStartPayload: Decodable {
        let target: String?
    }

    private struct CanisterFetchEndPayload: Decodable {
        let ok: Bool?
        let filename: String?
        let sizeBytes: Int?
        let path: String?
        let error: String?
        enum CodingKeys: String, CodingKey {
            case ok, filename, path, error
            case sizeBytes = "size_bytes"
        }
    }

    private struct RepoRemovedPayload: Decodable {
        let url: String?
    }

    private struct RepoRefreshStartPayload: Decodable {
        let url: String?
    }

    private struct RepoPackagesEndPayload: Decodable {
        let url: String?
        let count: Int?
    }

    private struct ReposEndPayload: Decodable {
        let count: Int?
    }

    private struct StagedIPAsEndPayload: Decodable {
        let count: Int?
    }

    private struct IPAProvidedPayload: Decodable {
        let app: String
        let bundleId: String
        let version: String
        let filename: String
        let path: String
        let sizeBytes: Int
        let platform: AppPlatform?
        /// `--provide-ipa`'s alone; absent from a get's, and from an older CLI's.
        let buildsFromInstead: String?
        enum CodingKeys: String, CodingKey {
            case app, version, filename, path, platform
            case bundleId = "bundle_id"
            case sizeBytes = "size_bytes"
            case buildsFromInstead = "builds_from_instead"
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            app = try c.decode(String.self, forKey: .app)
            bundleId = try c.decode(String.self, forKey: .bundleId)
            version = try c.decode(String.self, forKey: .version)
            filename = try c.decode(String.self, forKey: .filename)
            path = try c.decode(String.self, forKey: .path)
            sizeBytes = try c.decode(Int.self, forKey: .sizeBytes)
            platform = (try? c.decodeIfPresent(AppPlatform.self, forKey: .platform)) ?? nil
            buildsFromInstead = try c.decodeIfPresent(String.self, forKey: .buildsFromInstead)
        }
    }

    static func decode(line: String) throws -> BuildEvent {
        guard let data = line.data(using: .utf8) else {
            throw DecodeError.notJsonObject
        }
        let decoder = JSONDecoder()
        let head = try decoder.decode(TypeOnly.self, from: data)

        switch head.type {
        case "account":
            return .account(try decoder.decode(AccountPayload.self, from: data).account)
        case "app":
            var record = try decoder.decode(AppRecord.self, from: data)
            record.readListsExactly(from: data)
            return .app(record)
        case "tweak":
            return .tweak(try decoder.decode(TweakRecord.self, from: data))
        case "tweak-update":
            return .tweakUpdate(try decoder.decode(TweakUpdateRecord.self, from: data))
        case "tweak-updates-end":
            return .tweakUpdatesEnd(try decoder.decode(TweakUpdatesEndRecord.self, from: data))
        case "tweak-updated":
            return .tweakUpdated(try decoder.decode(TweakUpdatedRecord.self, from: data))
        case "device-app":
            return .deviceApp(try decoder.decode(DeviceAppRecord.self, from: data))
        case "device-apps-end":
            return .deviceAppsEnd(try decoder.decode(DeviceAppsEndRecord.self, from: data))
        case "decrypt-start":
            struct P: Decodable { let bundleId: String
                enum CodingKeys: String, CodingKey { case bundleId = "bundle_id" } }
            return .decryptStart((try decoder.decode(P.self, from: data)).bundleId)
        case "decrypt-end":
            return .decryptEnd(try decoder.decode(DecryptEndRecord.self, from: data))
        case "decrypt-failed":
            return .decryptFailed(try decoder.decode(DecryptFailedRecord.self, from: data))
        case "decrypt-check":
            return .decryptCheck(try decoder.decode(DecryptCheckRecord.self, from: data))
        case "jailbreak-probe":
            return .jailbreakProbe(try decoder.decode(JailbreakProbeRecord.self, from: data))
        case "jit-check":
            return .jitCheck(try decoder.decode(JITCheckRecord.self, from: data))
        case "jit-step":
            return .jitStep(try decoder.decode(JITStepRecord.self, from: data))
        case "jit-attached":
            return .jitAttached(try decoder.decode(JITAttachedRecord.self, from: data))
        case "jit-waiting":
            return .jitWaiting
        case "jit-request":
            return .jitRequest(try decoder.decode(JITRequestRecord.self, from: data))
        case "jit-region":
            return .jitRegion(try decoder.decode(JITRegionRecord.self, from: data))
        case "jit-stopping":
            return .jitStopping(try decoder.decode(JITStoppingRecord.self, from: data))
        case "jit-end":
            return .jitEnd(try decoder.decode(JITEndRecord.self, from: data))
        case "jit-ddi-removed":
            return .jitDDIRemoved(try decoder.decode(JITDDIRemovedRecord.self, from: data))
        case "build-start":
            let p = try decoder.decode(BuildStartPayload.self, from: data)
            return .buildStart(
                app: p.app ?? "",
                bundleId: p.bundleId ?? "",
                delivery: p.delivery
            )
        case "log":
            let p = try decoder.decode(LogPayload.self, from: data)
            return .log(source: p.source ?? "", line: p.line ?? "")
        case "build-end":
            let p = try decoder.decode(BuildEndPayload.self, from: data)
            return .buildEnd(
                app: p.app ?? "",
                ok: p.ok ?? false,
                error: p.error,
                elapsedSeconds: p.elapsedSeconds,
                stopped: p.stopped ?? false,
                waiting: p.waiting ?? false,
                nextStep: p.nextStep
            )
        case "stage":
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw DecodeError.notJsonObject
            }
            let extras = json.filter { $0.key != "type" && $0.key != "name" && $0.key != "status" }
            return .stage(
                name: (json["name"] as? String) ?? "",
                status: (json["status"] as? String) ?? "",
                fields: extras
            )
        case "build-record":
            return .buildRecord(try decoder.decode(BuildRecord.self, from: data))
        case "build-pruned":
            return .buildPruned(try decoder.decode(BuildPrunedRecord.self, from: data))
        case "prune-end":
            return .pruneEnd(try decoder.decode(PruneSummary.self, from: data))
        case "encrypted-binaries":
            return .encryptedBinaries(
                try decoder.decode(EncryptedBinariesRecord.self, from: data)
            )
        case "livecontainer-choice":
            return .liveContainerChoice(
                try decoder.decode(LiveContainerChoiceRecord.self, from: data)
            )
        case "device":
            return .device(try decoder.decode(DeviceRecord.self, from: data))
        case "device-brief":
            return .deviceBrief(try decoder.decode(BriefDeviceRecord.self, from: data))
        case "device-info":
            return .deviceInfo(try decoder.decode(DeviceInfoRecord.self, from: data))
        case "lc-status":
            return .lcStatus(try decoder.decode(LCStatusRecord.self, from: data))
        case "lc-install-progress":
            return .lcInstallProgress(try decoder.decode(LCInstallProgressRecord.self, from: data))
        case "lc-install-waiting":
            return .lcInstallWaiting(try decoder.decode(LCInstallWaitingRecord.self, from: data))
        case "lc-installed":
            return .lcInstalled(try decoder.decode(LCInstalledRecord.self, from: data))
        case "lc-cert-pushed":
            return .lcCertPushed(try decoder.decode(LCCertPushedRecord.self, from: data))
        case "lc-cleaned":
            return .lcCleaned(try decoder.decode(LCCleanedRecord.self, from: data))
        case "artwork":
            return .artwork(try decoder.decode(ArtworkRecord.self, from: data))
        case "device-error":
            return .deviceError(try decoder.decode(DeviceErrorRecord.self, from: data))
        case "device-seen":
            return .deviceSeen(try decoder.decode(SeenDeviceRecord.self, from: data))
        case "appletv-found":
            return .appleTVFound(try decoder.decode(AppleTVFoundRecord.self, from: data))
        case "appletv-pin":
            return .appleTVPin(try decoder.decode(AppleTVPinRecord.self, from: data))
        case "appletv-paired":
            return .appleTVPaired(try decoder.decode(AppleTVPairedRecord.self, from: data))
        case "appletv-pair-failed":
            return .appleTVPairFailed(try decoder.decode(AppleTVPairFailedRecord.self, from: data))
        case "device-forgotten":
            return .deviceForgotten(try decoder.decode(DeviceForgottenRecord.self, from: data))
        case "xcode-tv-status":
            return .xcodeTVStatus(try decoder.decode(XcodeTVStatus.self, from: data))
        case "devices-end":
            let p = try decoder.decode(DevicesEndPayload.self, from: data)
            return .devicesEnd(count: p.count ?? 0)
        case "preflight-check":
            return .preflightCheck(try decoder.decode(PreflightCheck.self, from: data))
        case "preflight-end":
            let p = try decoder.decode(PreflightEndPayload.self, from: data)
            return .preflightEnd(
                okCount: p.okCount ?? 0, failCount: p.failCount ?? 0, account: p.account
            )
        case "canister-result":
            return .canisterResult(try decoder.decode(CanisterPackage.self, from: data))
        case "canister-search-end":
            let p = try decoder.decode(CanisterSearchEndPayload.self, from: data)
            return .canisterSearchEnd(count: p.count ?? 0)
        case "canister-fetch-start":
            let p = try decoder.decode(CanisterFetchStartPayload.self, from: data)
            return .canisterFetchStart(target: p.target ?? "")
        case "canister-fetch-end":
            let p = try decoder.decode(CanisterFetchEndPayload.self, from: data)
            if p.ok == true, let filename = p.filename, let size = p.sizeBytes {
                return .canisterFetchEnd(.success(filename: filename, sizeBytes: size, path: p.path))
            } else {
                return .canisterFetchEnd(.failure(error: p.error ?? "fetch failed"))
            }
        case "repo-added":
            return .repoAdded(try decoder.decode(RepoRecord.self, from: data))
        case "repo-removed":
            let p = try decoder.decode(RepoRemovedPayload.self, from: data)
            return .repoRemoved(url: p.url ?? "")
        case "repo":
            return .repo(try decoder.decode(RepoRecord.self, from: data))
        case "repo-refresh-start":
            let p = try decoder.decode(RepoRefreshStartPayload.self, from: data)
            return .repoRefreshStart(url: p.url ?? "")
        case "repo-package":
            return .repoPackage(try decoder.decode(RepoPackage.self, from: data))
        case "repo-packages-end":
            let p = try decoder.decode(RepoPackagesEndPayload.self, from: data)
            return .repoPackagesEnd(url: p.url ?? "", count: p.count ?? 0)
        case "repos-end":
            let p = try decoder.decode(ReposEndPayload.self, from: data)
            return .reposEnd(count: p.count ?? 0)
        case "app-added":
            return .appAdded(try decoder.decode(AppAddedRecord.self, from: data))
        case "app-removed":
            return .appRemoved(try decoder.decode(AppRemovedRecord.self, from: data))
        case "app-updated":
            return .appUpdated(try decoder.decode(AppUpdatedRecord.self, from: data))
        case "delivery-state":
            return .deliveryState(try decoder.decode(DeliveryStateRecord.self, from: data))
        case "reconcile-checked":
            return .reconcileChecked(try decoder.decode(ReconcileCheckedRecord.self, from: data))
        case "cached-ipa":
            // The "missing" event omits all fields except exists+app; decode
            // permissively so a partial JSON shape doesn't fail.
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw DecodeError.notJsonObject
            }
            let exists = json["exists"] as? Bool ?? false
            let record = CachedIPARecord(
                exists: exists,
                app: (json["app"] as? String) ?? "",
                bundleId: exists ? ((json["bundle_id"] as? String) ?? "") : "",
                version: exists ? ((json["version"] as? String) ?? "") : "",
                filename: exists ? ((json["filename"] as? String) ?? "") : "",
                path: exists ? ((json["path"] as? String) ?? "") : "",
                sizeBytes: exists ? ((json["size_bytes"] as? Int) ?? 0) : 0,
                savesIPA: exists && ((json["save_ipa"] as? Bool) ?? false)
            )
            return .cachedIPA(record)
        case "ipa-provided":
            // ipa-provided is always a full payload — same shape as cached-ipa
            // with exists implicitly true.
            let r = try decoder.decode(IPAProvidedPayload.self, from: data)
            return .ipaProvided(CachedIPARecord(
                exists: true,
                app: r.app,
                bundleId: r.bundleId,
                version: r.version,
                filename: r.filename,
                path: r.path,
                sizeBytes: r.sizeBytes,
                platform: r.platform,
                buildsFromInstead: r.buildsFromInstead
            ))
        case "ipa-info":
            return .ipaInfo(try decoder.decode(IPAInfoRecord.self, from: data))
        case "staged-ipa":
            return .stagedIPA(try decoder.decode(StagedIPARecord.self, from: data))
        case "staged-ipas-end":
            let p = try decoder.decode(StagedIPAsEndPayload.self, from: data)
            return .stagedIPAsEnd(count: p.count ?? 0)
        case "staged-ipa-deleted":
            return .stagedIPADeleted(try decoder.decode(StagedIPADeletedRecord.self, from: data))
        case "staged-ipa-in-use":
            return .stagedIPAInUse(try decoder.decode(StagedIPAInUseRecord.self, from: data))
        case "handed-to-playcover":
            return .handedToPlayCover(try decoder.decode(HandedToPlayCoverRecord.self, from: data))
        case "playcover-installed":
            return .playCoverInstalled(try decoder.decode(PlayCoverInstalledRecord.self, from: data))
        case "playcover-install-unconfirmed":
            return .playCoverInstallUnconfirmed(
                try decoder.decode(PlayCoverInstallUnconfirmedRecord.self, from: data)
            )
        case "ipa-exported":
            return .ipaExported(try decoder.decode(IPAExportedRecord.self, from: data))
        case "ipa-saved":
            return .ipaSaved(try decoder.decode(IPASavedRecord.self, from: data))
        case "tweak-attached":
            return .tweakAttached(try decoder.decode(TweakMutationRecord.self, from: data))
        case "tweak-detached":
            return .tweakDetached(try decoder.decode(TweakMutationRecord.self, from: data))
        case "settings":
            return .settings(try decoder.decode(SettingsRecord.self, from: data))
        case "settings-updated":
            return .settingsUpdated(try decoder.decode(SettingsUpdatedRecord.self, from: data))
        case "portal-set":
            return .portalSet(try decoder.decode(PortalSetRecord.self, from: data))
        case "portal-cleared":
            return .portalCleared(try decoder.decode(PortalClearedRecord.self, from: data))
        case "tweak-in-use":
            return .tweakInUse(try decoder.decode(TweakInUseRecord.self, from: data))
        case "tweak-deleted":
            return .tweakDeleted(try decoder.decode(TweakDeletedRecord.self, from: data))
        case "appstore-status":
            return .appStoreStatus(try decoder.decode(AppStoreStatusRecord.self, from: data))
        case "appstore-version":
            return .appStoreVersion(try decoder.decode(AppStoreVersionRecord.self, from: data))
        case "appstore-stage":
            struct P: Decodable { let app: String; let stage: String }
            let p = try decoder.decode(P.self, from: data)
            return .appStoreStage(AppStoreStageRecord(app: p.app, stage: AppStoreStage(raw: p.stage)))
        case "appstore-decrypted":
            return .appStoreDecrypted(try decoder.decode(AppStoreDecryptedRecord.self, from: data))
        case "appstore-already-staged":
            return .appStoreAlreadyStaged(try decoder.decode(AppStoreAlreadyStagedRecord.self, from: data))
        case "appstore-refused":
            return .appStoreRefused(try decoder.decode(AppStoreRefusalRecord.self, from: data))
        case "appstore-login":
            return .appStoreLogin(try decoder.decode(AppStoreLoginRecord.self, from: data))
        case "appstore-logout":
            return .appStoreLogout(try decoder.decode(AppStoreLogoutRecord.self, from: data))
        case "appstore-enroll-candidate":
            return .appStoreEnrollCandidate(try decoder.decode(EnrollCandidateRecord.self, from: data))
        case "appstore-enroll-candidates-end":
            return .appStoreEnrollCandidatesEnd(try decoder.decode(EnrollCandidatesEndRecord.self, from: data))
        case "appstore-enroll-command":
            return .appStoreEnrollCommand(try decoder.decode(EnrollCommandRecord.self, from: data))
        case "appstore-enrolled":
            return .appStoreEnrolled(try decoder.decode(EnrolledRecord.self, from: data))
        case "appstore-claimed":
            return .appStoreClaimed(try decoder.decode(AppStoreClaimedRecord.self, from: data))
        case "appstore-search-result":
            return .appStoreSearchResult(try decoder.decode(AppStoreSearchResult.self, from: data))
        case "appstore-search-end":
            return .appStoreSearchEnd(try decoder.decode(AppStoreSearchEndRecord.self, from: data))
        case "appstore-search-failed":
            return .appStoreSearchFailed(try decoder.decode(AppStoreSearchFailedRecord.self, from: data))
        case "appstore-release":
            return .appStoreRelease(try decoder.decode(AppStoreReleaseRecord.self, from: data))
        case "appstore-releases-end":
            return .appStoreReleasesEnd(try decoder.decode(AppStoreReleasesEndRecord.self, from: data))
        case "appstore-hold":
            return .appStoreHold(try decoder.decode(AppStoreHoldRecord.self, from: data))
        case "update-check":
            return .updateCheck(try decoder.decode(UpdateCheckRecord.self, from: data))
        case "data-item":
            return .dataItem(try decoder.decode(DataItemRecord.self, from: data))
        case "data-items-end":
            return .dataItemsEnd(try decoder.decode(DataItemsEndRecord.self, from: data))
        case "data-removed":
            return .dataRemoved(try decoder.decode(DataRemovedRecord.self, from: data))
        case "data-removal-end":
            return .dataRemovalEnd(try decoder.decode(DataRemovalEndRecord.self, from: data))
        case "update-progress":
            return .updateProgress(try decoder.decode(UpdateProgressRecord.self, from: data))
        case "update-download-end":
            return .updateDownloadEnd(try decoder.decode(UpdateDownloadRecord.self, from: data))
        case "update-install":
            return .updateInstall(try decoder.decode(UpdateInstallRecord.self, from: data))
        case "update-plan":
            return .updatePlan(try decoder.decode(UpdatePlanRecord.self, from: data))
        case "update-step":
            return .updateStep(try decoder.decode(UpdateStepRecord.self, from: data))
        case "update-stopping":
            return .updateStopping(try decoder.decode(UpdateStoppingRecord.self, from: data))
        case "update-app-end":
            return .updateAppEnd(try decoder.decode(UpdateAppEndRecord.self, from: data))
        case "update-end":
            return .updateEnd(try decoder.decode(UpdateEndRecord.self, from: data))
        case "update-target-dropped":
            return .updateTargetDropped(try decoder.decode(UpdateTargetDroppedRecord.self, from: data))
        case "init-step":
            return .initStep(try decoder.decode(InitStepRecord.self, from: data))
        case "init-result":
            return .initResult(try decoder.decode(InitResultRecord.self, from: data))
        default:
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw DecodeError.notJsonObject
            }
            return .unknown(type: head.type, raw: json)
        }
    }
}

/// The slice of `BuildEvent` that a live build panel actually renders: a build
/// starting, its stages advancing, its log lines, and its outcome.
///
/// This exists so the panels don't have to `switch` over all of `BuildEvent`.
/// They used to, and every new event type — `.tweakDeleted`, then
/// `.appRemoved`/`.appUpdated` — broke two unrelated view files until somebody
/// appended another name to a thirty-case ignore list. The compile error taught
/// nobody anything; it just produced churn. `BuildEvent.decode` still has a
/// `default:`, and that is the one place a new event genuinely has to be
/// considered.
///
/// Deliberately narrower than the events it comes from: `.stage`'s `fields`
/// dictionary, `.buildStart`'s bundle id and `.buildEnd`'s app name are all
/// dropped, because no panel reads them. Widen this when a panel needs more,
/// not before.
enum BuildProgress: Equatable {
    /// `delivery` is optional for the same reason the event's is: nil is the
    /// CLI saying it does not know, and a panel that cannot represent that has
    /// no choice but to invent an answer. `deliveryLabel` is what every panel
    /// renders, so the three of them can't phrase "unknown" three ways.
    case start(app: String, delivery: DeliveryMode?)
    case stage(name: String, status: String)
    case log(source: String, line: String)
    /// The archive retention sweep that runs on a successful build, just
    /// before `build-end`. Carries the summary only: the CLI also emits one
    /// `build-pruned` per file, and rendering those would drown the build.
    case pruned(PruneSummary)
    /// Binaries the decryption check found still encrypted. Part of the build
    /// stream — it happens at stage 2.5, mid-transcript — and the one line in
    /// that transcript that contradicts the `✓ done` printed under it.
    ///
    /// This is the widening the comment above invites, and deliberately not
    /// confined to the one panel that can receive it today: every panel that
    /// renders this type ships an IPA to a phone, and one that silently drops
    /// "this build will not launch" is the bug this case was added to close.
    /// The compile error in the other panel is the decision being asked for.
    case encrypted(EncryptedBinariesRecord)
    /// Which LiveContainer the push landed in, when several are installed.
    /// Part of the build stream for the same reason `.encrypted` is: it
    /// happens mid-transcript, it decides whether the user finds the IPA at
    /// all, and it is the one line in an otherwise green build that says the
    /// obvious next action is not the one they are about to take.
    case liveContainerChoice(LiveContainerChoiceRecord)
    /// What an export (`--export-ipa`) wrote, just before its `build-end`.
    /// Part of the stream because it is the export's result: the one line
    /// that says where the file went, and the record the pane's confirmation
    /// and its Show in Finder are drawn from.
    case exported(IPAExportedRecord)
    case finished(ok: Bool, error: String?, elapsed: Double?)
    /// The build stopped at a step only the person can take, and the CLI
    /// said which (`build-end`'s `next_step`, 2.3.2 D1): Developer Mode off
    /// on the device a development-signed build installs on. Its own case
    /// rather than `finished(ok: false)`, for the reason `stopped` is: it is
    /// a required step, not a failure, and every panel that switches over
    /// this type decides what it shows for one. The CLI still exits 1 and
    /// writes a failed history row, with `next_step` on it too.
    case nextStep(BuildNextStep, elapsed: Double?)
    /// The build was stopped, and the CLI said so: a `build-end` with
    /// `stopped: true` (C-STOP). Its own case rather than `finished(ok:
    /// false)`, because that is the one reading it must never get — a stop is
    /// the thing the user asked for, not a failure, and every panel that
    /// switches over this type has to decide what it shows for one.
    ///
    /// The CLI writes no history row for it, so there is no "last build" to
    /// describe it either: what the panel had is all there is.
    case stopped(elapsed: Double?)

    /// Whether a build stream reported being stopped.
    ///
    /// Read off `RunResult.events` once the subprocess has returned — the
    /// callback that would also see it may not have run yet — so that a stop
    /// the app did not start (a `kill` from Terminal, the CLI's own SIGINT)
    /// is read as a stop and not as the non-zero exit that follows it.
    static func stopReported(in events: [BuildEvent]) -> Bool {
        events.contains { if case .stopped? = $0.progress { return true }; return false }
    }

    /// The step a build stream stopped at (`nextStep`), or nil. Read off
    /// `RunResult.events` once the subprocess has returned, as
    /// `stopReported` is, so its non-zero exit isn't read as a failure.
    static func nextStepReported(in events: [BuildEvent]) -> BuildNextStep? {
        for event in events.reversed() {
            if case let .nextStep(step, _)? = event.progress { return step }
        }
        return nil
    }
}

/// A build that stopped at a step only the person can take (`build-end`'s
/// `next_step`, `BuildProgress.nextStep`): Developer Mode is off on the
/// device. Not a failure. The app pane shows it as what to do next, in
/// neutral colors (`AppDetailView.nextStepCard`), and the build log, the
/// header and the banner say it the same way.
///
/// Only the steps this app knows (`CLIContract.NextStep`): a `next_step` it
/// doesn't is read as the failure the build also is, red, with the CLI's
/// words.
struct BuildNextStep: Equatable {
    /// `CLIContract.NextStep`'s word for it.
    let kind: String
    /// What the CLI said, as a sentence: "Developer Mode is off on Example
    /// iPhone."
    let message: String
    /// Its hint: what to do, where. Nil when it sent none.
    let instructions: String?

    /// The card's title, the log's line and the banner's title.
    static let developerModeTitle = "Turn on Developer Mode"
    /// The CLI's hint, word for word (`developer_mode.TURN_ON`): the app
    /// page's card says it before a build stops on it
    /// (`AppDetailView.developerModeLines`).
    static let turnOnDeveloperMode = "Turn on Developer Mode on your iPhone or iPad in Settings › Privacy & "
        + "Security › Developer Mode, then restart it."
    /// What follows the instructions: the build that needed it.
    static let thenBuild = "Then press Build & Install again."

    /// `said`, as `build-end`'s `error` and the history row carry it:
    /// `GraftError`'s message, then "\n  hint: " and its hint. Nil for a
    /// kind this app doesn't know.
    init?(kind: String?, said: String?) {
        guard kind == CLIContract.NextStep.developerMode else { return nil }
        self.kind = CLIContract.NextStep.developerMode
        let parts = (said ?? "").components(separatedBy: "\n  hint: ")
        let message = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        self.message = message.isEmpty || message.hasSuffix(".") ? message : message + "."
        let hint = parts.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        self.instructions = hint.isEmpty ? nil : AppUpdateText.sentence(hint.hasSuffix(".") ? hint : hint + ".")
    }

    var title: String { Self.developerModeTitle }

    /// Every line the card says under its title, in order.
    var lines: [String] {
        [message, instructions, Self.thenBuild].compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// What the Builds list and a build log's badge say for a build that
    /// stopped at this step, in place of "Failed".
    static let historyStatus = "Needs Developer Mode"

    /// What a log says under its title: the card's lines without "Then press
    /// Build & Install again.", since an update's progress log shows the
    /// same `build-end`, and there Build & Install isn't what runs again.
    var logLines: [String] {
        [message, instructions].compactMap { $0 }.filter { !$0.isEmpty }
    }
}

/// A build stage as the app shows it: the CLI's `stage` names (`acquire`,
/// `cyan`, `lc-push`…) in plain words, for the header's "Adding tweaks…", the
/// build log's lines and a Stop's line (2.3.2 C7). Display only: the names on
/// the wire, which the app branches on (`CLIContract.Stage`), and
/// `--describe` don't change.
enum StageName {
    /// Every stage the CLI emits (`json_output.STAGE_NAMES`), and the pane's
    /// own "starting", before the CLI's first.
    static let plainNames: [String: String] = [
        "acquire": "Finding the IPA",
        CLIContract.Stage.decryptionCheck: "Checking decryption",
        "cyan": "Adding tweaks",
        "sign": "Signing",
        CLIContract.Stage.liveContainerPush: "Sending to LiveContainer",
        CLIContract.Stage.sideloadInstall: "Installing",
        "archive": "Saving a copy",
        "export": "Exporting",
        "starting": "Starting",
    ]

    /// `stage` in plain words. One this app doesn't know yet (a newer CLI's)
    /// reads as its own name, capitalized, with its dashes as spaces.
    static func plain(_ stage: String) -> String {
        if let name = plainNames[stage] { return name }
        let words = stage.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// "Stopped while adding tweaks.": a Stop's line, naming the stage the
    /// build was in.
    static func stoppedLine(_ stage: String?) -> String {
        guard let stage else { return "Stopped." }
        let name = plain(stage)
        return "Stopped while \(name.prefix(1).lowercased() + name.dropFirst())."
    }
}

extension Optional where Wrapped == DeliveryMode {
    /// How a build stream's delivery mode reads in a log line.
    ///
    /// Spelled out rather than left to each panel's `?? "sideload"`, because
    /// that default was the bug: the one case that produces nil is a
    /// re-install of an app that is gone from config.yaml, and the line above
    /// the error saying so used to read "→ re-install: gone (sideload)" —
    /// naming a mode nothing had looked up, usually the wrong one.
    var buildLogLabel: String { self?.rawValue ?? "delivery unknown" }
}

extension Array where Element == BuildEvent {
    /// The lines `_warn` wrote (`log` events sourced
    /// `CLIContract.warningLogSource`): warnings about the verb that ran,
    /// which carried on anyway. A startup notice, or a device's "tap Trust",
    /// is not one.
    var warningLines: [String] {
        compactMap { event in
            if case let .log(source, line) = event, source == CLIContract.warningLogSource {
                return line
            }
            return nil
        }
    }
}

extension BuildEvent {
    /// This event's build-stream meaning, or nil for every event that isn't
    /// part of a build stream.
    ///
    /// The `default:` is the point of the whole type — a new `BuildEvent` case
    /// is not part of a build stream until someone decides it is, and until
    /// then it needs no edit here or in any view.
    var progress: BuildProgress? {
        switch self {
        case let .buildStart(app, _, delivery):
            return .start(app: app, delivery: delivery)
        case let .stage(name, status, _):
            return .stage(name: name, status: status)
        case let .log(source, line):
            return .log(source: source, line: line)
        case let .pruneEnd(summary):
            return .pruned(summary)
        case let .encryptedBinaries(record):
            return .encrypted(record)
        case let .liveContainerChoice(record):
            return .liveContainerChoice(record)
        case let .ipaExported(record):
            return .exported(record)
        case let .buildEnd(_, ok, error, elapsedSeconds, stopped, _, nextStep):
            // Ahead of `ok`: a stopped build-end carries `ok: false`, and
            // that is not a verdict on the build.
            if stopped { return .stopped(elapsed: elapsedSeconds) }
            // A step for the person, not a failure (D1), when it's one this
            // app knows; any other is the failure the build also is.
            if !ok, let step = BuildNextStep(kind: nextStep, said: error) {
                return .nextStep(step, elapsed: elapsedSeconds)
            }
            return .finished(ok: ok, error: error, elapsed: elapsedSeconds)
        default:
            return nil
        }
    }
}

extension String {
    func buildEvents() -> [BuildEvent] {
        split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { try? BuildEvent.decode(line: String($0)) }
    }
}

extension AppRecord {
    /// `infoPlist` and `exportEntitlements` read again from `data`'s JSON
    /// with JSONSerialization, which, unlike JSONDecoder, tells a real
    /// written `2.0` from the integer `2`: so a stored real is a real here, and
    /// read-only on its row (spec §7), not an editable Number that saves as
    /// an integer. Left as decoded when the JSON can't be read that way.
    mutating func readListsExactly(from data: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        if let raw = object["info_plist"] as? [String: Any], let exact = PlistValue.mapping(json: raw) {
            infoPlist = exact
        }
        if let raw = object["export_entitlements"] as? [String: Any], let exact = PlistValue.mapping(json: raw) {
            exportEntitlements = exact
        }
    }
}
