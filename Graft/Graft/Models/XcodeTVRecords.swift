import Foundation

// A free Apple ID on an Apple TV, through the person's own Xcode (spec §5):
// `--xcode-tv-status`'s answer, decoded, and every word the app says about it.

/// What a checklist row's action does: open Xcode's page in the Mac App
/// Store, open Xcode, choose among Xcode's free teams, or open Add Apple TV.
/// Nothing here does the step for the person.
enum XcodeTVAction: String, Hashable {
    case getXcode = "get-xcode"
    case openXcode = "open-xcode"
    case chooseTeam = "choose-team"
    case addAppleTV = "add-apple-tv"
}

/// One of the six setup rows, in the order they can be done (`xcode`,
/// `first-launch`, `apple-id`, `tv-in-graft`, `tv-in-xcode`,
/// `tvos-supported`). `label` and `fix` are the CLI's words, shown as sent.
struct XcodeTVRow: Decodable, Hashable, Identifiable {
    let key: String
    let ok: Bool
    /// Not checked yet, because a row above it can't pass (the CLI's
    /// `waiting`): never ok, it still says what to do (`fix`), and has no
    /// action. False from a CLI that doesn't say.
    let waits: Bool
    let label: String
    /// What to do, when the row isn't ok; nil when it is.
    let fix: String?
    /// Nil for none, and for one this copy doesn't know.
    let action: XcodeTVAction?

    var id: String { key }

    /// The Apple TV paired in Graft, before Xcode's pairing: Graft checks
    /// Xcode's pairing for this TV.
    static let tvInGraft = "tv-in-graft"
    /// A free Apple ID in Xcode: once it passes, it names the team Graft
    /// uses (`XcodeTVText.usesTeam`).
    static let appleID = "apple-id"
    /// The Apple TV paired in Xcode, which makes the free profile over its
    /// own pairing.
    static let tvInXcode = "tv-in-xcode"

    /// The rows about this Mac's Xcode and its Apple ID, the same in every
    /// TV's answer (`XcodeTVStore.accountReadiness`).
    static let accountKeys = ["xcode", "first-launch", appleID]
    /// The rows about one Apple TV, which another TV's answer says nothing
    /// about.
    static let tvKeys = [tvInGraft, tvInXcode, "tvos-supported"]

    /// The `tv-in-graft` row asking for a Default Apple TV (several are
    /// paired, none is the default): to do, with a step and no action, since
    /// Settings' Default Apple TV picker is how.
    var asksForDefaultTV: Bool {
        key == Self.tvInGraft && !ok && fix != nil && action == nil
    }

    /// The `tv-in-xcode` row saying Xcode's device list couldn't be read
    /// (devicectl timed out or failed): to do, with a step that says to try
    /// again and no action. The checklist puts Try again on it.
    var asksToTryAgain: Bool {
        key == Self.tvInXcode && !ok && !waits && fix != nil && action == nil
    }

    init(key: String, ok: Bool, waits: Bool, label: String, fix: String?, action: XcodeTVAction?) {
        self.key = key
        self.ok = ok
        self.waits = waits
        self.label = label
        self.fix = fix
        self.action = action
    }

    enum CodingKeys: String, CodingKey {
        case key, ok, label, fix, action
        case waits = "waiting"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        ok = try c.decode(Bool.self, forKey: .ok)
        waits = ((try? c.decodeIfPresent(Bool.self, forKey: .waits)) ?? nil) ?? false
        label = try c.decode(String.self, forKey: .label)
        fix = (try? c.decodeIfPresent(String.self, forKey: .fix)) ?? nil
        action = ((try? c.decodeIfPresent(String.self, forKey: .action)) ?? nil).flatMap(XcodeTVAction.init(rawValue:))
    }
}

/// Where a free Apple ID's Xcode setup stands, for an Apple TV control's
/// gate (`PaidOnly.appleTV`): ready (every row ok, the team saved);
/// checking (no answer yet, and none failed), which waits and says so
/// rather than send the person to finish a setup that may be done; or not
/// ready, which says how.
enum XcodeTVReadiness: Equatable {
    case ready
    case checking
    case needsSetup
}

/// `--xcode-tv-status`'s answer: whether every row is ok, the Xcode it
/// found, the free team in use and Xcode's free teams (team IDs only), the
/// rows in order, whether that team is the one behind the person's
/// LiveContainer, and whether config.yaml has it saved.
struct XcodeTVStatus: Decodable, Hashable {
    let ready: Bool
    let xcodePath: String?
    let xcodeVersion: String?
    let teamID: String?
    let freeTeams: [String]
    let rows: [XcodeTVRow]
    let sameAppleID: Bool
    /// config.yaml's `xcode_tv.team_id` is `teamID`. Builds go by the saved
    /// team; Xcode's one free team stands in unsaved (R25). False from a CLI
    /// that doesn't say.
    let teamSaved: Bool

    enum CodingKeys: String, CodingKey {
        case ready, xcode, rows
        case teamID = "team_id"
        case freeTeams = "free_teams"
        case sameAppleID = "same_apple_id"
        case teamSaved = "team_saved"
    }

    private struct Xcode: Decodable {
        let path: String?
        let version: String?
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ready = try c.decode(Bool.self, forKey: .ready)
        rows = try c.decode([XcodeTVRow].self, forKey: .rows)
        let xcode = (try? c.decodeIfPresent(Xcode.self, forKey: .xcode)) ?? nil
        xcodePath = xcode?.path
        xcodeVersion = xcode?.version
        teamID = (try? c.decodeIfPresent(String.self, forKey: .teamID)) ?? nil
        freeTeams = ((try? c.decodeIfPresent([String].self, forKey: .freeTeams)) ?? nil) ?? []
        sameAppleID = ((try? c.decodeIfPresent(Bool.self, forKey: .sameAppleID)) ?? nil) ?? false
        teamSaved = ((try? c.decodeIfPresent(Bool.self, forKey: .teamSaved)) ?? nil) ?? false
    }

    /// The team IDs a row asks the person to choose among (`choose-team`):
    /// Xcode's free teams, by ID alone. Empty when nothing asks.
    var teamChoices: [String] {
        rows.contains { !$0.ok && $0.action == .chooseTeam } ? freeTeams : []
    }
}

/// Every word the app says about the Xcode route, in one place for the views
/// and their tests.
enum XcodeTVText {
    /// The row's name in Settings › Apple TV and on the Apple TV page.
    static let title = "Free Apple ID through Xcode"
    static let ready = "Ready"
    static let needsSetup = "Needs setup"

    static func state(ready: Bool) -> String { ready ? Self.ready : needsSetup }

    /// Beside a check that failed with no answer, and on the row whose
    /// device list couldn't be read: checks again at once.
    static let tryAgain = "Try again"

    /// Under the row when Xcode's team is the one behind the person's
    /// LiveContainer (spec §5.7a). A warning, never a block.
    static let sameAppleID = "This Apple ID also signs LiveContainer. A separate free Apple ID in Xcode keeps "
        + "them from replacing each other's certificates."

    /// Xcode's page in the Mac App Store, for `get-xcode`.
    static let appStorePage = URL(string: "macappstore://apps.apple.com/app/id497799835")!

    /// A row's link, named for what it opens, or nil for none: choosing a
    /// team is the picker on its row, and Add Apple TV… is the button of the
    /// page the row is on (`XcodeTVChecklistView`).
    static func linkLabel(_ action: XcodeTVAction) -> String? {
        switch action {
        case .getXcode: return "Open App Store"
        case .openXcode: return "Open Xcode"
        case .chooseTeam, .addAppleTV: return nil
        }
    }

    /// The button beside `PaidOnly.xcodeTVSetup(for:)`: that Apple TV's page,
    /// where its checklist is.
    static func openTVPage(_ name: String) -> String { "Open \(name)'s page" }

    /// The `tv-in-graft` row's step inside Add Apple TV, in place of the
    /// CLI's, which sends the person to the sheet they're in: the sheet's own
    /// pairing, under the checklist.
    static let pairBelow = "Pair it below."

    /// A waiting row's empty circle, for VoiceOver.
    static let waitingMark = "Waiting for a row above"

    /// Under the free Apple ID row once it passes: the team Graft uses, by
    /// its team ID alone. No name or email address is read or shown.
    static func usesTeam(_ teamID: String) -> String { "Uses the free team \(teamID)." }

    /// What the team picker is, for VoiceOver.
    static let teamPickerLabel = "Free Apple ID team"

    /// The offer when an Apple TV app's extensions need more of the week's
    /// App IDs than are left (`build-end`'s `next_step`
    /// `extensions-over-limit`). Its message is the CLI's `error`, as sent.
    static let extensionsOfferTitle = "Install without its extensions?"
    static let installWithoutExtensions = "Install without extensions"
    static let cancel = "Cancel"

    /// Under an update that stopped there: the offer is on the app's page,
    /// not in the update.
    static let updateExtensionsLine = "Build & Install on the app's page can install it without its extensions."
}
