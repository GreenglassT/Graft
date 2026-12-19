import SwiftUI
import UniformTypeIdentifiers

struct AddAppSheet: View {
    @ObservedObject var store: ConfigStore
    /// `ContentView`'s, the store the app pane stages its drops through: a
    /// manual add's IPA is staged there too (`add`).
    @ObservedObject var appStore: AppStoreStore
    /// Called with the new app's YAML slug right before the sheet dismisses,
    /// so the caller can select the new row in the sidebar — the pane where
    /// an IPA chosen here finishes staging.
    var onAdded: ((String) -> Void)? = nil
    /// What a staged dump already told the device pane, if this sheet was
    /// opened from a row that had one. nil is the ordinary "+ Add App"
    /// button's case; a present value came from `.addable`/`.dumpable` or the
    /// decrypt card. Wiring that button is Task 9 — this only says what the
    /// sheet shows once it has one.
    var prefill: Prefill? = nil
    /// Where the mode picker starts for an unprefilled sheet: this, when
    /// given, else `openingMode`'s choice. A prefilled sheet always opens Manual.
    var initialMode: Mode? = nil
    /// A read's outcome to open with, as if a file had just been read: nil,
    /// except for tests and the wiki's renders, which show a read file, a
    /// refusal, or an older CLI's fallback to Manual without a CLI (`apply`).
    var initialOutcome: FromIPA.Outcome? = nil
    /// A file to read as if just dropped: nil, except for tests, which drive
    /// the sheet's own read through it (`take`) and its stop on close.
    var initialFile: URL? = nil
    /// A free Apple ID's Apple TV through Xcode (spec §5.1): an Apple TV
    /// app's IPA adds once its setup is ready. Nil, in a test of something
    /// else, says nothing about it, as before.
    @ObservedOptionalObject var xcodeTV: XcodeTVStore? = nil
    /// Open Apple TV settings, beside the line saying Xcode's setup isn't
    /// finished: the sheet closes, and the window shows Settings › Apple TV.
    /// Nil offers no button.
    var onOpenAppleTVSettings: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    /// Whether a get could run here at all (`MacSupport`).
    @Environment(\.macSupport) private var mac

    enum Mode: String, CaseIterable, Identifiable {
        case search = "Search"
        case fromIPA = "From IPA"
        case url = "From URL"
        case manual = "Manual"
        var id: String { rawValue }
    }

    /// Everything an add from the device pane already knows, so nothing is
    /// retyped.
    ///
    /// The copy lives here rather than in the body for the reason
    /// `DeviceAppsSection.statusLine(of:in:)` does: these are the sentences
    /// the user reads before deciding, and they belong somewhere a test can
    /// read them too.
    struct Prefill: Equatable, Identifiable {
        let staged: StagedIPARecord
        /// What the phone has installed, when a device listing is behind this.
        /// nil from the decrypt card after a frontmost dump — there is no
        /// listing there, so there is nothing to compare and nothing is said.
        let installedVersion: String?
        /// The phone's own name for this app, when a device listing is behind
        /// this add — `DeviceAppRecord.name`, straight off `--device-apps`,
        /// never `ipa_inspect.py`'s `"Unknown"` fallback the way
        /// `staged.displayName` can be (that comes from the *IPA's* plist,
        /// which a hand-copied or oddly-packaged file can genuinely lack).
        /// nil for the same reason `installedVersion` is nil from the decrypt
        /// card: that route stages what a frontmost dump just found on the
        /// phone, with no listing behind it to have a name from at all.
        ///
        /// Preferred over `staged.displayName` in `.onAppear` below rather
        /// than left for the field to start blank on a real name, on the
        /// same reasoning `installedVersion` already applies to a version
        /// disagreement: this app is genuinely on the phone, so its own name
        /// is worth prefilling even when the dump's own plist has nothing to
        /// say.
        ///
        /// Defaulted to `nil`, unlike `installedVersion` above — deliberately
        /// the one field on this type that is. Every one of this file's own
        /// fixtures, and every other test's, already builds a `Prefill`
        /// without an opinion on the phone's app name; a bare
        /// `let installedName: String?` would have forced `installedName:
        /// nil` onto ~30 call sites testing `stagedLine`/`versionLine`/click
        /// behavior that have nothing to do with this field, for the same
        /// answer they would have gotten anyway. `installedVersion` earns
        /// its own required-ness by feeding `versionLine`, a sentence most
        /// of those same fixtures *do* mean to pin one way or the other; this
        /// field only ever changes what one `.onAppear` assignment prefers,
        /// and both of this type's two real construction sites
        /// (`DeviceDetailView.swift`) pass it explicitly regardless of the
        /// default, each with its own comment on why.
        ///
        /// `var`, not `let` like every other field here: Swift's synthesized
        /// memberwise initializer drops a `let` that carries a default value
        /// from its parameter list entirely (there being no way to reassign
        /// a `let` after the fact, the compiler treats the default as the
        /// whole story) — which is *not* "an optional parameter", it is no
        /// parameter at all, and both of `DeviceDetailView.swift`'s call
        /// sites that pass `installedName:` explicitly failed to compile
        /// under `let`. `var` is what actually gets the default-valued,
        /// still-overridable parameter every other field on this type gets
        /// for free from being required.
        var installedName: String? = nil

        /// `Identifiable` because `.sheet(item:)` — the API the pane
        /// presents this through — requires its item type to be. `id` is
        /// `staged.path`, which stays fixed across a restage of the same
        /// file: SwiftUI would not see two `Prefill`s for the same path as
        /// different items, so nothing here forces a rebuild on a restage —
        /// this is only what `.sheet(item:)` needs to know a `Prefill` is
        /// present at all.
        var id: String { staged.path }

        var bundleId: String { staged.bundleId }
        var displayName: String { staged.displayName }

        /// The YAML key, derived and then *shown*: `add_app` dedups to
        /// `name_2` on collision, and seeing that before it is written is why
        /// this flow is a sheet rather than a one-press action.
        ///
        /// Mirrors `slugify_name` in `config.py` (lowercase, non-`[a-z0-9]`
        /// runs collapsed to one `_`, leading/trailing `_` trimmed) so the
        /// name shown here is the one `add_app` would actually choose absent
        /// a collision — but falls back to the bundle id rather than
        /// `config.py`'s `"app"`: a suggestion of literally "app" would look
        /// like a bug, where the bundle id is still a real, useful key.
        ///
        /// The fallback is itself run through `slugify`. A display name with
        /// no ASCII alphanumerics — "微博", "카카오톡" — is an ordinary app, not
        /// a missing field (`ipa_inspect.py` only falls back to `"Unknown"`
        /// when the plist key itself is absent), and its slug comes out
        /// empty. Showing the raw bundle id in that case — `com.example.social` —
        /// would be a display bug against this property's own promise: the
        /// key is derived and then *shown*, and `_do_add_app_manual`
        /// re-slugifies whatever `--name` it receives, so submitting the
        /// unslugified text would silently write `com_example_social` — not the
        /// string the sheet showed.
        var suggestedName: String {
            let slug = AddAppSheet.slug(displayName)
            return slug.isEmpty ? AddAppSheet.slug(bundleId) : slug
        }

        /// Removed bundle paths marked `"essential"`, by basename and sorted
        /// — the one list `stagedLine` and the hover text in `stagedInfo`
        /// both draw from, so the two can never name a different set.
        ///
        /// Joined against `stripped` rather than read straight off
        /// `importance`: the two agree today only because `cli.py:3731`
        /// builds `importance` over the same removed set, and `StrippedNote`'s
        /// own docstring describes the reader as joining `importance` against
        /// `removed`. Filtering `stripped` instead of trusting `importance`
        /// alone means a hand-edited sidecar can't make this sheet name an
        /// extension that was never actually removed.
        private var essentialNames: [String] {
            staged.stripped
                .filter { staged.importance[$0] == "essential" }
                .map { ($0 as NSString).lastPathComponent }
                .sorted()
        }

        /// What is already in the cache, and what it cost to get there.
        ///
        /// Precedence, in order — each one wins outright over the ones below
        /// it, not additively:
        ///  1. Nothing stripped: the plain "will use this" line.
        ///  2. Any `"essential"` entry in `importance`: forcing past the
        ///     refusal that protects an extension that may be *essential* to this app
        ///     is a different thing to have done than losing one no tool
        ///     could reach, so it is named rather than folded into the plain
        ///     count — but naming it does not drop the count. A dump that
        ///     lost 5 extensions, one of them essential, says both facts:
        ///     `Staged, minus 5 app extensions no tool could decrypt —
        ///     including one that may be essential to this app: Tunnel.appex.` When
        ///     the total is exactly 1 the two counts are the same number, so
        ///     that longer form would read as "minus 1 … including one …";
        ///     the single-extension case collapses to the shorter sentence
        ///     instead, which says everything the longer one would. Either
        ///     way this preempts the `lost` sentence below even when `lost`
        ///     is also present, because "the VPN will not work" undersells a
        ///     choice the user made on purpose.
        ///  3. `lost` non-empty (recorded and something was named).
        ///  4. Otherwise: the neutral count, which is also what an
        ///     *unrecorded* `lost` (nil) renders as — see `StagedIPARecord.
        ///     lost`'s doc. Only a recorded, empty `lost` may ever license
        ///     "nothing important was lost", and that is not a sentence this
        ///     ever prints; the neutral count is the honest ceiling.
        ///
        /// Naming here is partial, not exhaustive: branch 2 names only the
        /// essential subset, and branch 3 names capabilities — "Siri and
        /// Shortcuts" — which are not filenames at all. `strippedFilenamesFor
        /// Hover` is what covers the rest; see its own doc for the rule.
        var stagedLine: String {
            guard !staged.stripped.isEmpty else {
                return "Staged: \(staged.filename) — \(Self.sizeString(staged.sizeBytes)). "
                    + "The build will use this."
            }
            let names = essentialNames
            if !names.isEmpty {
                let joined = names.joined(separator: ", ")
                guard staged.stripped.count > 1 else {
                    return "Staged, minus an extension that may be essential to this app: \(joined)."
                }
                let essentialPhrase = names.count == 1 ? "one that may be" : "\(names.count) that may be"
                return "Staged, minus \(staged.stripped.count) app extensions no tool "
                    + "could decrypt — including \(essentialPhrase) essential to this app: \(joined)."
            }
            let plural = staged.stripped.count != 1
            let noun = plural ? "app extensions" : "app extension"
            let count = "Staged, minus \(staged.stripped.count) \(noun) no tool could decrypt"
            // The join mirrors the CLI's own — `' and '.join(lost)` in
            // cli.py's `_warn` about stripped extensions — so the sentence
            // reads identically whether it came from a dump just now or a
            // sidecar read back a week later.
            if let lost = staged.lost, !lost.isEmpty {
                return count + " — \(lost.joined(separator: " and ")) will not work in the "
                    + "built app."
            }
            return count + "."
        }

        /// The filenames `stagedLine` didn't say, for `stagedInfo` to put on
        /// hover.
        ///
        /// The rule is `stripped.count > essentialNames.count` — not "nothing
        /// essential and nothing lost". A first version of this used the
        /// narrower rule and had a hole it opened itself: the mixed branch
        /// above names one of five stripped extensions ("including one that
        /// may be essential to this app: Tunnel.appex"), and the narrower rule read
        /// that as "something was named" and hid all five, the other four
        /// reachable from nowhere. And the `lost` branch names a *capability*
        /// — "Siri and Shortcuts" — never a filename, so it never satisfied
        /// this hover either; `cli.py:3849-3854` prints both units, filenames
        /// and capabilities, in the same warning for the same reason — they
        /// are different facts, and naming one is not naming the other. Only
        /// the two fully-covered branches — nothing stripped, and every
        /// stripped path individually named as essential — end up with
        /// nothing left to show.
        var strippedFilenamesForHover: String? {
            guard staged.stripped.count > essentialNames.count else { return nil }
            return staged.stripped
                .map { ($0 as NSString).lastPathComponent }
                .sorted()
                .joined(separator: ", ")
        }

        // `.file`, matching every other size in this app (`IPADropZone`,
        // further below in this same sheet, plus `DeviceStatStrip`,
        // `TweaksView`, `RepoStore`, `AttachTweaksSheet`,
        // `BuildEvent.RetentionSweep`) — the 1000-based units Apple quotes
        // storage in, not the 1024-based ones a plain byte-count division
        // would give.
        private static func sizeString(_ bytes: Int) -> String {
            fileSize(bytes)
        }

        /// Said, not resolved. Adding an app whose dump is older than what the
        /// phone runs is still correct — the build uses what is staged — so
        /// this states the fact and offers nothing.
        var versionLine: String? {
            guard let installedVersion, installedVersion != staged.version else { return nil }
            return "This device runs \(installedVersion); the staged dump is \(staged.version)."
        }

        /// What `.onAppear` below prefills Name (`manualNames`) with — pulled
        /// out as its own pure property, the same treatment `suggestedName`
        /// and `stagedLine` already get, so the guard this exists for
        /// (Finding 4) is something a test can call directly rather than
        /// only observe through a rendered `TextField`.
        ///
        /// `installedName` wins outright when there is one: it comes from
        /// the phone's own listing and is never `ipa_inspect.py`'s
        /// `"Unknown"` sentinel, where `displayName` — the IPA's own plist —
        /// can genuinely be. Only when there is no phone-sourced name at all
        /// does this fall back to `displayName`, and only past the same
        /// `"Unknown"` check `title` above already applies: submitting that
        /// sentinel as `--display-name` is what silently renamed the built
        /// app "Unknown" on the home screen before this fix, and an empty
        /// string here just leaves the field for the user to fill in
        /// themselves, same as an app the sheet was never prefilled for.
        var prefilledDisplayName: String {
            installedName ?? (displayName == "Unknown" ? "" : displayName)
        }
    }

    @State private var mode: Mode
    /// Each form's delivery picker, nil until it's touched: until then it
    /// shows `seededDelivery`, which follows the account as soon as `--list`
    /// says which it is.
    @State private var urlDelivery: DeliveryMode?
    @State private var appStoreURL: String = ""
    @State private var manualNames = NameFields()
    @State private var manualBundleId: String = ""
    @State private var manualDelivery: DeliveryMode?
    @State private var searchTerm: String = ""
    @State private var picked: AppStoreSearchPick?
    @State private var searchDelivery: DeliveryMode?
    @State private var getAfterAdd: Bool = false
    /// The App Store status didn't answer within `statusTimeout`.
    @State private var statusTimedOut = false
    @State private var stagedIPAURL: URL?
    @State private var stagedIPASize: Int = 0
    @State private var isWorking: Bool = false
    @State private var errorMessage: String?
    @State private var fromIPA: FromIPAState = .empty
    @State private var ipaNames = NameFields()
    @State private var ipaDelivery: DeliveryMode?
    @State private var holdTicked: Bool = true
    @State private var reader = FromIPAReader()
    /// The mode's content's own height, measured in the scrolling middle;
    /// nil until it's laid out once.
    @State private var contentHeight: CGFloat?
    /// The last delivery mode a paid account's add actually used, so the next
    /// one starts where the last one left off; nil until there has been one.
    /// Shared with the unprefilled sheet: it is a fact about this bench (a
    /// jailbroken phone runs LiveContainer; a stock one is sideloaded), not
    /// about which surface asked.
    @AppStorage("lastDeliveryMode") private var lastDelivery: DeliveryMode?

    /// Where the picker starts before any add has gone through: Sideload on a
    /// paid account, as the README, the wiki and the setup screen say (decided
    /// for 2.3.1), and LiveContainer on a free Apple ID, the only
    /// mode it has. Not known yet (no `--list` answer), LiveContainer, which
    /// every account can build.
    static func defaultDelivery(for account: AccountMode?) -> DeliveryMode {
        account == .paid ? .sideload : .livecontainer
    }

    /// What each delivery option's tooltip says.
    static let livecontainerHelp = "Runs inside the LiveContainer app."
    static let sideloadHelp = "Installs as a standalone app. Needs a paid Apple Developer account."
    /// Under a free Apple ID's grayed Delivery row.
    static let freeDeliveryReason = "Sideload needs a paid Apple Developer account."

    /// Add App's one Name field and the command name derived from it.
    ///
    /// Name is what the sidebar shows, so a name typed there is stored as the
    /// app's display name. The command name is the app's key in the config and
    /// what `graft` takes: derived from Name by `slug(_:)`, the slug
    /// `Prefill.suggestedName` uses, until Edit overrides it.
    struct NameFields: Equatable {
        var name = ""
        /// The command name typed under Edit; nil until edited.
        var edited: String? = nil
        /// What a file or a phone's listing said the app is called, with the
        /// command name that goes with it. An unchanged Name keeps it.
        var seed: Seed? = nil

        struct Seed: Equatable {
            let name: String
            let commandName: String
        }

        private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

        /// What Add sends where the config key goes: the edit, else a slug of
        /// Name, else the seed's. Empty (Add stays disabled) with none of them.
        var commandName: String {
            if let edited {
                let typed = edited.trimmingCharacters(in: .whitespacesAndNewlines)
                if !typed.isEmpty { return typed }
            }
            if let seed, trimmedName == seed.name.trimmingCharacters(in: .whitespacesAndNewlines) {
                return seed.commandName
            }
            let slug = AddAppSheet.slug(trimmedName)
            return slug.isEmpty ? (seed?.commandName ?? "") : slug
        }

        /// What Add sends as the display name: Name, or none when it is empty.
        var displayName: String? { trimmedName.isEmpty ? nil : trimmedName }

        static func commandLine(_ commandName: String) -> String { "Command name: \(commandName)" }
    }

    /// The config key a name makes: lowercase, each run of anything but
    /// `[a-z0-9]` one `_`, none at either end. `slugify_name` in `config.py`.
    static func slug(_ text: String) -> String {
        var slug = ""
        var lastWasSeparator = false
        for ch in text.lowercased() {
            if let ascii = ch.asciiValue,
                (0x61...0x7A).contains(ascii) || (0x30...0x39).contains(ascii) {
                slug.append(ch)
                lastWasSeparator = false
            } else if !lastWasSeparator {
                slug.append("_")
                lastWasSeparator = true
            }
        }
        while slug.hasPrefix("_") { slug.removeFirst() }
        while slug.hasSuffix("_") { slug.removeLast() }
        return slug
    }

    /// A manual add's request: the command name where the config key goes and
    /// Name where the display name goes.
    static func manualRequest(
        names: NameFields, bundleId: String, delivery: DeliveryMode, ipa: URL?
    ) -> Request {
        .manual(
            name: names.commandName, bundleId: bundleId.trimmingCharacters(in: .whitespaces),
            displayName: names.displayName, delivery: delivery, ipa: ipa
        )
    }

    /// What an untouched picker shows: the last add's choice, else the
    /// account's default.
    private var seededDelivery: DeliveryMode {
        lastDelivery ?? Self.defaultDelivery(for: store.account)
    }

    /// Search first: finding the app by name needs no URL from a browser.
    static let defaultMode: Mode = .search

    /// Search, where an App Store get can follow the add; From IPA where none
    /// can (an Intel Mac or download, `MacSupport.unavailableLine`), since a
    /// decrypted IPA is the way in there. A mode asked for wins.
    static func openingMode(requested: Mode?, unavailable: String?) -> Mode {
        requested ?? (unavailable == nil ? defaultMode : .fromIPA)
    }

    /// What the sheet opens on: its mode, and what that mode shows for a
    /// file or a read's outcome the sheet is given.
    struct Opening: Equatable {
        var mode: Mode
        var fromIPA: FromIPAState = .empty
        /// The file a CLI too old for `--inspect-ipa` hands to Manual.
        var stagedIPAURL: URL? = nil
        var errorMessage: String? = nil
    }

    /// A prefilled sheet opens on Manual. A file opens on From IPA, reading
    /// it (`take`), and a read's outcome opens as `apply` shows it. Otherwise
    /// `openingMode` decides.
    static func opening(
        prefill: Prefill?, initialMode: Mode?, initialOutcome: FromIPA.Outcome?, initialFile: URL?,
        unavailable: String?
    ) -> Opening {
        if prefill != nil { return Opening(mode: .manual) }
        if let initialFile { return Opening(mode: .fromIPA, fromIPA: .reading(initialFile)) }
        switch initialOutcome {
        case let .show(state)?: return Opening(mode: .fromIPA, fromIPA: state)
        case let .manual(url)?: return Opening(mode: .manual, stagedIPAURL: url)
        case let .failed(message)?: return Opening(mode: .fromIPA, errorMessage: message)
        case nil: return Opening(mode: openingMode(requested: initialMode, unavailable: unavailable))
        }
    }

    /// The sheet's first layout is the form it opens on (`opening`): SwiftUI
    /// sizes a sheet's window from that layout and doesn't resize it for a
    /// change `.onAppear` makes, so a form chosen there would be drawn past
    /// the sheet's edges.
    ///
    /// `macSupport` is the `\.macSupport` the sheet is shown under, for
    /// `openingMode`: an init can't read the environment, so the presenter
    /// passes its own. The default is what the environment holds when
    /// nothing sets it. The rest of the sheet reads the environment's.
    init(
        store: ConfigStore,
        appStore: AppStoreStore,
        macSupport: MacSupport = .appleSilicon,
        onAdded: ((String) -> Void)? = nil,
        prefill: Prefill? = nil,
        initialMode: Mode? = nil,
        initialOutcome: FromIPA.Outcome? = nil,
        initialFile: URL? = nil,
        xcodeTV: XcodeTVStore? = nil,
        onOpenAppleTVSettings: (() -> Void)? = nil
    ) {
        self.store = store
        self.appStore = appStore
        self.onAdded = onAdded
        self.prefill = prefill
        self.initialMode = initialMode
        self.initialOutcome = initialOutcome
        self.initialFile = initialFile
        self._xcodeTV = ObservedOptionalObject(wrappedValue: xcodeTV)
        self.onOpenAppleTVSettings = onOpenAppleTVSettings
        let opening = Self.opening(
            prefill: prefill, initialMode: initialMode, initialOutcome: initialOutcome,
            initialFile: initialFile, unavailable: macSupport.unavailableLine
        )
        _mode = State(initialValue: opening.mode)
        _fromIPA = State(initialValue: opening.fromIPA)
        _stagedIPAURL = State(initialValue: opening.stagedIPAURL)
        _errorMessage = State(initialValue: opening.errorMessage)
    }

    /// The delivery an add actually sends, for both add paths: on a free
    /// Apple ID always LiveContainer, whatever the picker or `lastDeliveryMode`
    /// holds, because the CLI refuses `--delivery sideload` there; otherwise
    /// what was chosen.
    ///
    /// Applied when the picker is drawn *and* when the add is sent, not only
    /// to seed the picker. A `lastDeliveryMode` of sideload remembered from a
    /// paid account outlives a switch to a free one, and seeding alone would
    /// send it from a sheet opened before the first `--list` had said which
    /// account this is.
    static func delivery(chosen: DeliveryMode, account: AccountMode?) -> DeliveryMode {
        account.isFree ? .livecontainer : chosen
    }

    /// The most the whole sheet may take, so it fits Graft's window at its
    /// smallest, `Metrics.windowMinHeight` (560 pt), and so at the 612 a new
    /// user's opens at: a sheet starts under the window's toolbar, 52 to 66
    /// points down (measured), and 14 points are left under it, as under
    /// Remove Graft's Data. 480 pt.
    static let sheetRoom: CGFloat = Metrics.windowMinHeight - 66 - 14

    /// What the sheet takes around its scrolling middle: the title and the
    /// tabs with their padding, the divider under them and the footer, 152 pt
    /// (measured).
    static let aroundMiddle: CGFloat = 152

    /// What an error banner above the footer may take: its words are four
    /// lines at most (`ErrorBanner`).
    static let bannerRoom: CGFloat = 100

    /// The scrolling middle's tallest: the sheet's room less what's around
    /// the middle, 328 pt, and less the banner's room while one shows, 228.
    static func middleMaxHeight(withBanner: Bool) -> CGFloat {
        sheetRoom - aroundMiddle - (withBanner ? bannerRoom : 0)
    }

    var body: some View {
        // Sized to its content, up to a point: the mode's content scrolls
        // past `middleMaxHeight`, so the title and the footer stay in the
        // window. A fixed height clipped multi-line error banners (e.g. an
        // ITunesError with a `hint:` second line) in URL mode.
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().background(Palette.line)
            // Each mode's content as one view, measured, in the middle.
            ScrollView {
                content
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: AddAppContentHeight.self, value: geometry.size.height)
                    })
            }
            .frame(height: min(contentHeight ?? .infinity, Self.middleMaxHeight(withBanner: errorMessage != nil)))
            .onPreferenceChange(AddAppContentHeight.self) { contentHeight = $0 }
            if let errorMessage {
                ErrorBanner(
                    message: errorMessage,
                    fit: .fullBleed(gutter: 20),
                    onDismiss: { self.errorMessage = nil }
                )
            }
            footer
        }
        .frame(width: 480)
        .background(Palette.bg)
        // A drop anywhere on the sheet goes to From IPA, on any tab. Not on a
        // prefilled sheet: its IPA is already staged.
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            // Refused, not accepted and dropped, while Add works.
            guard prefill == nil, !isWorking else { return false }
            return FromIPADrop.accept(providers, onFile: take, onSeveral: refuseSeveral)
        }
        // The mode, and what it shows for a file or a read's outcome, come
        // from `init` (`opening`), so the sheet is sized for the form it
        // opens on. `@State`'s initial values hold for a view's first
        // construction only, and each presentation is one: `dismiss()` ends
        // the presentation, which tears this sheet's content down. What runs
        // here leaves every height as `init` set it: a fresh search, a
        // prefill's fields, and the file's read or the read's outcome
        // (`take`, `apply`), which set again what `init` set and add what
        // goes with it: the read, the names and the announcement.
        .onAppear {
            // A fresh search each time the sheet opens. The store outlives the
            // sheet (`AppStoreStore.search`), and last time's results aren't
            // this add's.
            appStore.search.reset()
            guard let prefill else {
                if let initialOutcome { apply(initialOutcome) }
                if let initialFile { take(initialFile) }
                return
            }
            manualBundleId = prefill.bundleId
            // This assignment used to be `prefill.displayName` unguarded —
            // "Unknown" (`ipa_inspect.py`'s own sentinel for a plist with
            // neither `CFBundleDisplayName` nor `CFBundleName`) flowed
            // straight through into `add_app_manual`'s `--display-name`,
            // into `config.yaml`, and out through `cyan_runner.py`'s `-n
            // Unknown` — silently renaming the built app "Unknown" on the
            // home screen. See `Prefill.prefilledDisplayName`'s own doc for
            // what replaced it and why.
            manualNames = NameFields(
                name: prefill.prefilledDisplayName,
                seed: .init(name: prefill.prefilledDisplayName, commandName: prefill.suggestedName))
        }
        // Kills a search still running when the sheet closes.
        .onDisappear { reader.cancel(); appStore.search.reset() }
        // Search offers Get right after the add. That needs to know whether
        // ipatool and UnfairPlay are ready, which `--appstore-status` asks
        // `ipatool auth info`, and that reads the keychain. So it runs only
        // once a picked result could be got (`wantsStatus`): never when the
        // sheet opens and never while typing. The sheet stays usable while it
        // runs, and it gives up after `statusTimeout`.
        .task(id: Self.wantsStatus(mode: mode, picked: picked?.result, unavailable: mac.unavailableLine)) {
            guard Self.wantsStatus(mode: mode, picked: picked?.result, unavailable: mac.unavailableLine),
                  !appStore.hasLoadedStatus, !appStore.isLoadingStatus else { return }
            if await Self.loadStatus(appStore, timeout: Self.statusTimeout) {
                statusTimedOut = true
            }
        }
    }

    /// Whether the sheet needs the App Store status now: Search, with a pick
    /// it could offer Get for (`offersGet`).
    ///
    /// Never where no get can run (`unavailable`): the offer is disabled
    /// whatever status says, so there's nothing to ask the keychain for.
    static func wantsStatus(mode: Mode, picked: AppStoreSearchResult?, unavailable: String? = nil) -> Bool {
        unavailable == nil && mode == .search && picked.map(offersGet) == true
    }

    /// Long enough for `auth info`, which usually answers in well under a
    /// second; short of its own 30 s, which would strand the offer on
    /// "Checking…".
    static let statusTimeout: Duration = .seconds(8)

    /// Load the status, giving up after `timeout`. True when it gave up: the
    /// load is canceled (its CLI killed), and a canceled load records
    /// nothing, so Settings › App Store still loads it fresh.
    static func loadStatus(_ appStore: AppStoreStore, timeout: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { await appStore.loadStatus(); return false }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return !Task.isCancelled
            }
            let timedOut = await group.next() ?? false
            group.cancelAll()
            return timedOut
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(AppFont.title).foregroundStyle(Palette.text)
            // Hidden when prefilled: a prefilled add already has its bundle
            // id and version from the cache, so an iTunes lookup would ask a
            // question already answered — and a picker left on screen could
            // silently throw the prefill away by switching back to `.url`,
            // which is worse than no picker at all.
            if prefill == nil {
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .controlFill()
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
        .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 14)
    }

    private var title: String {
        guard let prefill else { return "Add App" }
        // `ipa_inspect.py`'s own fallback when an IPA's plist has neither
        // `CFBundleDisplayName` nor `CFBundleName` — "Add Unknown" would read
        // as a bug in this sheet rather than as "this app has no name to show".
        guard prefill.displayName != "Unknown" else { return "Add app from this device" }
        return "Add \(prefill.displayName)"
    }

    // MARK: - Content (mode-dependent)

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .search:
            searchForm
        case .fromIPA:
            fromIPAForm
        case .url:
            urlForm
        case .manual:
            manualForm
        }
    }

    private var urlForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste an App Store URL")
                .font(AppFont.bodyMedium).foregroundStyle(Palette.text)
            SearchField(
                placeholder: "https://apps.apple.com/us/app/.../id1234567890",
                text: $appStoreURL,
                onSubmit: submit
            )
            deliveryPicker(selection: $urlDelivery)
        }
    }

    private var manualForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            nameFields($manualNames)
            field("Bundle ID", text: $manualBundleId, placeholder: "com.example.app")
            if let prefill {
                // A drop zone here would ask the user to answer a question
                // the cache already answered — this IPA is already staged, so
                // dropping one on top of it would be redundant at best and
                // contradictory at worst. `stagedLine`/`versionLine` say what
                // is already known instead.
                stagedInfo(prefill)
            } else if stagedIPAURL != nil {
                // Only after a CLI too old for `--inspect-ipa` read the file
                // (`FromIPA.Outcome.manual`): it waits here, and the add
                // stages it, as Manual did before From IPA.
                IPADropZone(
                    title: "IPA (optional)",
                    cached: stagedIPAURL.map { url in
                        CachedIPARecord(
                            exists: true,
                            app: "",
                            bundleId: "",
                            version: "",
                            filename: url.lastPathComponent,
                            path: url.path,
                            sizeBytes: stagedIPASize
                        )
                    },
                    isWorking: false,
                    onPick: { url in
                        stagedIPAURL = url
                        // Stat once on pick so the SwiftUI body doesn't hit the
                        // filesystem on every keystroke in the form.
                        stagedIPASize = (try? FileManager.default
                            .attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                    }
                )
            }
            deliveryPicker(selection: $manualDelivery)
        }
    }

    @ViewBuilder
    private var fromIPAForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            if case let .read(record, _) = fromIPA {
                ipaReadForm(record)
            } else {
                // One target in one place for every state before a read lands,
                // so its Choose button keeps keyboard and VoiceOver focus while
                // the state below it changes.
                IPAFileTarget(onFile: take, onSeveral: refuseSeveral, accepting: !isWorking)
                switch fromIPA {
                case let .reading(url):
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        note(FromIPAText.reading(url.lastPathComponent))
                    }
                case let .refused(line):
                    Text(line)
                        .font(AppFont.monoSmall).foregroundStyle(Palette.danger)
                        .fixedSize(horizontal: false, vertical: true)
                case .empty, .read:
                    EmptyView()
                }
            }
        }
    }

    @ViewBuilder
    private func ipaReadForm(_ record: IPAInfoRecord) -> some View {
        let action = FromIPA.action(record, mac: mac, holdTicked: holdTicked)
        let existing = record.configuredAs.map { FromIPA.label(of: $0, in: store.apps) }
        // The app in two lines, the title beside Choose another IPA… and the
        // details under it at the sheet's full width, then the file. Side by
        // side, the file squeezed the details onto three lines and itself to
        // "Example.i…".
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(FromIPAText.title(record)).font(AppFont.bodyMedium).foregroundStyle(Palette.text)
                Spacer()
                ChooseIPAButton(title: FromIPAText.chooseAnother, onFile: take)
            }
            Text(FromIPAText.details(record)).font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                .fixedSize(horizontal: false, vertical: true)
            Text(FromIPAText.file(record))
                .font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                .lineLimit(1).truncationMode(.middle)
        }
        if let existing {
            Text(FromIPAText.alreadyInGraft(existing)).font(AppFont.body).foregroundStyle(Palette.text)
            // Why "Use this IPA for …" is disabled, when it's for the case;
            // the encrypted reason is `encryptedLines`, just below.
            if let line = FromIPA.caseLine(record, label: existing) { note(line, warn: true) }
        } else {
            nameFields($ipaNames)
            if record.namedByBundleID { note(FromIPAText.nameFromBundleID) }
            // An Apple TV app is Sideload only (2.6): no LiveContainer choice.
            if !record.isAppleTV { deliveryPicker(selection: $ipaDelivery) }
            // On a free Apple ID, through the person's own Xcode, once its
            // setup is ready; until then, why not, and the way there. The
            // app's own sentence, in the app's type, as the app page's bar
            // says it (`BuildTargetBar`), not in the sheet's monospace notes.
            if let line = FromIPA.xcodeTVLine(record, account: store.account, xcodeTV: xcodeTV?.readiness) {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
                    Text(line)
                        .font(AppFont.body)
                        .foregroundStyle(Palette.warn)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(line)
                    // Only once an answer says it isn't ready: while the
                    // first check runs there's nothing to finish yet.
                    if let onOpenAppleTVSettings, xcodeTV?.readiness == .needsSetup {
                        Button(SettingsRow.appleTV.openLabel) {
                            dismiss()
                            onOpenAppleTVSettings()
                        }
                        .controlSize(.small)
                        .fixedSize()
                    }
                }
            }
        }
        ForEach(FromIPA.encryptedLines(record, mac: mac), id: \.self) { note($0, warn: true) }
        if action == .addWithoutIPA { note(FromIPAText.withoutIPA) }
        if FromIPA.offersHold(record, mac: mac), let version = record.version, let instead = record.buildsFromInstead {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(FromIPAText.buildFrom(version, instead: instead), isOn: $holdTicked)
                    .controlFill()
                    .toggleStyle(.checkbox).font(AppFont.body)
                    .fixedSize(horizontal: false, vertical: true)
                note(FromIPAText.whileHeld)
            }
        }
    }

    private func note(_ text: String, warn: Bool = false) -> some View {
        Text(text)
            .font(AppFont.monoSmall)
            .foregroundStyle(warn ? Palette.warn : Palette.textDim)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A file for From IPA: dropped anywhere on the sheet, on the tab's own
    /// target, or chosen. A newer one stops the read of an older one. Ignored
    /// while Add is working: the request it sends was made from the file on
    /// screen, and a drop must not change that file under it.
    private func take(_ url: URL) {
        guard prefill == nil, !isWorking else { return }
        mode = .fromIPA
        errorMessage = nil
        fromIPA = .reading(url)
        announce(.reading(url))
        reader.read(url, with: store) { outcome in apply(outcome) }
    }

    /// What VoiceOver hears as the tab changes: nothing else says "Reading…",
    /// a refusal, or that the form filled in.
    private func announce(_ state: FromIPAState) {
        if let line = FromIPAText.announcement(for: state) { VoiceOverAnnouncement.thisMac.post(line) }
    }

    private func refuseSeveral() {
        guard prefill == nil, !isWorking else { return }
        reader.cancel()
        mode = .fromIPA
        fromIPA = .refused(FromIPAText.oneAtATime)
        announce(fromIPA)
    }

    private func apply(_ outcome: FromIPA.Outcome) {
        switch outcome {
        case let .show(state):
            fromIPA = state
            announce(state)
            if case let .read(record, _) = state {
                ipaNames = NameFields(
                    name: record.displayName ?? "",
                    seed: .init(name: record.displayName ?? "", commandName: record.suggestedName ?? ""))
                holdTicked = true
                // An Apple TV app on a free Apple ID: whether Xcode's setup
                // is ready now, not when it was last checked.
                if record.isAppleTV, store.account.isFree, let xcodeTV {
                    Task { await xcodeTV.refresh(tv: nil) }
                }
            }
        case let .manual(url):
            fromIPA = .empty
            stagedIPAURL = url
            stagedIPASize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            mode = .manual
        case let .failed(message):
            fromIPA = .empty
            errorMessage = message
        }
    }

    private var searchForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            AppStoreSearchForm(search: appStore.search, term: $searchTerm, picked: $picked, onSubmit: submit)
            deliveryPicker(selection: $searchDelivery)
            if let picked, Self.offersGet(picked.result) { getOfferRow }
        }
        .onChangeWithPrevious(of: searchTerm) { old, term in
            // A new term, not a new space: the pick stays (`sameSearch`).
            if !Self.sameSearch(old, term) { picked = nil }
            appStore.search.update(term: term)
        }
        .onChange(of: picked) { pick in
            getAfterAdd = pick.map { Self.getsAfterAddingByDefault($0.result) } ?? false
        }
    }

    /// Whether two field texts search the same term: they differ only in
    /// leading or trailing whitespace, which `AppStoreSearchStore` trims.
    static func sameSearch(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines) == b.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder
    private var getOfferRow: some View {
        switch Self.getOffer(
            status: appStore.status, hasLoaded: appStore.hasLoadedStatus, timedOut: statusTimedOut,
            unavailable: mac.unavailableLine
        ) {
        case .unavailable:
            // Disabled, not hidden, with the reason under it.
            VStack(alignment: .leading, spacing: 4) {
                Toggle(Self.getToggleLabel, isOn: .constant(false))
                    .controlFill()
                    .toggleStyle(.checkbox)
                    .font(AppFont.body)
                    .disabled(true)
                Text(mac.unavailableLine ?? "")
                    .font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .ready:
            Toggle(Self.getToggleLabel, isOn: $getAfterAdd)
                .controlFill()
                .toggleStyle(.checkbox)
                .font(AppFont.body)
        case .notReady:
            Text(Self.getNotReady)
                .font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                .fixedSize(horizontal: false, vertical: true)
        case .timedOut:
            Text(Self.getTimedOut)
                .font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                .fixedSize(horizontal: false, vertical: true)
        case .checking:
            Text(Self.getChecking).font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
        }
    }

    // MARK: - Search: getting the app straight away

    /// Whether the sheet can offer "Get it after adding": only when a get could
    /// run now (`AppStoreStatusRecord.canGet`).
    enum GetOffer: Equatable {
        case checking
        case ready
        case notReady
        /// The status didn't answer in time (`statusTimeout`).
        case timedOut
        /// No get can run here: it needs Apple silicon (`MacSupport`).
        case unavailable
    }

    static func getOffer(
        status: AppStoreStatusRecord?, hasLoaded: Bool, timedOut: Bool = false, unavailable: String? = nil
    ) -> GetOffer {
        if unavailable != nil { return .unavailable }
        if let status { return status.canGet ? .ready : .notReady }
        if hasLoaded { return .notReady }
        return timedOut ? .timedOut : .checking
    }

    /// Whether a pick could be got from the App Store at all: not one already
    /// added, and not one of Apple's own apps, which the CLI refuses
    /// (`appstore.apples_own`).
    static func offersGet(_ result: AppStoreSearchResult) -> Bool {
        result.configuredAs == nil && !result.isApplesOwn
    }

    /// Checked for a free app. Unchecked for a paid one, which downloads only
    /// if this Apple ID already bought it, and for one whose price the store
    /// didn't give: "price unknown" is never "free".
    static func getsAfterAddingByDefault(_ result: AppStoreSearchResult) -> Bool {
        result.acquisition == .free && !result.isApplesOwn
    }

    static let getToggleLabel = "Download from the App Store after adding"
    static let getNotReady = "To download from here, set up the App Store in Settings › App Store first."
    static let getChecking = "Checking the App Store setup…"
    static let getTimedOut = "Couldn't check the App Store setup in time. After adding the app, "
        + "use Get on its page."

    /// The two lines a prefilled add shows in place of the drop zone: what is
    /// staged and what it cost (`Palette.warn` when something was stripped,
    /// `Palette.textDim` for a complete dump), then the version disagreement
    /// beneath it when there is one to state.
    private func stagedInfo(_ prefill: Prefill) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            stagedLineText(prefill)
            if let versionLine = prefill.versionLine {
                // A fixed sentence this view composes, not CLI prose — short
                // and bounded by construction, so `.lineLimit(1)` costs
                // nothing today. Kept anyway, matching every other line here:
                // nothing in this sheet gets to demand unbounded height.
                Text(versionLine)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .lineLimit(1)
            }
        }
    }

    /// Split out from `stagedInfo` only so the conditional `.help(...)` —
    /// shown exactly when `stagedLine` didn't already name what was removed,
    /// per `Prefill.strippedFilenamesForHover` — has somewhere to attach
    /// without falling back to a bare `?? ""`, which would leave every other
    /// branch drawing an empty tooltip bubble on hover.
    @ViewBuilder
    private func stagedLineText(_ prefill: Prefill) -> some View {
        // Vertical-only `fixedSize`, on the longest string this sheet draws
        // (the "Siri and Shortcuts" line is ~104 characters at
        // `AppFont.monoSmall` inside this sheet's ~440pt content width, and
        // does need to wrap).
        //
        // Not a guard against the house's one recorded blanking incident —
        // the other direction. `AppDetailLayoutTests.swift`'s own doc: that
        // pane went blank because `.fixedSize(horizontal: false, vertical:
        // true)` "pins a `Text` to its ideal height for the width it is
        // proposed, and where that proposed width comes out as nothing, a
        // long sentence resolves to one character per line and hundreds of
        // points of height" — the modifier *caused* it, given a degenerate
        // proposed width, not prevented it. `DeviceDetailView.swift` names
        // `DeviceDecryptSection` as "the card that caused it", and that
        // card's own `dumpNotes` comment makes no blanking claim at all — it
        // only says the vertical-only form "is what makes wrapping
        // affordable" inside its `ScrollView`, which absorbs the height.
        //
        // What actually rules that failure out here: `body` pins `.frame
        // (width: 480)` at the top of this view's tree, so the width
        // proposed down to this `Text` is bounded by construction and cannot
        // degenerate toward zero the way an ambient, negotiated width — a
        // `NavigationSplitView` detail column's, in the recorded incident —
        // evidently could. The precondition for that bug cannot arise here,
        // independent of whether this modifier is present.
        //
        // Whether it is load-bearing for wrapping at all in this specific
        // layout is a separate, measured question — see
        // `test_the_stripped_line_measurably_wraps_rather_than_compresses`.
        let text = Text(prefill.stagedLine)
            .font(AppFont.monoSmall)
            .foregroundStyle(prefill.staged.stripped.isEmpty ? Palette.textDim : Palette.warn)
            .fixedSize(horizontal: false, vertical: true)
        if let hover = prefill.strippedFilenamesForHover {
            text.help(hover)
        } else {
            text
        }
    }

    /// The Delivery row: the picker, with what each option does in its
    /// tooltip. On a free Apple ID it stays, grayed at LiveContainer, with
    /// the reason under it (`freeDeliveryReason`).
    @ViewBuilder
    private func deliveryPicker(selection: Binding<DeliveryMode?>) -> some View {
        let account = store.account
        let seeded = seededDelivery
        let shown = Binding(
            get: { Self.delivery(chosen: selection.wrappedValue ?? seeded, account: account) },
            set: { selection.wrappedValue = $0 }
        )
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Delivery").font(AppFont.bodyMedium).foregroundStyle(Palette.text)
                Picker("", selection: shown) {
                    // Through `displayName` rather than as literals, because the
                    // app pane's build-target bar says the same two words in a
                    // sentence and the two must not drift apart.
                    Text(DeliveryMode.sideload.displayName).tag(DeliveryMode.sideload)
                        .help(Self.sideloadHelp)
                    Text(DeliveryMode.livecontainer.displayName).tag(DeliveryMode.livecontainer)
                        .help(Self.livecontainerHelp)
                }
                .controlFill()
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(account.isFree)
            }
            if account.isFree {
                Text(Self.freeDeliveryReason)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help("\(Self.livecontainerHelp) \(Self.sideloadHelp)")
    }

    /// One Name field, with the command name derived from it under it and
    /// Edit, which reveals a field for the command name.
    private func nameFields(_ names: Binding<NameFields>) -> some View {
        let value = names.wrappedValue
        return VStack(alignment: .leading, spacing: 4) {
            field("Name", text: names.name, placeholder: "Example")
            HStack(spacing: 6) {
                Text(value.commandName.isEmpty ? "Command name" : NameFields.commandLine(value.commandName))
                    .font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
                if value.edited == nil {
                    Button("Edit") { names.wrappedValue.edited = value.commandName }
                        .buttonStyle(.plain)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.accent)
                }
            }
            if value.edited != nil {
                TextField("example", text: Binding(
                    get: { names.wrappedValue.edited ?? "" },
                    set: { names.wrappedValue.edited = $0 }
                ))
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func field(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(AppFont.monoSmall).foregroundStyle(Palette.textDim)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(isWorking)
            Button(action: submit) {
                if isWorking {
                    ProgressView().controlSize(.small)
                } else {
                    Text(addTitle)
                }
            }
            .defaultButton()
            .disabled(isWorking || !canSubmit)
        }
        .padding(20)
    }

    private var addTitle: String {
        guard mode == .fromIPA, case let .read(record, _) = fromIPA else { return "Add" }
        return FromIPA.buttonTitle(FromIPA.action(record, mac: mac, holdTicked: holdTicked)) {
            FromIPA.label(of: $0, in: store.apps)
        }
    }

    private var canSubmit: Bool {
        switch mode {
        case .search:
            return picked.map { $0.result.configuredAs == nil } ?? false
        case .fromIPA:
            guard case let .read(record, _) = fromIPA else { return false }
            if FromIPA.xcodeTVLine(record, account: store.account, xcodeTV: xcodeTV?.readiness) != nil {
                return false
            }
            switch FromIPA.action(record, mac: mac, holdTicked: holdTicked) {
            case .unavailable, .refusedTVOS: return false
            case .useFor: return true
            case .add, .addWithoutIPA: return !ipaNames.commandName.isEmpty
            }
        case .url:
            return !appStoreURL.trimmingCharacters(in: .whitespaces).isEmpty
        case .manual:
            return !manualNames.commandName.isEmpty
                && !manualBundleId.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    // MARK: - Adding

    /// What one press of Add sends: the app, by App Store URL or by hand, and
    /// for a manual add the IPA chosen for it, if any.
    enum Request: Equatable {
        /// `country` is the store the result came from (`AppStoreSearchPick.country`).
        case search(
            AppStoreSearchResult, country: String?, delivery: DeliveryMode, getAfterAdd: Bool
        )
        case url(String, delivery: DeliveryMode)
        case manual(
            name: String, bundleId: String, displayName: String?,
            delivery: DeliveryMode, ipa: URL?
        )
        /// From IPA: the app, from the file's own details, then that file
        /// staged for the name `app-added` reports, never the field's.
        case fromIPA(
            name: String, bundleId: String, displayName: String?,
            delivery: DeliveryMode, ipa: URL, hold: Bool, platform: AppPlatform? = nil
        )
        /// From IPA, for a bundle id already in Graft: the file, staged for that app.
        case useIPA(app: String, ipa: URL, hold: Bool)

        /// Whether the add used the delivery picker, so `lastDeliveryMode` remembers it.
        var choosesDelivery: Bool {
            if case .useIPA = self { return false }
            // An Apple TV app's Sideload is forced, not chosen (2.6).
            if case let .fromIPA(_, _, _, _, _, _, platform) = self, platform == .tvos { return false }
            return true
        }
    }

    /// The request the form makes: its fields trimmed, and the delivery an
    /// add actually sends (`delivery(chosen:account:)`).
    private var request: Request? {
        switch mode {
        case .search:
            guard let picked else { return nil }
            return Self.searchRequest(
                picked,
                delivery: Self.delivery(chosen: searchDelivery ?? seededDelivery, account: store.account),
                getAfterAdd: getAfterAdd,
                offer: Self.getOffer(status: appStore.status, hasLoaded: appStore.hasLoadedStatus,
                                     unavailable: mac.unavailableLine)
            )
        case .fromIPA:
            guard case let .read(record, file) = fromIPA else { return nil }
            return FromIPA.request(
                record, file: file, action: FromIPA.action(record, mac: mac, holdTicked: holdTicked),
                name: ipaNames.commandName, displayName: ipaNames.displayName,
                delivery: Self.delivery(chosen: ipaDelivery ?? seededDelivery, account: store.account)
            )
        case .url:
            return .url(
                appStoreURL, delivery: Self.delivery(chosen: urlDelivery ?? seededDelivery, account: store.account)
            )
        case .manual:
            return Self.manualRequest(
                names: manualNames, bundleId: manualBundleId,
                delivery: Self.delivery(chosen: manualDelivery ?? seededDelivery, account: store.account),
                ipa: stagedIPAURL
            )
        }
    }

    /// What Add sends for a pick. The store is the one the pick's own list
    /// came from (`AppStoreSearchPick.country`), never the search state on
    /// screen at Add: a newer search may have replaced that since, and one
    /// ending in no results used to drop the store. Get-after-add only when
    /// the pick could be got and the App Store is ready.
    static func searchRequest(
        _ pick: AppStoreSearchPick, delivery: DeliveryMode, getAfterAdd: Bool, offer: GetOffer
    ) -> Request {
        .search(
            pick.result, country: pick.country, delivery: delivery,
            getAfterAdd: getAfterAdd && offersGet(pick.result) && offer == .ready
        )
    }

    /// The picker state of the mode on screen, as it shows: what
    /// `lastDeliveryMode` remembers (see `submit`).
    private var chosenDelivery: DeliveryMode {
        switch mode {
        case .search: return searchDelivery ?? seededDelivery
        case .fromIPA: return ipaDelivery ?? seededDelivery
        case .url: return urlDelivery ?? seededDelivery
        case .manual: return manualDelivery ?? seededDelivery
        }
    }

    /// Add the app, then hand the IPA chosen for it to the app pane's own
    /// staging. Returns the key the CLI settled on.
    ///
    /// The IPA goes through `AppStoreStore.startProvide`, the path a drop on
    /// the app pane takes. The sheet used to stage it itself, with its own
    /// copy of the refusal → "Use it anyway…" → retry, and that copy threw
    /// the CLI's warning away: after it, the IPA was staged unverified with
    /// nothing anywhere saying so. Through the store, a refusal is the pane's
    /// banner and offer, and the warning stays under the pane's staged line,
    /// exactly as for a drop.
    ///
    /// Started, not awaited. The sheet closes on the add, as it does with no
    /// IPA, and `onAdded` selects the new app, so the pane the staging
    /// reports to is the one on screen. A copy that fails still leaves the
    /// app added, as it always did; that is now said on the app's pane, where
    /// the IPA can be dropped again, rather than in a sheet whose only way
    /// out was Cancel.
    static func add(
        _ request: Request, store: ConfigStore, appStore: AppStoreStore
    ) async throws -> String? {
        switch request {
        case let .search(result, country, delivery, getAfterAdd):
            // The entry `--add-app` writes from that store's URL: the store's
            // name as the key and display name, its bundle id, the latest
            // version, and the store itself (`store_country`), which later
            // lookups ask. Sent through the manual path so the add needs no
            // second lookup.
            let added = try await store.addAppManual(
                name: result.name, bundleId: result.bundleId,
                displayName: result.name, delivery: delivery, storeCountry: country
            )
            if getAfterAdd, let added {
                appStore.startGet(app: added)
            }
            return added
        case let .url(url, delivery):
            return try await store.addApp(appStoreURL: url, delivery: delivery)
        case let .manual(name, bundleId, displayName, delivery, ipa):
            let added = try await store.addAppManual(
                name: name, bundleId: bundleId, displayName: displayName, delivery: delivery
            )
            if let ipa, let added {
                appStore.startProvide(app: added, fileURL: ipa, config: store)
            }
            return added
        case let .fromIPA(name, bundleId, displayName, delivery, ipa, hold, platform):
            let added = try await store.addAppManual(
                name: name, bundleId: bundleId, displayName: displayName, delivery: delivery,
                platform: platform
            )
            if let added {
                appStore.startProvide(app: added, fileURL: ipa, config: store, hold: hold)
            }
            return added
        case let .useIPA(app, ipa, hold):
            appStore.startProvide(app: app, fileURL: ipa, config: store, hold: hold)
            return app
        }
    }

    // MARK: - Submit

    private func submit() {
        guard canSubmit, !isWorking, let request = self.request else { return }
        // A read still running (a file dropped, then another tab's Add) must
        // not land mid-add and move the sheet under it.
        reader.cancel()
        errorMessage = nil
        isWorking = true
        Task {
            defer { isWorking = false }
            let addedName: String?
            do {
                addedName = try await Self.add(request, store: store, appStore: appStore)
            } catch {
                errorMessage = error.localizedDescription
                return
            }
            if let addedName {
                onAdded?(addedName)
            }
            // Written only once the add has actually gone through — a
            // canceled sheet, or an add the CLI refused (the early `return`
            // above), leaves this untouched, so neither can change what the
            // next sheet defaults to.
            //
            // Never on a free Apple ID: its add was no choice (LiveContainer is
            // sent whatever was remembered), and it must not overwrite a paid
            // account's choice, nor leave LiveContainer remembered for an
            // account that later turns paid and should start on Sideload.
            if !store.account.isFree, request.choosesDelivery { lastDelivery = chosenDelivery }
            dismiss()
        }
    }
}

/// Add App's content's own height, from inside its scroll view.
private struct AddAppContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
