import Foundation

/// A value in an app's Info.plist keys or export entitlements, as the CLI's
/// `app` event carries it: JSON's types, which are a plist's but for data
/// and dates.
///
/// Decoded, a whole number is `.integer` whatever its JSON spelling:
/// JSONDecoder can't tell `2.0` from `2`. An app's two lists are read again
/// with JSONSerialization, which can (`AppRecord.readListsExactly`), and the
/// CLI keeps a real it stored when the same whole number comes back
/// (`app_options.keep_reals`).
enum PlistValue: Hashable, Decodable {
    case bool(Bool)
    case integer(Int)
    case real(Double)
    case text(String)
    case list([PlistValue])
    case dictionary([String: PlistValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .integer(v) }
        else if let v = try? c.decode(Double.self) { self = .real(v) }
        else if let v = try? c.decode(String.self) { self = .text(v) }
        else if let v = try? c.decode([PlistValue].self) { self = .list(v) }
        else if let v = try? c.decode([String: PlistValue].self) { self = .dictionary(v) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "not a plist value") }
    }

    /// A value as JSONSerialization reads it (`AppRecord.readListsExactly`):
    /// a Boolean is a CFBoolean, and a number is a real when it was written
    /// with a point or an exponent, which JSONDecoder can't tell. nil for
    /// anything a plist can't hold.
    static func from(json: Any) -> PlistValue? {
        switch json {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            return CFNumberIsFloatType(number) ? .real(number.doubleValue) : .integer(number.intValue)
        case let text as String:
            return .text(text)
        case let items as [Any]:
            let values = items.compactMap(from(json:))
            return values.count == items.count ? .list(values) : nil
        case let map as [String: Any]:
            return mapping(json: map).map(PlistValue.dictionary)
        default:
            return nil
        }
    }

    static func mapping(json map: [String: Any]) -> [String: PlistValue]? {
        var out: [String: PlistValue] = [:]
        for (key, raw) in map {
            guard let value = from(json: raw) else { return nil }
            out[key] = value
        }
        return out
    }

    /// As JSON text, for the CLI: keys sorted, and a real always with its
    /// point (`2.0`), which JSONEncoder writes as `2`.
    var json: String {
        switch self {
        case let .bool(v): return v ? "true" : "false"
        case let .integer(v): return String(v)
        case let .real(v): return v.isFinite ? "\(v)" : "0"
        case let .text(v): return Self.quoted(v)
        case let .list(items): return "[" + items.map(\.json).joined(separator: ",") + "]"
        case let .dictionary(map):
            return "{" + map.keys.sorted().map { Self.quoted($0) + ":" + map[$0]!.json }
                .joined(separator: ",") + "}"
        }
    }

    static func json(_ mapping: [String: PlistValue]) -> String { PlistValue.dictionary(mapping).json }

    private static func quoted(_ text: String) -> String {
        let data = (try? JSONEncoder().encode(text)) ?? Data(#""""#.utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// How a value reads on a row: "On", "1, 2", the text.
    var shown: String {
        switch self {
        case let .bool(v): return v ? "On" : "Off"
        case let .integer(v): return String(v)
        case let .real(v): return "\(v)"
        case let .text(v): return v
        case let .list(items): return items.map(\.shown).joined(separator: ", ")
        case .dictionary: return "Dictionary"
        }
    }
}

/// What a key-list row holds.
enum PlistKind: String, CaseIterable, Hashable {
    case boolean, number, text, numberList, textList
    /// A dictionary, a real, or any other list: set from the CLI or
    /// config.yaml, shown read-only (spec §7).
    case fixed

    /// The CLI's spelling (`app_options.KnownKey.type`).
    init?(cliType: String) {
        switch cliType {
        case "boolean": self = .boolean
        case "number": self = .number
        case "text": self = .text
        case "number-list": self = .numberList
        case "text-list": self = .textList
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .boolean: return "Boolean"
        case .number: return "Number"
        case .text: return "Text"
        case .numberList: return "List of numbers"
        case .textList: return "List of text"
        case .fixed: return "Set in config.yaml"
        }
    }

    /// What a row of this kind takes, in a sentence.
    var takes: String {
        switch self {
        case .boolean: return "a Boolean"
        case .number: return "a number"
        case .text: return "text"
        case .numberList: return "a list of numbers"
        case .textList: return "a list of text"
        case .fixed: return "a value set in config.yaml"
        }
    }

    /// What a new row of a key Graft doesn't know may be.
    static let editable: [PlistKind] = [.boolean, .number, .text, .numberList, .textList]
}

/// The advanced app options as the app shows them: which builds use each,
/// the Info.plist keys Edit App knows, and the keys it refuses. A copy of
/// the CLI's (`graft_ipa/app_options.py`), held here so the sheet needs no
/// CLI call; `CLIContractTests` pins each table to `--describe`.
enum AdvancedOptions {
    private static let everyTarget: Set<String> = ["livecontainer", "sideload", "export", "mac"]

    /// `app_option_targets`: the builds that use each field.
    static let targets: [String: Set<String>] = [
        "app_version": everyTarget, "minimum_ios": ["sideload", "export"], "icon": everyTarget,
        "info_plist": everyTarget, "export_entitlements": ["export"], "remove_watch_app": everyTarget,
        "enable_documents": ["sideload", "export"], "export_fakesign": ["export"], "thin": everyTarget,
    ]

    static func applies(_ field: CLIContract.AppOptionField, to delivery: DeliveryMode) -> Bool {
        targets[field.rawValue]?.contains(delivery.rawValue) ?? true
    }

    struct KnownKey: Equatable {
        let kind: PlistKind
        let allowed: [PlistValue]?
        /// Per target: "works", "untested", "conditional", "partial" or "none".
        let effects: [String: String]
        /// Per target, the note on the key's row: the tooltip of the row's
        /// tag (`tag(forKey:delivery:)`).
        let notes: [String: String?]
    }

    private static func perTarget(_ lc: String, _ ios: String, _ mac: String) -> [String: String] {
        ["livecontainer": lc, "sideload": ios, "export": ios, "mac": mac]
    }

    private static func notesPerTarget(_ lc: String?, _ ios: String?, _ mac: String?) -> [String: String?] {
        ["livecontainer": lc, "sideload": ios, "export": ios, "mac": mac]
    }

    private static let playCoverUntested = "Untested with PlayCover."
    private static let gameMode = KnownKey(
        kind: .boolean, allowed: nil, effects: perTarget("none", "works", "untested"),
        notes: notesPerTarget("No effect in LiveContainer: iOS reads Game Mode from LiveContainer's own Info.plist.",
                              nil, playCoverUntested)
    )
    static let orientations = ["UIInterfaceOrientationPortrait", "UIInterfaceOrientationPortraitUpsideDown",
                               "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"]

    /// `info_plist_keys`.
    static let knownKeys: [String: KnownKey] = [
        "UIRequiresFullScreen": KnownKey(
            kind: .boolean, allowed: nil, effects: perTarget("none", "untested", "untested"),
            notes: notesPerTarget("No effect in LiveContainer: iOS uses LiveContainer's own setting.",
                                  "On iPad only. Untested on iPad.", playCoverUntested)),
        "UIDeviceFamily": KnownKey(
            kind: .numberList, allowed: [.integer(1), .integer(2)],
            effects: perTarget("conditional", "untested", "untested"),
            notes: notesPerTarget(
                "In LiveContainer, only with the app's Compatibility Mode on. With it off, every app "
                    + "already runs at LiveContainer's size.",
                "The app's layout may not fit an iPad. Untested on iPad.",
                "Untested with PlayCover, which has its own window settings.")),
        "CADisableMinimumFrameDurationOnPhone": KnownKey(
            kind: .boolean, allowed: nil, effects: perTarget("untested", "untested", "none"),
            notes: notesPerTarget(
                "LiveContainer already allows 120 Hz. Either way, the app has to ask for more than 60 Hz itself.",
                "Lifts iOS's 60 Hz cap on ProMotion iPhones. The app still has to ask for more than 60 Hz itself.",
                "No effect on a Mac.")),
        "GCSupportsGameMode": gameMode,
        "LSSupportsGameMode": gameMode,
        "LSApplicationCategoryType": KnownKey(kind: .text, allowed: nil, effects: gameMode.effects, notes: gameMode.notes),
        "UISupportedInterfaceOrientations": KnownKey(
            kind: .textList, allowed: orientations.map(PlistValue.text),
            effects: perTarget("partial", "works", "untested"),
            notes: notesPerTarget(
                "In LiveContainer, LiveContainer's own list limits what iOS allows on iPhone. Its "
                    + "Orientation Lock is more reliable.", nil, playCoverUntested)),
    ]

    struct MenuEntry: Equatable {
        struct Added: Equatable { let key: String; let value: PlistValue }
        let label: String
        /// In the order the menu adds them.
        let adds: [Added]
    }

    /// `info_plist_add_menu`, in order.
    static let addMenu: [MenuEntry] = [
        MenuEntry(label: "Full screen only on iPad", adds: [.init(key: "UIRequiresFullScreen", value: .bool(true))]),
        MenuEntry(label: "Run as an iPad app on iPad",
                  adds: [.init(key: "UIDeviceFamily", value: .list([.integer(1), .integer(2)]))]),
        MenuEntry(label: "Allow 120 Hz on ProMotion iPhones",
                  adds: [.init(key: "CADisableMinimumFrameDurationOnPhone", value: .bool(true))]),
        MenuEntry(label: "Allow Game Mode", adds: [
            .init(key: "GCSupportsGameMode", value: .bool(true)),
            .init(key: "LSSupportsGameMode", value: .bool(true)),
            .init(key: "LSApplicationCategoryType", value: .text("public.app-category.games")),
        ]),
        MenuEntry(label: "Screen orientations",
                  adds: [.init(key: "UISupportedInterfaceOrientations", value: .list(orientations.map(PlistValue.text)))]),
    ]

    /// `info_plist_other_key_notes`.
    static let otherKeyNotes: [String: String?] = notesPerTarget(
        "Graft doesn't know if LiveContainer uses this key. iOS reads most keys that change how it "
            + "treats an app from LiveContainer's own Info.plist.", nil, nil)

    struct Reserved: Equatable {
        let key: String?
        let prefix: String?
        let reason: String
    }

    private static let setsIt = "Graft sets this itself: use "
    private static func refusing(_ keys: [String], _ reason: String) -> [Reserved] {
        keys.map { Reserved(key: $0, prefix: nil, reason: reason) }
    }

    /// `info_plist_reserved`, in the CLI's order.
    static let reserved: [Reserved] =
        refusing(["CFBundleIdentifier"], setsIt + "Keep bundle ID.")
        + refusing(["CFBundleDisplayName", "CFBundleName"], setsIt + "Name.")
        + refusing(["CFBundleShortVersionString", "CFBundleVersion"], setsIt + "Version number.")
        + refusing(["MinimumOSVersion"], setsIt + "Minimum iOS.")
        + refusing(["CFBundleIcons", "CFBundleIcons~ipad", "CFBundleIconFiles", "CFBundleIconFile",
                    "CFBundleIconName"], setsIt + "Icon.")
        + refusing(["UISupportedDevices"], setsIt + "Strip supported devices.")
        + refusing(["UIFileSharingEnabled", "UISupportsDocumentBrowser", "LSSupportsOpeningDocumentsInPlace"],
                   setsIt + "Show its Documents in Files.")
        + refusing(["CFBundleExecutable", "CFBundlePackageType", "CFBundleSupportedPlatforms",
                    "CFBundleInfoDictionaryVersion"], "Changing this stops the app from installing.")
        + [Reserved(key: nil, prefix: "LC", reason: "LiveContainer uses keys that start with LC for itself.")]

    static func reservedReason(_ key: String) -> String? {
        reserved.first { $0.key == key || ($0.prefix.map { key.hasPrefix($0) } ?? false) }?.reason
    }

    /// The note on a row of `key`, for the delivery the sheet shows: the
    /// tooltip of the row's tag.
    static func note(forKey key: String, delivery: DeliveryMode) -> String? {
        if let known = knownKeys[key] { return known.notes[delivery.rawValue] ?? nil }
        return otherKeyNotes[delivery.rawValue] ?? nil
    }

    /// One entry of the Add key menu, as the sheet draws it for a delivery.
    struct MenuItem: Equatable {
        let label: String
        let keys: [String]
        let enabled: Bool
        /// Its keys' tag (`tag(forKey:delivery:)`), or nil.
        let condition: String?
        var title: String {
            "\(label) — \(keys.joined(separator: ", "))" + (condition.map { " (\($0))" } ?? "")
        }
    }

    // The short tags a key's row and its menu entry show (D§6.4): each
    // stands for the key's note, which is the tag's tooltip.
    static let noEffectInLiveContainer = "no effect in LiveContainer"
    static let needsCompatibilityMode = "needs Compatibility Mode"
    static let limitedInLiveContainer = "limited in LiveContainer"
    static let untested = "untested"
    static let untestedOnIPad = "untested on iPad"
    static let untestedInLiveContainer = "untested in LiveContainer"

    /// The keys that only do something on an iPad: their untested tag says so.
    private static let iPadKeys: Set<String> = ["UIRequiresFullScreen", "UIDeviceFamily"]

    /// The tag on a row of `key` for the delivery the sheet shows, or nil
    /// when the key works there and has nothing to say. From the key's
    /// effect (`info_plist_keys`); a key Edit App doesn't know is tagged
    /// wherever it has a note.
    static func tag(forKey key: String, delivery: DeliveryMode) -> String? {
        guard let known = knownKeys[key] else {
            return note(forKey: key, delivery: delivery) == nil ? nil : untestedInLiveContainer
        }
        switch known.effects[delivery.rawValue] {
        case "none": return noEffectInLiveContainer
        case "conditional": return needsCompatibilityMode
        case "partial": return limitedInLiveContainer
        case "untested": return iPadKeys.contains(key) ? untestedOnIPad : untested
        default: return nil
        }
    }

    /// The menu for `delivery`: an entry that does nothing there is off, and
    /// each says its keys' tag, as the row it adds will (spec §7, phase 0).
    static func menu(for delivery: DeliveryMode) -> [MenuItem] {
        addMenu.map { entry in
            let first = entry.adds.first?.key
            let effect = first.flatMap { knownKeys[$0]?.effects[delivery.rawValue] }
            return MenuItem(label: entry.label, keys: entry.adds.map(\.key), enabled: effect != "none",
                            condition: first.flatMap { tag(forKey: $0, delivery: delivery) })
        }
    }

    // MARK: - What the rows say (D§6.4)

    // Edit App's option rows. Each explanation is the row's tooltip; what
    // stays on the sheet is a short tag, a warning, or a problem Save waits on.

    static let versionLabel = "Version number"
    /// An empty Version number or Minimum iOS keeps the app's own, and each
    /// field's placeholder says so: with no staged IPA too, so the field
    /// shows as a field and not as a blank beside its label.
    static let appsOwnPlaceholder = "App's own"
    /// Version number's placeholder: with the staged IPA's version, when
    /// one is staged.
    static func versionPlaceholder(staged: String?) -> String {
        staged.map { "\(appsOwnPlaceholder) (\($0))" } ?? appsOwnPlaceholder
    }
    static let versionHelp = "Replaces the app's own version number in every build, App Store updates "
        + "included. Leave empty to keep it."
    static let minimumIOSLabel = "Minimum iOS"
    /// Minimum iOS's (or tvOS's) placeholder.
    static let minimumOSPlaceholder = appsOwnPlaceholder
    /// Minimum iOS's tooltip on LiveContainer, which doesn't use it.
    static let minimumIOSLock = "LiveContainer doesn't check an app's minimum iOS, so this has no effect there."
    /// The field's label by platform: an Apple TV app's minimum is tvOS's (2.6).
    static func minimumOSLabel(_ platform: AppPlatform) -> String {
        platform == .tvos ? "Minimum tvOS" : minimumIOSLabel
    }
    /// The field's tooltip where it applies.
    static func minimumOSHelp(_ platform: AppPlatform) -> String {
        "Lets \(platform == .tvos ? "tvOS" : "iOS") install the app on an older version."
    }
    /// The warning under the field where it applies (D§6.4, a D§11 warning).
    static func minimumOSWarning(_ platform: AppPlatform) -> String {
        let os = platform == .tvos ? "tvOS" : "iOS"
        return "The app may crash on older \(os) if it uses newer features."
    }
    static let iconLabel = "Icon"
    static let iconHelp = "A square PNG or JPEG, at least 180 by 180 pixels. Graft keeps its own copy."
    static let chooseIcon = "Choose…"
    static let removeIcon = "Remove"
    static let removeWatchLabel = "Remove the Apple Watch app"
    /// The switch's tooltip and tag while Keep bundle ID is off.
    static let removeWatchLock = "A new bundle ID always removes the Apple Watch app."
    static let removeWatchTag = "always on with a new bundle ID"
    static let documentsLabel = "Show its Documents in Files"
    static let documentsHelp = "Shows the app's Documents folder in the Files app. The folder appears "
        + "there once the app saves a file in it."
    /// The switch's tooltip and tag on LiveContainer.
    static let documentsLock = "In LiveContainer, iOS uses LiveContainer's own Files setting, which is already on."
    static let documentsTag = "already on in LiveContainer"
    static let thinLabel = "Keep only arm64 code"
    static let thinHelp = "Leaves out code for other processors, so the IPA is smaller."
    static let stripExtensionsLabel = "Strip extensions"
    static let stripExtensionsHelp = "Leave out the app's extensions, such as its widgets and share "
        + "options. Use when the app won't install or open with them."
    static let stripSupportedDevicesLabel = "Strip supported devices"
    static let stripSupportedDevicesHelp = "Remove the app's supported-devices list, so iOS doesn't refuse "
        + "it on unlisted devices."
    static func compressionLabel(_ level: Int) -> String { "Compression level: \(level)" }
    static let compressionHelp = "How much the IPA is compressed: 0 is the fastest to build and the "
        + "largest, 9 the smallest and the slowest."
    static let infoPlistLabel = "Info.plist keys"
    static let infoPlistHelp = "Added to the app's Info.plist on every build."
    /// Under Info.plist keys, always (a D§11 warning).
    static let infoPlistWarning = "Graft adds keys; it can't remove them."
    static let addKey = "Add key"
    static let otherKey = "Other key…"
    static let modificationsHeader = "Modifications"
    static let exportHeader = "Export options"
    static let exportHelp = "Used only by Export IPA…."
    static let fakesignLabel = "Fakesign (for TrollStore)"
    static let entitlementsLabel = "Entitlements"
    static let addEntitlement = "Add entitlement"
    /// Under Export options for a Sideload app (a D§11 warning).
    static let sideloadEntitlements = "Sideload builds get only the entitlements your provisioning profile "
        + "grants. Turn them on for this app's App ID at developer.apple.com; a wildcard App ID can't have any."
    static let versionProblem = "A version is one to three whole numbers with periods between, such as 99.0."
    static let minimumIOSProblem = "Minimum iOS is a version from 9 to 40, such as 15.0."
}

/// One row of a key list: Edit App's Info.plist keys, or Export IPA…'s
/// entitlements.
struct PlistEntry: Identifiable, Hashable {
    let id: UUID
    var key: String
    var kind: PlistKind
    var bool: Bool = true
    /// A number, text, or a comma-separated list, as typed.
    var text: String = ""
    /// A `.fixed` row's value, kept as it came.
    var fixed: PlistValue?

    init(key: String = "", kind: PlistKind = .boolean, id: UUID = UUID()) {
        self.id = id
        self.key = key
        self.kind = kind
    }

    init(key: String, value: PlistValue, id: UUID = UUID()) {
        self.init(key: key, kind: .fixed, id: id)
        switch value {
        case let .bool(v): kind = .boolean; bool = v
        case let .integer(v): kind = .number; text = String(v)
        case let .text(v): kind = .text; text = v
        case let .list(items) where !items.isEmpty && items.allSatisfy(Self.isInteger):
            kind = .numberList; text = value.shown
        case let .list(items) where !items.isEmpty && items.allSatisfy(Self.fitsTheField):
            kind = .textList; text = value.shown
        default: fixed = value
        }
    }

    private static func isInteger(_ v: PlistValue) -> Bool { if case .integer = v { return true }; return false }

    /// Text a comma-separated field gives back as it came: not empty, no
    /// comma, no space at either end, no line break (reviewer N4). Any other
    /// list is shown read-only, so a save can't split or trim its items.
    private static func fitsTheField(_ v: PlistValue) -> Bool {
        guard case let .text(item) = v else { return false }
        return !item.isEmpty && !item.contains(",") && item.rangeOfCharacter(from: .newlines) == nil
            && item == item.trimmingCharacters(in: .whitespaces)
    }

    /// What the row would send, or nil when it has nothing to send (empty, or
    /// not a number).
    var value: PlistValue? {
        switch kind {
        case .boolean: return .bool(bool)
        case .number: return Int(text.trimmingCharacters(in: .whitespaces)).map(PlistValue.integer)
        case .text: return text.isEmpty ? nil : .text(text)
        case .numberList:
            let parts = Self.items(text)
            let numbers = parts.compactMap { Int($0) }
            return parts.isEmpty || numbers.count != parts.count ? nil : .list(numbers.map(PlistValue.integer))
        case .textList:
            let parts = Self.items(text)
            return parts.isEmpty ? nil : .list(parts.map(PlistValue.text))
        case .fixed: return fixed
        }
    }

    static func items(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The row with `newKey` typed into it. In an Info.plist list a key Edit
    /// App knows takes its type: the type picker goes for a known key, so a
    /// row started with "Other key…" would otherwise keep a type the key
    /// can't hold and no way to change it (reviewer S4). A value from
    /// config.yaml (`.fixed`) stays as it came.
    mutating func setKey(_ newKey: String, refusing: Bool) {
        key = newKey
        if refusing, kind != .fixed, let known = AdvancedOptions.knownKeys[newKey] { kind = known.kind }
    }

    /// The row without its identity, for comparing lists.
    var content: [String] { [key, kind.rawValue, value?.json ?? "-"] }
}

/// The rows of one key list, equal when they would send the same thing.
struct PlistList: Equatable {
    var rows: [PlistEntry]

    init(rows: [PlistEntry]) { self.rows = rows }

    init(_ mapping: [String: PlistValue] = [:]) {
        rows = mapping.keys.sorted().map { PlistEntry(key: $0, value: mapping[$0]!) }
    }

    /// What the CLI is sent, or nil while a row has no value or a key is
    /// listed twice (Save waits: `AppOptionsDraft.problem`).
    var mapping: [String: PlistValue]? {
        var out: [String: PlistValue] = [:]
        for row in rows {
            guard let value = row.value, out[row.key] == nil else { return nil }
            out[row.key] = value
        }
        return out
    }

    static func == (a: PlistList, b: PlistList) -> Bool {
        if let x = a.mapping, let y = b.mapping { return x == y }
        return a.rows.map(\.content) == b.rows.map(\.content)
    }
}

extension AdvancedOptions {
    static let keyEmpty = "A key can't be empty."
    static let keySpaces = "A key can't start or end with a space, or hold a control character."
    static let keyTooLong = "A key can be at most 128 characters."
    static let listedTwice = "This key is listed twice."
    static let needsValue = "This key needs a value."
    static let wholeNumbersOnly = "Whole numbers only."
    static let controlInValue = "Text here can hold a tab or a new line, but no other control character."
    static let keyInsideValue = "A key inside this value is empty, too long, starts or ends with a space, "
        + "or holds a control character."
    /// The CLI's `app_options.MAX_KEYS` and `MAX_BYTES`.
    static let maxKeys = 32
    static let maxBytes = 16 * 1024
    static let tooManyKeys = "Graft takes at most 32 Info.plist keys."
    static let tooLarge = "Together these are larger than 16 KB."
    static let keyLabel = "Key"
    static let typeLabel = "Type"
    static let valueLabel = "Value"
    static func removeLabel(_ key: String) -> String { key.isEmpty ? "Remove this key" : "Remove \(key)" }

    /// The CLI's `check_key`: empty, a space at either end, a control
    /// character (C0 or DEL), or more than 128 characters (code points, as
    /// Python counts them).
    private static func keyProblem(_ key: String) -> String? {
        if key.isEmpty { return keyEmpty }
        if key != key.trimmingCharacters(in: .whitespacesAndNewlines)
            || key.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return keySpaces }
        if key.unicodeScalars.count > 128 { return keyTooLong }
        return nil
    }

    /// The CLI's `plist_value`, for what's inside a row's value (reviewer
    /// S1): text holds a tab or a line feed and no other C0 control, a
    /// carriage return included (plistlib can't write the others, and a CR
    /// comes back as a line feed); a key inside a dictionary is checked as a
    /// key is.
    private static func valueProblem(_ value: PlistValue) -> String? {
        switch value {
        case let .text(text):
            let refused = text.unicodeScalars.contains { $0.value < 0x20 && $0.value != 0x09 && $0.value != 0x0A }
            return refused ? controlInValue : nil
        case let .list(items):
            return items.lazy.compactMap(valueProblem).first
        case let .dictionary(map):
            for key in map.keys.sorted() {
                if keyProblem(key) != nil { return keyInsideValue }
                if let problem = valueProblem(map[key]!) { return problem }
            }
            return nil
        case .bool, .integer, .real:
            return nil
        }
    }

    /// What's wrong with a row, as the CLI would refuse it, or nil.
    /// `refusing`: Info.plist's rules (refused keys, known keys' types, no
    /// empty value); off for entitlements.
    static func problem(of row: PlistEntry, in list: PlistList, refusing: Bool) -> String? {
        let key = row.key
        if let problem = keyProblem(key) { return problem }
        if refusing, let reason = reservedReason(key) { return reason }
        if list.rows.filter({ $0.key == key }).count > 1 { return listedTwice }
        guard let value = row.value else {
            // Something typed in a number field that isn't a whole number
            // (1.5, or 1,5 in a decimal-comma locale) says so.
            let typed = !row.text.trimmingCharacters(in: .whitespaces).isEmpty
            return typed && (row.kind == .number || row.kind == .numberList) ? wholeNumbersOnly : needsValue
        }
        if refusing, value == .list([]) || value == .dictionary([:]) { return needsValue }
        if let problem = valueProblem(value) { return problem }
        if refusing, let known = knownKeys[key] {
            if row.kind != known.kind { return "\(key) takes \(known.kind.takes)." }
            if let allowed = known.allowed, case let .list(items) = value, !items.allSatisfy(allowed.contains) {
                return "\(key) takes only \(allowed.map(\.shown).joined(separator: ", "))."
            }
        }
        return nil
    }

    /// What's wrong with a whole list, as the CLI would refuse it, or nil
    /// (reviewer S5): more than 32 Info.plist keys, or more than 16 KB of
    /// JSON for either list. Only once every row has a value.
    static func problem(of list: PlistList, refusing: Bool) -> String? {
        if refusing, list.rows.count > maxKeys { return tooManyKeys }
        if let mapping = list.mapping, cliSize(mapping) > maxBytes { return tooLarge }
        return nil
    }

    /// The length of `mapping` as the CLI measures it:
    /// `len(json.dumps(mapping, separators=(",", ":")))`, whose ASCII-only
    /// output spells each control character and each non-ASCII one as an
    /// escape (`é` is six characters, an emoji's surrogate pair twelve).
    static func cliSize(_ mapping: [String: PlistValue]) -> Int {
        func text(_ s: String) -> Int {
            2 + s.unicodeScalars.reduce(0) { total, scalar in
                switch scalar.value {
                case 0x22, 0x5C, 0x08, 0x09, 0x0A, 0x0C, 0x0D: return total + 2
                case 0x20...0x7E: return total + 1
                case 0x10000...: return total + 12
                default: return total + 6
                }
            }
        }
        func size(_ value: PlistValue) -> Int {
            switch value {
            case let .bool(v): return v ? 4 : 5
            case let .integer(v): return String(v).count
            case let .real(v): return "\(v)".count
            case let .text(s): return text(s)
            case let .list(items): return 2 + items.map(size).reduce(0, +) + max(items.count - 1, 0)
            case let .dictionary(map):
                return 2 + map.map { text($0.key) + 1 + size($0.value) }.reduce(0, +) + max(map.count - 1, 0)
            }
        }
        return size(.dictionary(mapping))
    }

    /// A menu entry's keys, each as a new row unless the list has it already.
    static func rows(adding label: String, to list: PlistList) -> [PlistEntry] {
        let entry = addMenu.first { $0.label == label }
        return (entry?.adds ?? []).filter { added in !list.rows.contains { $0.key == added.key } }
            .map { PlistEntry(key: $0.key, value: $0.value) }
    }

    /// What VoiceOver reads for a row: key, value, note (spec §11).
    static func spoken(_ row: PlistEntry, status: String?) -> String {
        [row.key, row.value?.shown ?? "no value", status].compactMap { $0 }.joined(separator: ", ")
    }

    /// A checkbox's name for one of a known list's choices.
    static func choiceLabel(_ choice: PlistValue) -> String {
        switch choice {
        case .integer(1): return "iPhone"
        case .integer(2): return "iPad"
        case .text("UIInterfaceOrientationPortrait"): return "Portrait"
        case .text("UIInterfaceOrientationPortraitUpsideDown"): return "Upside down"
        case .text("UIInterfaceOrientationLandscapeLeft"): return "Landscape left"
        case .text("UIInterfaceOrientationLandscapeRight"): return "Landscape right"
        default: return choice.shown
        }
    }

    /// `text` with `choice` on or off, in the order `allowed` lists them.
    static func toggling(_ choice: PlistValue, on: Bool, in text: String, allowed: [PlistValue]) -> String {
        var chosen = Set(PlistEntry.items(text))
        if on { chosen.insert(choice.shown) } else { chosen.remove(choice.shown) }
        return allowed.map(\.shown).filter(chosen.contains).joined(separator: ", ")
    }

    static func fixedLabel(_ value: PlistValue?) -> String {
        switch value {
        case .dictionary?: return "Dictionary (edit in config.yaml)"
        case .real?: return "Real number (edit in config.yaml)"
        default: return "List (edit in config.yaml)"
        }
    }

    /// The CLI's `check_app_version`.
    static func isVersion(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespaces)
            .range(of: #"^[0-9]{1,9}(\.[0-9]{1,9}){0,2}$"#, options: .regularExpression) != nil
    }

    /// The CLI's `check_minimum_ios`.
    static func isMinimumIOS(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.range(of: #"^[0-9]{1,2}(\.[0-9]{1,2}){0,2}$"#, options: .regularExpression) != nil,
              let major = Int(trimmed.split(separator: ".")[0]) else { return false }
        return (9...40).contains(major)
    }
}
