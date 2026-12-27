import AppKit
import SwiftUI
import XCTest
@testable import Graft

/// The marketing and wiki screenshots: the app's real views, fed placeholder
/// data by a stand-in `graft`, drawn by AppKit into @2x PNGs.
///
/// **Opt-in.** Skipped unless the test host has `GRAFT_SCREENSHOT_DIR`, the
/// folder the PNGs go to. `xcodebuild` passes a `TEST_RUNNER_`-prefixed
/// variable on without the prefix, so:
///
///     TEST_RUNNER_GRAFT_SCREENSHOT_DIR=/path/to/dir \
///       run-swift-tests.sh <worktree> <derived-data> -only-testing:GraftTests/ScreenshotTests
///
/// Three kinds of picture, by name:
///
/// - `graft-*.png`: the README's and the website's.
/// - `home-*.png`: graftipa.com's homepage, tight crops rather than whole
///   windows. "Start to finish"'s five share one height (`startHeight`);
///   "Beyond the build"'s three share one size (`beyondSize`).
/// - the others are named for, and go in, `docs/wiki/img/`.
///
/// `docs/superpowers/notes/2.3.1-shots.md` lists 2.3.1's tests, the files
/// each writes, what each shows and the fixture behind it. 2.4's (`MARK:
/// 2.4's`) add the Decrypt card and its setup sheet, the 2.3.3 queue's
/// screens, and the half-online update marks (F1); the ones the docs don't
/// use are for review.
///
/// Everything on screen is placeholder data: apps `audio`, `clips`, `forum`,
/// `photos` and `video` under `com.example.*`, the tweaks `example-tweak`,
/// `another-tweak.dylib` and `sample-tweak`, devices named for their models
/// ("iPhone 15 Pro", "iPad mini") with UDIDs of zeros, team `ABCDE12345`, and
/// icons drawn here as a colored square with an SF Symbol. Nothing reads the
/// real config, the real CLI, a device or the network: every command the
/// views run goes to the script below, which answers from files this test
/// writes. A build or an update it runs prints its first events and then
/// waits for the test (`FakeCLI.release`), so a picture can catch it midway.
///
/// Drawn by AppKit (`cacheDisplay(in:to:)` on the window's frame view, so the
/// title bar comes along) and never captured from the screen: that needs the
/// Screen Recording permission, and asking for it is a dialog. AppKit can't
/// draw what the window server composites, so the sidebar's glass, its
/// selection highlight and its vibrant text, and the toolbar buttons' glass,
/// are put back by hand (`picture(ofWindow:)`). The window draws as the
/// front one without the test host being activated (`FrontWindow`).
///
/// A sheet is drawn in a borderless window of its own, as `AddAppSheet` is
/// (`sheetWindow`). An open menu is a window the window server draws, and is
/// never drawn by `cacheDisplay`: the Change menu's items are read off the
/// `NSMenu` SwiftUI built for the control and drawn here in a menu's shape
/// (`withMenu`), the way the sidebar's glass is put back.
///
/// The shots that press a button (Build & Install, Attach Tweaks' rows) press
/// it through the accessibility tree, as `LastBuildLogTests` does, and skip
/// when macOS isn't serving it.
///
/// Dark only, because the app is: `GraftApp` sets `.preferredColorScheme(.dark)`
/// and `Palette` is a fixed dark palette.
@MainActor
final class ScreenshotTests: XCTestCase {
    private typealias F = UpdatePlanFixture

    // MARK: The placeholder data

    private struct PlaceholderApp {
        let name: String
        /// What the sidebar and the pane call it, when not `name`.
        var displayName: String? = nil
        let symbol: String
        let colors: (top: NSColor, bottom: NSColor)
        /// The symbol's point size on the 256-point icon.
        var glyphSize: CGFloat = 110
        var delivery: String
        var tweaks: [String]
        var state: String
        /// The staged version, and whether its IPA is staged.
        var version = "12.3.1"
        var staged = true
        /// The App Store's version, when newer than `version`.
        var storeVersion: String? = nil
        /// Signed with a development profile, so a device on iOS 16 or later
        /// needs Developer Mode for it (`--list`'s `needs_developer_mode`).
        var needsDeveloperMode = false
        /// `preferred_version`: a hold's version, else "latest".
        var preferredVersion = "latest"
        /// `tvos` for an Apple TV app (2.6); nil says nothing, an iPhone one.
        var platform: String? = nil

        var bundleId: String { "com.example.\(name)" }
    }

    /// A device, named for its model, as a person names theirs.
    private struct PlaceholderDevice {
        let udid: String
        let name: String
        let model: String
        var liveContainer = true
        var isDefault = false
        var iosVersion = "26.1"
        /// The last reading `--devices` carries (`developer_mode`), and the
        /// one `--device-info` reads now; nil leaves the first out and reads On.
        var developerMode: Bool? = nil
        /// What `--jailbreak-probe` says of it: an SSH server answered, or
        /// none did; nil answers nothing, as a probe that couldn't ask.
        var jailbroken: Bool? = nil
        /// Its `--decrypt-check` line, or nil for none.
        var decryptCheck: String? = nil
        /// A paired Apple TV (2.6): listed as `appletv`, over the network,
        /// with its tvOS version, model name, whether it answered and when
        /// Graft last reached it.
        var appleTV = false
        var modelName: String? = nil
        var reachable = true
        var lastSeen: String? = nil
        /// Whether the developer account has it (`registered`); nil: unknown.
        var registered: Bool? = nil
        /// Its `--jit-check` line, for the device and each app on it, or nil
        /// for none.
        var jitCheck: String? = nil
    }

    private struct PlaceholderTweak {
        let filename: String
        /// The .deb's own name and version, which a .dylib has none of.
        var name: String? = nil
        var version: String? = nil
        let sizeBytes: Int
    }

    /// What a held command prints before the test lets it go on, and after.
    private struct HeldRun {
        let first: [String]
        let rest: [String]
    }

    /// One shot's Graft: its apps, the one open, the devices plugged in,
    /// whether the open app was built a moment ago, and what the update
    /// check, a build or an update would say.
    private struct Fixture {
        var apps: [PlaceholderApp]
        var open: String
        var devices: [PlaceholderDevice] = []
        var hasBuild = false
        /// The tweak library; nil is `exampleTweaks`.
        var tweaks: [PlaceholderTweak]? = nil
        /// Each app's plan from the quick update check (`UpdatePlanFixture`);
        /// nil is each app with nothing to do (`quietPlan`).
        var plans: [[String: Any]]? = nil
        /// The confirmation's full plan; nil is `plans`.
        var fullPlans: [[String: Any]]? = nil
        /// `--appstore-versions`' lines.
        var versions: [String]? = nil
        /// The open app's `--appstore-check` line, when not worked out from
        /// its versions (a hold).
        var versionLine: String? = nil
        /// What Build & Install of the open app prints. Once it's let go, the
        /// list and the build history say the app was delivered.
        var build: HeldRun? = nil
        /// What `graft --update` prints.
        var update: HeldRun? = nil
        /// Settings › Jailbreak's switch (`DumpSetting`).
        var dumpSwitch = false
        /// Settings › Apple TV's tvOS profile (`signing_tvos_profile`); nil
        /// is none chosen.
        var tvosProfile: String? = nil
        /// `--check`'s rows, before its `preflight-end`; nil is none.
        var checkRows: [String]? = nil
        /// `--appstore-status`'s line, when not signed in and set up.
        var appStoreStatus: String? = nil
        /// `--check-update` waits for the test (`FakeCLI.release`), so Check
        /// for Updates… is caught asking.
        var holdsUpdateCheck = false
        /// How many of the five placeholder App Store results `--appstore-search`
        /// answers with.
        var searchResults = 5

        func opening(_ name: String) -> Fixture {
            var copy = self
            copy.open = name
            return copy
        }
    }

    // Not hex, so not UDID-shaped: the device pane's UDID tile shows it, and the wiki build's scrub
    // rejects any `8 hex-16 hex` string it reads in a picture, placeholder or not.
    private static let phone = PlaceholderDevice(
        udid: "0000XXXX-XXXXXXXXXXXXXX01", name: "iPhone 15 Pro", model: "iPhone16,1", isDefault: true)
    private static let pad = PlaceholderDevice(
        udid: "0000XXXX-XXXXXXXXXXXXXX02", name: "iPad mini", model: "iPad16,1")
    /// A paired Apple TV (2.6), named for a room, as a person names theirs.
    private static let livingRoom = PlaceholderDevice(
        udid: "0000XXXX-XXXXXXXXXXXXXX0A", name: "Living Room", model: "AppleTV14,1", liveContainer: false,
        developerMode: true, appleTV: true, modelName: "Apple TV 4K (3rd generation)",
        lastSeen: "2026-11-30T19:42:00+00:00", registered: true)

    /// Add App's: the App Store's icons for the search results, and `clips`
    /// already added, which the results mark.
    private static let marketing = Fixture(apps: apps, open: "clips", devices: [phone], hasBuild: true)

    /// How many results Add App's Search picture lists. Five rows take 230 pt,
    /// and with a pick's details, Version, Delivery and the download toggle
    /// the middle is taller than `AddAppSheet.middleMaxHeight` (328 pt), so
    /// those three scroll out of the picture. Two leave them in.
    /// `AddAppSearchTests` renders this many and checks they fit.
    static let addAppSearchResultCount = 2

    /// Add App's Search picture: the marketing fixture, with fewer results.
    private static let addAppSearch: Fixture = {
        var fixture = marketing
        fixture.searchResults = addAppSearchResultCount
        return fixture
    }()

    /// How long ago the placeholder apps were last delivered. 24 days reads
    /// "3w ago" (`DateHelpers.relative`), whichever day the pictures are drawn.
    nonisolated static let deliveredDaysAgo = 24

    /// The `pushed_at` the placeholder apps' delivery states carry: a point
    /// `deliveredDaysAgo` days before `now`, from the clock the views read
    /// their ages against (`.now`).
    nonisolated static func pushedAt(now: Date = .now) -> String {
        ISO8601DateFormatter().string(from: now.addingTimeInterval(-TimeInterval(deliveredDaysAgo) * 86_400))
    }

    /// The wiki's: a new user's Graft. Five apps added, none built or
    /// delivered, no phone plugged in, and only Photos' IPA staged; Photos
    /// has the two tweaks. Flat icons, and names as the App Store gives them,
    /// as in the wiki's 2.0 pictures.
    private static let newUser = Fixture(
        apps: [
            wikiApp("audio", "Audio", "record.circle.fill", 0xEB456B, state: "never", version: "2.6.0", staged: false),
            wikiApp("clips", "Clips", "play.fill", 0xF58C29, state: "never", version: "3.2.0", staged: false),
            wikiApp("forum", "Forum", "message.fill", 0x3478F2, state: "never", version: "5.14.1", staged: false),
            wikiApp("photos", "Photos", "diamond.fill", 0x33B873,
                    tweaks: ["example-tweak.deb", "another-tweak.dylib"], state: "never", version: "4.1.0"),
            wikiApp("video", "Video", "video.fill", 0x8552E6, state: "never", version: "1.8.3", staged: false),
        ],
        open: "clips"
    )

    /// Getting an IPA's Save an app's IPA: Example's page (com.example.app),
    /// its IPA staged at 21.16.2 from the App Store, with Save IPA… on the
    /// IPA line and the note under it, as a first save shows it. Generic
    /// names only, around it.
    private static let saving = Fixture(
        apps: [
            wikiApp("audio", "Audio", "record.circle.fill", 0xEB456B, state: "never", version: "2.6.0", staged: false),
            wikiApp("app", "Example", "diamond.fill", 0x33B873, state: "never", version: "21.16.2"),
            wikiApp("forum", "Forum", "message.fill", 0x3478F2, state: "never", version: "5.14.1", staged: false),
            wikiApp("video", "Video", "video.fill", 0x8552E6, state: "never", version: "1.8.3", staged: false),
        ],
        open: "app"
    )

    /// The wiki's after a while: the same apps, four of them delivered (to
    /// iPhone 15 Pro and iPad mini, both plugged in, the iPhone the default),
    /// Clips with a tweak of its own, Photos built a moment ago. Nothing to
    /// update.
    private static let delivered = Fixture(
        apps: [
            wikiApp("audio", "Audio", "record.circle.fill", 0xEB456B, version: "2.6.0"),
            wikiApp("clips", "Clips", "play.fill", 0xF58C29, tweaks: ["sample-tweak.deb"], version: "3.2.0"),
            wikiApp("forum", "Forum", "message.fill", 0x3478F2, version: "5.14.1"),
            wikiApp("photos", "Photos", "diamond.fill", 0x33B873,
                    tweaks: ["example-tweak.deb", "another-tweak.dylib"], version: "4.1.0"),
            wikiApp("video", "Video", "video.fill", 0x8552E6, state: "never", version: "1.8.3", staged: false),
        ],
        open: "photos", devices: [phone, pad], hasBuild: true, tweaks: libraryTweaks
    )

    /// Photos' update: App Store 4.1.0 → 4.2.0 and example-tweak 1.0.0 →
    /// 1.1.0, on both devices.
    private static let photosUpdate = F.app(
        "photos", displayName: "Photos", from: "4.1.0", to: "4.2.0",
        tweaks: [F.tweak("example-tweak.deb", name: "example-tweak", from: "1.0.0", to: "1.1.0")],
        targets: [F.target(phone.name, udid: phone.udid), F.target(pad.name, udid: pad.udid)]
    )

    /// `delivered`, a day later: Photos has its update, and Clips' tweak a
    /// newer build, on the iPhone, where Clips is.
    private static let withUpdates: Fixture = {
        var fixture = delivered
        fixture.apps = fixture.apps.map { (original: PlaceholderApp) -> PlaceholderApp in
            guard original.name == "photos" else { return original }
            var copy = original
            copy.storeVersion = "4.2.0"
            return copy
        }
        let devices = fixture.devices
        fixture.plans = fixture.apps.map { app -> [String: Any] in
            switch app.name {
            case "photos":
                return photosUpdate
            case "clips":
                return F.app("clips", displayName: "Clips", from: "3.2.0",
                             tweaks: [F.tweak("sample-tweak.deb", name: "sample-tweak", from: "2.0.0", to: "2.1.0")],
                             targets: [F.target(phone.name, udid: phone.udid)])
            default:
                return quietPlan(app, devices: devices)
            }
        }
        fixture.fullPlans = [photosUpdate]
        return fixture
    }()

    /// `withUpdates`, with Update pressed for Photos: the tweak, the get and
    /// the build go by, the iPhone's install is done and the iPad's is
    /// running when the test takes its picture.
    private static let updating: Fixture = {
        var fixture = withUpdates
        fixture.update = HeldRun(first: updateFirst, rest: updateRest)
        return fixture
    }()

    /// The homepage's "Start to finish": the new user's Photos, with
    /// iPhone 15 Pro plugged in throughout and the library's three tweaks,
    /// at one step: `staged`, its IPA, and `tweaks`, the ones attached.
    private static func journey(staged: Bool, tweaks: [String]) -> Fixture {
        var fixture = newUser.opening("photos")
        fixture.devices = [phone]
        fixture.tweaks = libraryTweaks
        fixture.apps = fixture.apps.map { (original: PlaceholderApp) -> PlaceholderApp in
            guard original.name == "photos" else { return original }
            var copy = original
            copy.staged = staged
            copy.tweaks = tweaks
            return copy
        }
        return fixture
    }

    /// The journey's last steps: Photos staged with two tweaks while Build
    /// & Install runs. It's held at `cyan`, the header's "Adding tweaks…",
    /// as the homepage's build step says: injecting the tweaks. Not `sign`,
    /// a sideload's alone (`cli.py`'s stage 4): Photos goes into
    /// LiveContainer, which signs it on import.
    private static let building: Fixture = {
        var fixture = journey(staged: true, tweaks: ["example-tweak.deb", "another-tweak.dylib"])
        fixture.build = HeldRun(
            first: [
                buildStart("photos"),
                stage("acquire", "start"), stage("acquire", "end"),
                stage("verify", "start"), stage("verify", "end"),
                stage("cyan", "start"),
            ],
            rest: [
                stage("cyan", "end"),
                stage("archive", "start"), stage("archive", "end"),
                stage("lc-push", "start"), liveContainerPushed("photos", to: phone),
                buildEnd("photos", elapsed: 42.7),
            ]
        )
        return fixture
    }()

    /// `delivered`, for a device's page: Photos sideloaded with a
    /// development profile, which is what puts the Developer Mode row there.
    /// 2.6's Apple TV: `delivered` with Living Room paired beside the
    /// iPhone, and an Apple TV app, Player, delivered to it by Sideload.
    private static let appleTVPage: Fixture = {
        var fixture = delivered
        var player = wikiApp("player", "Player", "play.tv.fill", 0x2F6FDE, version: "3.0.2")
        player.delivery = "sideload"
        player.platform = "tvos"
        fixture.apps.append(player)
        fixture.devices = [phone, livingRoom]
        return fixture
    }()

    private static let devicePage: Fixture = {
        var fixture = delivered
        fixture.apps = fixture.apps.map { (original: PlaceholderApp) -> PlaceholderApp in
            guard original.name == "photos" else { return original }
            var copy = original
            copy.delivery = "sideload"
            copy.needsDeveloperMode = true
            return copy
        }
        return fixture
    }()

    /// `delivered`, with Photos held at 1.2.0 by Get an older version…: the
    /// older of the App Store's two builds of that number, staged, while the
    /// App Store's newest is 1.4.0.
    private static let held: Fixture = {
        var fixture = delivered
        fixture.apps = fixture.apps.map { (original: PlaceholderApp) -> PlaceholderApp in
            guard original.name == "photos" else { return original }
            var copy = original
            copy.version = "1.2.0"
            copy.preferredVersion = "1.2.0"
            return copy
        }
        fixture.versions = heldVersions
        fixture.versionLine = #"{"type":"appstore-version","app":"photos","bundle_id":"com.example.photos","store_version":"1.4.0","cached_version":"1.2.0","update_available":false,"error":null,"held_version":"1.2.0","held_version_id":"800201","held_build":{"number":1,"count":2}}"#
        return fixture
    }()

    private static func wikiApp(
        _ name: String, _ displayName: String, _ symbol: String, _ color: Int,
        tweaks: [String] = [], state: String = "current", version: String, staged: Bool = true
    ) -> PlaceholderApp {
        PlaceholderApp(name: name, displayName: displayName, symbol: symbol, colors: flat(color),
                       glyphSize: 124, delivery: "livecontainer", tweaks: tweaks, state: state,
                       version: version, staged: staged)
    }

    private static func flat(_ hex: Int) -> (top: NSColor, bottom: NSColor) {
        (rgb(hex), rgb(hex))
    }

    private static let apps: [PlaceholderApp] = [
        PlaceholderApp(name: "clips", symbol: "bolt.fill",
                       colors: (rgb(0xFB7185), rgb(0xE11D48)), delivery: "livecontainer",
                       tweaks: ["example-tweak.deb", "another-tweak.dylib"], state: "current"),
        PlaceholderApp(name: "forum", symbol: "bubble.left.and.bubble.right.fill",
                       colors: (rgb(0x4ADE80), rgb(0x16A34A)), delivery: "livecontainer",
                       tweaks: ["example-tweak.deb"], state: "current"),
        PlaceholderApp(name: "audio", symbol: "waveform",
                       colors: (rgb(0xFDBA74), rgb(0xEA580C)), delivery: "livecontainer",
                       tweaks: ["example-tweak.deb"], state: "stale"),
        PlaceholderApp(name: "photos", symbol: "camera.aperture",
                       colors: (rgb(0x7DD3FC), rgb(0x0284C7)), delivery: "sideload",
                       tweaks: ["another-tweak.dylib"], state: "current"),
        PlaceholderApp(name: "video", symbol: "play.fill",
                       colors: (rgb(0xC4B5FD), rgb(0x7C3AED)), delivery: "livecontainer",
                       tweaks: [], state: "never"),
    ]

    /// The tweak library unless a fixture says otherwise.
    private static let exampleTweaks = [
        PlaceholderTweak(filename: "example-tweak.deb", name: "example-tweak", version: "1.0.0", sizeBytes: 19154),
        PlaceholderTweak(filename: "another-tweak.dylib", sizeBytes: 53210),
    ]

    /// With a third, which no new user's app uses.
    private static let libraryTweaks = exampleTweaks + [
        PlaceholderTweak(filename: "sample-tweak.deb", name: "sample-tweak", version: "2.0.0", sizeBytes: 24576),
    ]

    private static let searchTerm = "example"
    private static let searchCountry = "US"

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    // MARK: Sizes

    /// The wiki's window: 1200×780, at 2x, made 1600×1040 (a 2400×1560
    /// screen capture, shrunk), so the wiki's pictures stay one size.
    private static let wikiSize = NSSize(width: 1200, height: 780)

    /// "Start to finish": five crops, one height, in points (@2x in pixels).
    /// Add App's top down to its last result, which is where the sheets'
    /// crops end; the panes' end where `quietTop` finds an edge that cuts
    /// nothing, near this height.
    private static let startHeight: CGFloat = 410

    /// "Beyond the build": three crops, one size, in points. The Update
    /// confirmation for one app is exactly this, at its minimum height.
    private static let beyondSize = NSSize(width: 520, height: 260)

    // MARK: The README's

    /// The main window on Photos, as `update-line.png` has it: iPhone 15 Pro
    /// and iPad mini connected, Update chips on Clips and Photos under Update
    /// All (2), and Photos' update line with Update & Install.
    ///
    /// 1100×706, about the smallest window where nothing is cut: Photos'
    /// header beside Build & Install, its App Store line beside its two gets,
    /// and the sidebar down to Settings (706 is the list's own height, two
    /// devices and Update All included). At 900 wide the header or the
    /// sidebar's ids are cut, and the App Store line always is. The sidebar
    /// is dragged to 300 (2.4): beside an Update chip, the usual 260 cuts a
    /// bundle id short in the middle.
    func test_main_window() async throws {
        let out = try Self.outputDirectory()
        let session = try await openMain(Self.withUpdates, size: NSSize(width: 1100, height: 706), sidebarWidth: 300)
        try write(Self.picture(ofWindow: session.window), "graft-main-window.png", to: out)
    }

    // MARK: The wiki's

    /// Getting Started: the main window as a new user sees it, apps added
    /// and one open, nothing staged, built or plugged in.
    func test_wiki_getting_started_main() async throws {
        try await wikiShot(Self.newUser.opening("clips"), "getting-started-main.png")
    }

    /// Getting an IPA: an app with no IPA yet, so the IPA section offers the drop
    /// area, Choose IPA… and the App Store's two gets.
    func test_wiki_ipa_drop() async throws {
        try await wikiShot(Self.newUser.opening("forum"), "ipa-drop.png")
    }

    /// Building and Delivery: an app ready to build, its IPA staged and two
    /// tweaks attached, with no phone plugged in.
    func test_wiki_app_ready() async throws {
        try await wikiShot(Self.newUser.opening("photos"), "app-ready.png")
    }

    /// Getting an IPA: an app with its IPA staged, so the IPA line in the
    /// IPA section has Save IPA…, with the first-time note under it.
    func test_wiki_ipa_save() async throws {
        try await wikiShot(Self.saving, "ipa-save.png")
    }

    /// Tweaks: the Tweaks pane listing the library's three tweaks, two of
    /// them attached to Photos.
    func test_wiki_tweaks_pane() async throws {
        var fixture = Self.newUser
        fixture.tweaks = Self.libraryTweaks
        try await wikiShot(fixture, "tweaks-pane.png", selection: .section(.tweaks))
    }

    /// Updating apps: Photos' update line (App Store 4.2.0 and a tweak, on
    /// both devices) with Update & Install, and the sidebar's marks on
    /// Photos and Clips under Update All (2).
    func test_wiki_update_line() async throws {
        try await wikiShot(Self.withUpdates, "update-line.png")
    }

    /// The Update confirmation for Photos: a row per device, iPhone 15 Pro
    /// and iPad mini, then what changes. The homepage's "beyond" strip has
    /// it too.
    func test_wiki_update_confirm() async throws {
        let out = try Self.outputDirectory()
        let (store, _, window) = try await updateSheet(Self.withUpdates)
        store.openConfirmation(apps: ["photos"])
        try await waitFor("the confirmation's plan") { store.confirmation?.plan != nil }
        Self.fitHeight(window)
        try await settle(window, seconds: 1)
        try write(Self.picture(ofSheet: window), "update-confirm.png", to: out)
        let drawn = try Self.drawing(of: XCTUnwrap(window.contentView))
        try write(Self.cropped(drawn, to: NSRect(origin: .zero, size: Self.beyondSize)),
                  "home-beyond-confirm.png", to: out)
    }

    /// The update's progress, midway: Photos' tweak, get and build are done,
    /// its install on iPhone 15 Pro too, and iPad mini's is running.
    func test_wiki_update_progress() async throws {
        let out = try Self.outputDirectory()
        let (store, cli, window) = try await updateSheet(Self.updating)
        // Whatever happens below, the held update goes on and ends.
        addTeardownBlock { cli.release() }
        store.openConfirmation(apps: ["photos"])
        try await waitFor("the confirmation's plan") { store.confirmation?.plan != nil }
        XCTAssertTrue(store.confirm(), "premise: Update started the update")
        try await waitFor("iPhone 15 Pro's install done, and iPad mini's running") {
            guard let targets = store.progress?.rows.first(where: { $0.app == "photos" })?.targets else {
                return false
            }
            return targets.first(where: { $0.udid == Self.phone.udid })?.phase == .done
                && targets.first(where: { $0.udid == Self.pad.udid })?.phase == .installing
        }
        Self.fitHeight(window)
        try await settle(window, seconds: 1)
        try write(Self.picture(ofSheet: window), "update-progress.png", to: out)
        cli.release()
        try await waitFor("the update's end") { !store.isUpdating }
    }

    /// The device line with its Change menu open, over Photos' pane: both
    /// devices, the default checked, then Open default device settings. The
    /// menu opens where macOS opens a pull-down, its left edge on the
    /// button's, under Change beside the device's name; wherever it would
    /// hang past the window, the picture is transparent. The homepage's is
    /// the open menu whole, with Change and the end of the device line it
    /// hangs from.
    func test_wiki_device_bar_change() async throws {
        let out = try Self.outputDirectory()
        let fixture = Self.delivered
        let devices = try Self.deviceRecords(fixture.devices)

        let session = try await openMain(fixture, size: Self.wikiSize)
        let menu = try Self.changeMenu(in: session.window, devices: devices)
        print("ScreenshotTests: the Change menu's items came from \(menu.source)")
        let (open, menuRect) = try Self.withMenu(Self.picture(ofWindow: session.window), menu)
        let pane = try Self.paneRect(of: session.window)
        let right = max(pane.maxX, menuRect.maxX + 24)
        try write(Self.cropped(open, to: NSRect(x: pane.minX, y: pane.minY, width: right - pane.minX,
                                                height: menuRect.maxY + 24 - pane.minY), background: nil),
                  "device-bar-change.png", to: out)
        // The menu's 24 pt margin on its right, so its shadow ends inside
        // the crop; the three "Beyond" crops share one size, which leaves
        // the start of the device line outside it. Never left of the pane.
        let left = max(pane.minX, menuRect.maxX + 24 - Self.beyondSize.width)
        let top = Self.quietTop(in: open, xs: left...(left + Self.beyondSize.width - 4), preferred: pane.minY + 4,
                                reach: 4, height: Self.beyondSize.height)
        try write(Self.cropped(open, to: NSRect(x: left, y: top, width: Self.beyondSize.width,
                                                height: Self.beyondSize.height), background: nil),
                  "home-beyond-change.png", to: out)
    }

    /// Set Up LiveContainer for iPad mini, which has none: the paid side's
    /// Set Up, Developer Mode on, the LiveContainers and channel, and the
    /// steps on the device.
    func test_wiki_set_up_livecontainer() async throws {
        let out = try Self.outputDirectory()
        var fixture = Self.delivered
        var bare = Self.pad
        bare.liveContainer = false
        fixture.devices = [Self.phone, bare]
        let cli = try fakeCLI(fixture)
        let defaults = try scratchDefaults()
        let device = try XCTUnwrap(Self.deviceRecords(fixture.devices).first { $0.udid == bare.udid })
        let store = LiveContainerStore(runner: cli.runner, hold: TerminationHold(control: InertControl()))
        let settings = SettingsStore(runner: cli.runner)
        let info = DeviceInfoStore(runner: cli.runner)
        let sheet = SetUpLiveContainerSheet(
            device: device, store: store, settings: settings, deviceInfo: info, account: .paid,
            onOpenSettings: {}
        )
        .modifier(AppChrome(defaults: defaults))
        let window = Self.sheetWindow(sheet, width: 600, height: 680)
        try await waitFor("LiveContainer on the iPad, the settings and Developer Mode") {
            store.hasLoaded.contains(device.udid) && settings.settings != nil && info.info[device.udid] != nil
        }
        try await settle(window, seconds: 1)
        print("ScreenshotTests ran:\n" + cli.argv().joined(separator: "\n"))
        try write(Self.picture(ofSheet: window), "set-up-livecontainer.png", to: out)
    }

    /// iPhone 15 Pro's page: its stats, Developer Mode on (Photos is signed
    /// for development), its apps, and LiveContainer installed by Graft.
    func test_wiki_device_page() async throws {
        try await wikiShot(Self.devicePage, "device-page.png", selection: .device(Self.phone.udid))
    }

    // MARK: 2.6's

    /// Living Room's page (2.6): its model, tvOS version, Developer Mode, that
    /// it answers, when Graft last reached it, that the developer account has
    /// it, its UDID, the Apple TV apps Graft installed on it, and Copy UDID and
    /// Forget This Apple TV….
    func test_wiki_apple_tv_page() async throws {
        try await wikiShot(Self.appleTVPage, "apple-tv-page.png", selection: .device(Self.livingRoom.udid))
    }

    /// Add Apple TV…'s sheet (2.6), asking for the PIN Living Room shows.
    func test_wiki_apple_tv_pairing() async throws {
        let out = try Self.outputDirectory()
        let cli = try fakeCLI(Self.appleTVPage)
        let defaults = try scratchDefaults()
        let store = AppleTVStore(runner: cli.runner)
        let settings = SettingsStore(runner: cli.runner)
        let root = AddAppleTVSheet(store: store, settings: settings)
            .modifier(AppChrome(defaults: defaults))
        let window = Self.sheetWindow(root, width: 560)
        try await waitFor("Living Room's PIN asked for") { store.pairing == .needsPIN(tv: Self.livingRoom.name) }
        try await settle(window, seconds: 1)
        Self.fitHeight(window)
        try await settle(window, seconds: 0.5)
        try write(Self.picture(ofSheet: window), "apple-tv-pairing.png", to: out)
        store.cancelPairing()
    }

    /// A tvOS App Development profile's placeholder path.
    private static let tvosProfile = "/signing/tvos-development.mobileprovision"

    /// Settings › Apple TV (2.6), the card on its own in a pane's margins: a
    /// paid account, Living Room paired, so the Default Apple TV row shows
    /// (Ask each time), and a tvOS profile chosen.
    func test_wiki_apple_tv_settings() async throws {
        let out = try Self.outputDirectory()
        var fixture = Self.appleTVPage
        fixture.tvosProfile = Self.tvosProfile
        let cli = try fakeCLI(fixture)
        let defaults = try scratchDefaults()
        let settings = SettingsStore(runner: cli.runner)
        settings.announce = { _ in }
        _ = try await settings.loadSettings()
        // What the Settings pane does as it opens: the fields show the draft.
        settings.reseedDraftIfIdle()
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        let card = AppleTVSettingsSection(store: settings, devicesStore: devices, account: .paid,
                                          onAddAppleTV: {})
            .padding(Metrics.paneGutter)
            .background(Palette.bg)
            .modifier(AppChrome(defaults: defaults))
        let window = Self.sheetWindow(card, width: 640)
        try await settle(window, seconds: 1)
        Self.fitHeight(window)
        try await settle(window, seconds: 0.5)
        try write(Self.drawing(of: XCTUnwrap(window.contentView)), "apple-tv-settings.png", to: out)

        // What the picture shows: the card's button and both of its rows.
        try AccessibilityTree.requireServed()
        let nodes = try AccessibilityTree.nodes(in: window)
        XCTAssertTrue(nodes.contains {
            $0.role == kAXButtonRole && $0.name == AppleTVSettingsSection.addLabel && $0.enabled != false
        }, "no Add Apple TV…")
        XCTAssertTrue(nodes.contains {
            $0.role == kAXStaticTextRole
                && (($0.value as? String) ?? "").caseInsensitiveCompare("Default Apple TV") == .orderedSame
        }, "no Default Apple TV row: Living Room isn't paired")
        XCTAssertTrue(nodes.contains { $0.role == kAXTextFieldRole && ($0.value as? String) == Self.tvosProfile },
                      "no tvOS profile chosen")
    }

    /// Settings with the Apple TV section in view, on a paid account and on a
    /// free one (opt-in pictures for review, not for the wiki): Living Room
    /// paired and a tvOS profile chosen in both. Free: the row is grayed out,
    /// "Needs a paid Apple Developer account." under the account row, and no
    /// tvOS profile: Xcode makes a free Apple ID's.
    func test_settings_apple_tv_paid_and_free() async throws {
        let out = try Self.outputDirectory()
        for (account, name) in [(AccountMode.paid, "settings-apple-tv-paid.png"),
                                (AccountMode.free, "settings-apple-tv-free.png")] {
            var fixture = Self.appleTVPage
            fixture.tvosProfile = Self.tvosProfile
            let cli = try fakeCLI(fixture)
            let defaults = try scratchDefaults()
            let settings = SettingsStore(runner: cli.runner)
            settings.announce = { _ in }
            _ = try await settings.loadSettings()
            let devices = DevicesStore(runner: cli.runner)
            devices.announce = { _ in }
            _ = try await devices.load()
            let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
            let view = SettingsView(store: settings, devicesStore: devices, appStore: appStore,
                                    account: account, onAddAppleTV: {})
                .modifier(AppChrome(defaults: defaults))
            let window = Self.sheetWindow(view, width: 940, height: 2400)
            try await settle(window, seconds: 1.5)
            let drawn = try Self.drawing(of: XCTUnwrap(window.contentView))
            let end = Self.contentEnd(of: drawn)

            try AccessibilityTree.requireServed()
            let nodes = try AccessibilityTree.nodes(in: window)
            let title = try XCTUnwrap(nodes.first {
                (($0.value as? String) ?? $0.name).caseInsensitiveCompare(AppleTVSettingsSection.sectionTitle)
                    == .orderedSame
            }, "no Apple TV section title")
            // The section, with the tail of Jailbreak above it.
            let from = max(0, try Self.axFrame(title, in: window).minY - Metrics.paneGutter - 90)
            try write(Self.cropped(drawn, to: NSRect(x: 0, y: from, width: drawn.size.width, height: end - from)),
                      name, to: out)

            // What the picture shows.
            let button = try XCTUnwrap(nodes.first {
                $0.role == kAXButtonRole && $0.name == AppleTVSettingsSection.addLabel
            }, "no Add Apple TV…")
            let reason = nodes.contains {
                (($0.value as? String) ?? "") == PaidOnly.settings
            }
            XCTAssertEqual(nodes.contains { $0.role == kAXTextFieldRole && ($0.value as? String) == Self.tvosProfile },
                           account == .paid, "the tvOS profile shown on a paid account only (\(account))")
            switch account {
            case .paid:
                XCTAssertTrue(button.enabled != false, "paid: Add Apple TV… is disabled")
                XCTAssertFalse(reason, "paid: the paid-account line shows")
            case .free:
                XCTAssertTrue(button.enabled == false, "free: Add Apple TV… is enabled")
                XCTAssertTrue(reason, "free: no \"\(PaidOnly.settings)\" line")
            }
        }
    }

    /// Get an older version…'s sheet, with Photos held at 1.2.0, the older of
    /// two builds of that number: "1.2.0 (build 1 of 2)", held and staged.
    /// Then Photos' page, where the IPA section's App Store line says
    /// it in words: "Held at 1.2.0 (build 1 of 2) · newest 1.4.0". The
    /// homepage's "beyond" strip has the sheet's rows, 1.4.0 to 1.0.0, the
    /// two builds of 1.2.0 in the middle.
    func test_wiki_versions_held() async throws {
        let out = try Self.outputDirectory()
        let fixture = Self.held
        let cli = try fakeCLI(fixture)
        let defaults = try scratchDefaults()
        let store = AppStoreVersionsStore(runner: cli.runner)
        let sheet = AppStoreVersionsSheet(
            app: "photos", held: "1.2.0", heldId: "800201", displayName: "Photos", store: store,
            getBlockedReason: nil, onGet: { _ in }
        )
        .modifier(AppChrome(defaults: defaults))
        let window = Self.sheetWindow(sheet, width: 520, height: 540)
        try await waitFor("the versions") { store.phase == .loaded }
        try await settle(window, seconds: 1)
        try write(Self.picture(ofSheet: window), "versions-held.png", to: out)
        let rows = try Self.drawing(of: XCTUnwrap(window.contentView))
        let first = Self.quietTop(in: rows, xs: 20...500, preferred: 149, reach: 4, height: Self.beyondSize.height)
        try write(Self.cropped(rows, to: NSRect(x: 0, y: first, width: Self.beyondSize.width,
                                                height: Self.beyondSize.height)),
                  "home-beyond-held.png", to: out)

        // The pane's line, found through the accessibility tree.
        try AccessibilityTree.requireServed()
        let session = try await openMain(fixture, size: Self.wikiSize)
        let nodes = try AccessibilityTree.nodes(in: session.window)
        func frame(_ what: String, _ matches: (AccessibilityTree.Node) -> Bool) throws -> NSRect {
            guard let node = nodes.first(where: matches) else {
                throw NotReady(description: "no \(what) among: "
                               + nodes.map { "\($0.role) \($0.name) \(($0.value as? String) ?? "")" }.joined(separator: " | "))
            }
            return try Self.axFrame(node, in: session.window)
        }
        func text(_ node: AccessibilityTree.Node) -> String { (node.value as? String) ?? node.name }
        let title = try frame("the IPA section's title") {
            text($0).caseInsensitiveCompare(AppDetailView.ipaTitle) == .orderedSame
        }
        let line = try frame("the held line") { text($0).hasPrefix("Held at 1.2.0") }
        let pane = try Self.paneRect(of: session.window)
        let picture = try Self.picture(ofWindow: session.window)
        let top = title.minY - 16
        try write(Self.cropped(picture, to: NSRect(x: pane.minX, y: top, width: pane.width,
                                                   height: line.maxY + 20 - top)),
                  "held-line.png", to: out)
    }

    /// Help › What's New…: the changelog this copy carries, opened on the
    /// latest release, as the window first shows it; then scrolled to that
    /// release's end, where Show earlier releases is.
    func test_wiki_whats_new() async throws {
        let out = try Self.outputDirectory()
        let changelog = try XCTUnwrap(Changelog.bundled, "the test host carries no CHANGELOG.md")
        let defaults = try scratchDefaults()
        let view = WhatsNewView(changelog: changelog, store: WhatsNewStore(), open: { _ in })
            .modifier(AppChrome(defaults: defaults))
        // `GraftApp`'s `Window`, at its default size.
        let window = Self.plainWindow(view, size: NSSize(width: 680, height: 720), title: WhatsNew.windowTitle)
        try await settle(window, seconds: 1)
        try write(Self.picture(ofPlainWindow: window), "whats-new.png", to: out)
        try Self.scrollToEnd(in: window)
        try await settle(window, seconds: 0.5)
        try write(Self.picture(ofPlainWindow: window), "whats-new-earlier.png", to: out)
    }

    /// A wiki picture of the main window, shrunk to the wiki's size. Returns
    /// the @2x picture and its window, for a crop.
    @discardableResult
    private func wikiShot(
        _ fixture: Fixture, _ name: String, selection: SidebarItem? = nil
    ) async throws -> (picture: NSBitmapImageRep, session: Session) {
        let out = try Self.outputDirectory()
        let session = try await openMain(fixture, size: Self.wikiSize, selection: selection)
        let picture = try Self.picture(ofWindow: session.window)
        try write(Self.scaled(picture, width: 1600, height: 1040), name, to: out)
        return (picture, session)
    }

    // MARK: The homepage's

    /// Add App's Search, with placeholder results and the first one picked.
    /// Written whole for the website and the wiki, and its top for the
    /// homepage's first step.
    func test_add_app_search() async throws {
        let out = try Self.outputDirectory()
        let cli = try fakeCLI(Self.addAppSearch)
        let defaults = try scratchDefaults()
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let root = AddAppSheet(store: store, appStore: appStore)
            .modifier(AppChrome(defaults: defaults))
        let window = Self.sheetWindow(root, width: 480)
        try await settle(window, seconds: 0.5)

        // The sheet resets the search as it appears, back to this Mac's region:
        // pin the store, so the picture doesn't depend on where it was taken.
        appStore.search.select(country: Self.searchCountry, term: "")
        // Typed, as a user would: into the field's editor, so the sheet's own
        // binding carries the term to the search.
        let field = try XCTUnwrap(Self.textFields(in: window.contentView).first, "the search field")
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView, "the field editor")
        editor.insertText(Self.searchTerm, replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitFor("the search results") {
            if case .results = appStore.search.state { return true }
            return false
        }
        // Return in the field picks the first result, which offers Get.
        editor.insertNewline(nil)
        try await waitFor("the App Store status for Get") { appStore.hasLoadedStatus }
        window.makeFirstResponder(nil)
        try await settle(window, seconds: 1)
        Self.fitHeight(window)
        try await settle(window, seconds: 0.5)
        print("ScreenshotTests ran:\n" + cli.argv().joined(separator: "\n"))

        let sheet = try Self.picture(ofSheet: window)
        try write(sheet, "graft-add-app-search.png", to: out)
        try write(sheet, "add-app-search.png", to: out)
        let drawn = try Self.drawing(of: XCTUnwrap(window.contentView))
        try write(Self.cropped(drawn, to: NSRect(x: 0, y: 0, width: drawn.size.width, height: Self.startHeight)),
                  "home-1-search.png", to: out)
    }

    /// The homepage's second and third steps, for Photos with iPhone 15 Pro
    /// plugged in: its pane with no IPA yet (the drop zone and Get latest
    /// from App Store), then, staged, Attach Tweaks with the library's three
    /// tweaks, example-tweak and another-tweak.dylib ticked: Attach 2.
    func test_home_no_ipa_and_attach_tweaks() async throws {
        try AccessibilityTree.requireServed()
        let out = try Self.outputDirectory()
        let empty = try await openMain(Self.journey(staged: false, tweaks: []), size: Self.wikiSize)
        try writePaneTop(Self.picture(ofWindow: empty.window), of: empty.window, "home-2-no-ipa.png")

        let fixture = Self.journey(staged: true, tweaks: [])
        let cli = try fakeCLI(fixture)
        let defaults = try scratchDefaults()
        let config = ConfigStore(runner: cli.runner, notify: { _ in }, hold: TerminationHold(control: InertControl()))
        let loaded = try await config.loadApps()
        let photos = try XCTUnwrap(loaded.first { $0.name == "photos" })
        let tweaks = TweaksStore(runner: cli.runner)
        let sheet = AttachTweaksSheet(store: config, app: photos, tweaksStore: tweaks)
            .modifier(AppChrome(defaults: defaults))
        let window = Self.sheetWindow(sheet, width: 480, height: 520)
        try await waitFor("the tweak library") { tweaks.tweaks.count == Self.libraryTweaks.count }
        try await settle(window, seconds: 0.5)
        window.makeKey()
        for tweak in Self.exampleTweaks {
            try Self.clickControl(named: tweak.name ?? tweak.filename, in: window)
            try await settle(window, seconds: 0.3)
        }
        try await settle(window, seconds: 0.5)
        let drawn = try Self.drawing(of: XCTUnwrap(window.contentView))
        try write(Self.cropped(drawn, to: NSRect(x: 0, y: 0, width: drawn.size.width, height: Self.startHeight)),
                  "home-3-tweaks.png", to: out)
    }

    /// The homepage's last two steps: Build & Install pressed for Photos,
    /// the build held injecting the tweaks (the header's "Adding tweaks…"), then
    /// let go: delivered, and the pane says where it went ("Sent to
    /// LiveContainer on iPhone 15 Pro…").
    func test_home_build_and_delivery() async throws {
        try AccessibilityTree.requireServed()
        _ = try Self.outputDirectory()
        let session = try await openMain(Self.building, size: Self.wikiSize)
        let cli = session.cli
        addTeardownBlock { cli.release() }
        session.window.makeKey()
        try clickButton(named: "Build & Install", in: session.window)
        XCTAssertEqual(session.config.buildingApp, "photos", "premise: the click started a build")
        try await waitFor("the build at cyan") { session.config.buildStage == "cyan" }
        try await settle(session.window, seconds: 1.5)
        try writePaneTop(Self.picture(ofWindow: session.window), of: session.window, "home-4-building.png")

        cli.release()
        try await waitFor("the build's end") { session.config.buildingApp == nil }
        try await waitFor("the build history read again") {
            cli.argv().filter { $0.contains("--builds-app") }.count >= 2
        }
        try await settle(session.window, seconds: 2)
        print("ScreenshotTests ran:\n" + cli.argv().joined(separator: "\n"))
        try writePaneTop(Self.picture(ofWindow: session.window), of: session.window, "home-5-delivered.png")
    }

    /// The pane's top `startHeight` points, the app's header first, moved
    /// a few points down where that keeps both edges off any text.
    private func writePaneTop(
        _ picture: NSBitmapImageRep, of window: NSWindow, _ name: String, height: CGFloat = startHeight
    ) throws {
        let out = try Self.outputDirectory()
        let pane = try Self.paneRect(of: window)
        let xs = pane.minX...(pane.maxX - 4)
        let top = Self.quietTop(in: picture, xs: xs, preferred: pane.minY + 4, reach: 4, height: height)
        let crop = try Self.cropped(picture, to: NSRect(x: pane.minX, y: top, width: pane.width, height: height))
        // No height keeps all five of "Start to finish" off their text: where
        // the bottom edge would slice a line, the crop ends above it, the
        // line's part below the last quiet row painted over with the pane.
        func quiet(_ y: CGFloat) -> Bool {
            let row = Int((y * Self.scale).rounded())
            return Self.isQuiet(picture, row: row, xs: xs) && Self.isQuiet(picture, row: row - 1, xs: xs)
        }
        if !quiet(top + height), let end = stride(from: top + height - 1, to: top + height - 40, by: -0.5)
            .first(where: quiet) {
            print("ScreenshotTests: \(name) ends at \(end - top) pt, above a line its edge would cut")
            try Self.paint(crop, below: end - top, like: Self.pixelColor(picture, at: NSPoint(x: pane.minX + 2, y: end)))
        }
        try write(crop, name, to: out)
    }

    /// The color of `rep`'s pixel at `point` (points, from its top left).
    private static func pixelColor(_ rep: NSBitmapImageRep, at point: NSPoint) throws -> NSColor {
        try XCTUnwrap(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)), "no pixel at \(point)")
    }

    /// `rep` from `y` (points, from its top) down, painted `color`.
    private static func paint(_ rep: NSBitmapImageRep, below y: CGFloat, like color: NSColor) throws {
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        color.setFill()
        NSRect(x: 0, y: 0, width: rep.size.width, height: rep.size.height - y).fill()
        context.flushGraphics()
    }

    // MARK: 2.4's

    /// The jailbroken iPhone of the Decrypt card's shots: iOS 16.5, a
    /// rootless jailbreak, the default device. Not hex, as `phone`'s.
    private static let jailbrokenPhone = PlaceholderDevice(
        udid: "0000XXXX-XXXXXXXXXXXXXX03", name: "iPhone XS", model: "iPhone11,2", isDefault: true,
        iosVersion: "16.5", jailbroken: true)

    /// A rootful one, on frida-server 16.2.1: Set up jailbreak dumping's
    /// untested deb.
    private static let rootfulPhone = PlaceholderDevice(
        udid: "0000XXXX-XXXXXXXXXXXXXX04", name: "iPhone 8", model: "iPhone10,1", isDefault: true,
        iosVersion: "16.7.10", jailbroken: true, decryptCheck: decryptRootful)

    /// `jailbrokenPhone`'s page, its `--decrypt-check` answering `decrypt`:
    /// `delivered`'s Forum and Photos only, so the Decrypt card is in the
    /// window. `switchOn`: Settings › Jailbreak's switch.
    private static func jailbreak(_ decrypt: String, switchOn: Bool = true) -> Fixture {
        var device = jailbrokenPhone
        device.decryptCheck = decrypt
        var fixture = Fixture(apps: delivered.apps.filter { ["forum", "photos"].contains($0.name) }, open: "forum",
                              devices: [device], tweaks: libraryTweaks)
        fixture.dumpSwitch = switchOn
        return fixture
    }

    /// A device page, once its jailbreak probe and, when the card shows, its
    /// decrypt check have answered.
    private func devicePage(_ fixture: Fixture, _ device: PlaceholderDevice, checks: Bool,
                            jit: Bool = false) async throws -> Session {
        let session = try await openMain(fixture, size: Self.wikiSize, selection: .device(device.udid), jit: jit)
        try await waitFor("the jailbreak probe") { session.cli.ran(" --jailbreak-probe ") }
        if checks {
            try await waitFor("the decrypt check") { session.cli.ran(" --decrypt-check ") }
        }
        try await settle(session.window, seconds: 1.5)
        return session
    }

    /// The Decrypt card on a jailbroken iPhone's page, Settings › Jailbreak
    /// on: Ready (the wiki's), Ready to try (bagbak, unproven against
    /// frida-server 17, with Set up…), and no root password stored (Set root
    /// password… under the first line).
    func test_decrypt_card() async throws {
        let out = try Self.outputDirectory()
        for (decrypt, name) in [(Self.decryptReady, "decrypt-card.png"),
                                (Self.decryptTryOnly, "decrypt-card-try.png"),
                                (Self.decryptNoPassword, "decrypt-card-no-password.png")] {
            let session = try await devicePage(Self.jailbreak(decrypt), Self.jailbrokenPhone, checks: true)
            try write(Self.scaled(Self.picture(ofWindow: session.window), width: 1600, height: 1040), name, to: out)
        }
    }

    /// The switch off, on a device that looks jailbroken: "This iPhone looks
    /// jailbroken." with Turn on dumping, over the card.
    func test_decrypt_offer() async throws {
        let out = try Self.outputDirectory()
        let session = try await devicePage(Self.jailbreak(Self.decryptReady, switchOn: false), Self.jailbrokenPhone,
                                           checks: true)
        try write(Self.scaled(Self.picture(ofWindow: session.window), width: 1600, height: 1040),
                  "decrypt-offer.png", to: out)
    }

    /// Set up jailbreak dumping: the rootless device on frida-server 17 (the
    /// wiki's), and the rootful one, its deb marked untested.
    func test_set_up_jailbreak_dumping() async throws {
        let out = try Self.outputDirectory()
        var rootless = Self.jailbrokenPhone
        rootless.decryptCheck = Self.decryptTryOnly
        for (device, name, height) in [(rootless, "set-up-jailbreak-dumping.png", 550.0),
                                       (Self.rootfulPhone, "set-up-jailbreak-dumping-rootful.png", 520.0)] {
            let cli = try fakeCLI(Fixture(apps: Self.delivered.apps, open: "forum", devices: [device]))
            let defaults = try scratchDefaults()
            let apps = DeviceAppsStore(runner: cli.runner, hold: TerminationHold(control: InertControl()))
            await apps.checkReadiness(udid: device.udid)
            XCTAssertNotNil(apps.readiness[device.udid], "premise: the check answered")
            let record = try XCTUnwrap(Self.deviceRecords([device]).first)
            let sheet = SetupJailbreakDumpingSheet(device: record, deviceApps: apps, onSetSSHPassword: {})
                .modifier(AppChrome(defaults: defaults))
            // As tall as its rows: the rows scroll, so the sheet has no
            // height of its own to fit.
            let window = Self.sheetWindow(sheet, width: 560, height: height)
            try await settle(window, seconds: 1)
            try write(Self.picture(ofSheet: window), name, to: out)
        }
    }

    /// The Decrypt card after a dump of Forum that left one extension out:
    /// the success line, and Add as app, Show in Finder and Save IPA… under
    /// it. The card alone, on the pane's background. For review; the docs
    /// don't use it.
    func test_decrypt_card_dumped() async throws {
        let out = try Self.outputDirectory()
        let dir = FileManager.default.temporaryDirectory.appending(path: "screenshot_dump_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let ipa = dir.appending(path: "com.example.forum_12.3.1.ipa")
        try Data("ipa".utf8).write(to: ipa)
        let end = #"{"type":"decrypt-end","bundle_id":"com.example.forum","version":"12.3.1","path":"\#(ipa.path)","binaries":4,"stripped":["Payload/Forum.app/PlugIns/ForumWidgets.appex"]}"#
        try (Self.decryptReady + "\n").write(to: dir.appending(path: "check.jsonl"), atomically: true, encoding: .utf8)
        try (end + "\n").write(to: dir.appending(path: "end.jsonl"), atomically: true, encoding: .utf8)
        let cli = try ScriptCLI("""
            case " $* " in
              *" --decrypt-check "*) /bin/cat '\(dir.path)/check.jsonl' ;;
              *" --decrypt-frontmost "*) /bin/cat '\(dir.path)/end.jsonl' ;;
            esac
            exit 0
            """, test: self)
        let device = Self.jailbrokenPhone
        let apps = DeviceAppsStore(runner: cli.runner, hold: TerminationHold(control: InertControl()))
        await apps.checkReadiness(udid: device.udid)
        XCTAssertNotNil(apps.readiness[device.udid], "premise: the check answered")
        await apps.decryptFrontmost(device: device.udid)
        XCTAssertEqual(apps.lastDecrypt?.path, ipa.path, "premise: the dump staged its IPA")
        let staged = try JSONDecoder().decode(StagedIPARecord.self, from: Data(stagedIPAStreamLine(
            bundleId: "com.example.forum", version: "12.3.1", displayName: "Forum", sizeBytes: 86_245_376
        ).utf8))
        let record = try XCTUnwrap(Self.deviceRecords([device]).first)
        let card = DeviceDecryptSection(
            device: record, deviceApps: apps, staged: ["com.example.forum": staged],
            configuredByBundleId: [:], onAdd: { _ in }
        )
        .padding(Metrics.paneGutter)
        .background(Palette.bg)
        .modifier(AppChrome(defaults: try scratchDefaults()))
        let window = Self.sheetWindow(card, width: 720)
        try await settle(window, seconds: 1.5)
        Self.fitHeight(window)
        try await settle(window, seconds: 0.3)
        try write(Self.picture(ofSheet: window), "decrypt-card-dumped.png", to: out)
    }

    /// Settings, whole, drawn in a window as tall as it is (D§6.3): Checks
    /// with an iPad that isn't in the profile and has Developer Mode off
    /// (Waiting), the App Store row for a sign-in another ipatool made, and
    /// Other with no TV paired. Then Checks, App Store and the Jailbreak
    /// dumping row on their own, cut at the titles and row labels the
    /// accessibility tree places: Jailbreak dumping's ends where Folders'
    /// begins.
    func test_settings() async throws {
        let out = try Self.outputDirectory()
        var fixture = Self.devicePage
        var pad = Self.pad
        pad.developerMode = false
        fixture.devices = [pad]
        fixture.checkRows = Self.preflightRows
        fixture.appStoreStatus = Self.anotherIpatoolsSignIn
        let cli = try fakeCLI(fixture)
        let defaults = try scratchDefaults()
        let settings = SettingsStore(runner: cli.runner)
        settings.announce = { _ in }
        _ = try await settings.loadSettings()
        try await settings.runChecks()
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let view = SettingsView(store: settings, devicesStore: devices, appStore: appStore, account: .paid,
                                onAddAppleTV: {})
            .modifier(AppChrome(defaults: defaults))
        // The wiki window's pane, and taller than all of Settings.
        let window = Self.sheetWindow(view, width: 940, height: 2400)
        try await waitFor("the App Store's status") { appStore.hasLoadedStatus }
        try await settle(window, seconds: 1.5)
        print("ScreenshotTests ran:\n" + cli.argv().joined(separator: "\n"))
        let drawn = try Self.drawing(of: XCTUnwrap(window.contentView))
        let end = Self.contentEnd(of: drawn)
        try write(Self.cropped(drawn, to: NSRect(x: 0, y: 0, width: drawn.size.width, height: end)),
                  "settings.png", to: out)

        try AccessibilityTree.requireServed()
        let nodes = try AccessibilityTree.nodes(in: window)
        func top(_ title: String) throws -> CGFloat {
            guard let node = nodes.first(where: {
                (($0.value as? String) ?? $0.name).caseInsensitiveCompare(title) == .orderedSame
            }) else {
                throw NotReady(description: "no section titled \(title) among: "
                               + nodes.compactMap { $0.value as? String }.joined(separator: " | "))
            }
            return try Self.axFrame(node, in: window).minY
        }
        let sections: [(String, String, String)] = [
            (SettingsView.checksTitle, SettingsView.accountTitle, "settings-preflight.png"),
            ("App Store", SettingsView.buildsTitle, "settings-app-store.png"),
            (JailbreakDumpingSection.sectionTitle, SettingsView.foldersLabel, "settings-jailbreak.png"),
        ]
        for (title, next, name) in sections {
            let from = max(0, try top(title) - Metrics.paneGutter)
            let to = try top(next) - 6
            try write(Self.cropped(drawn, to: NSRect(x: 0, y: from, width: drawn.size.width, height: to - from)),
                      name, to: out)
        }
    }

    /// How far down `rep` anything is drawn, in points: below it, only the
    /// background.
    private static func contentEnd(of rep: NSBitmapImageRep) -> CGFloat {
        var row = rep.pixelsHigh - 1
        while row > 0, isQuiet(rep, row: row, xs: 0...(rep.size.width - 1)) { row -= 1 }
        return min(rep.size.height, (CGFloat(row) / scale + Metrics.paneGutter).rounded(.up))
    }

    /// The build bar, under the app's header: "Sends to LiveContainer on
    /// iPhone 15 Pro" (Clips), "Installs on iPhone 15 Pro" (Photos,
    /// sideloaded), and Developer Mode off on that iPhone, said before the
    /// build.
    func test_build_bar() async throws {
        let out = try Self.outputDirectory()
        var off = Self.devicePage.opening("photos")
        off.devices = off.devices.map { (device: PlaceholderDevice) -> PlaceholderDevice in
            var copy = device
            if copy.udid == Self.phone.udid { copy.developerMode = false }
            return copy
        }
        for (fixture, name) in [(Self.delivered.opening("clips"), "bar-livecontainer.png"),
                                (Self.devicePage.opening("photos"), "bar-sideload.png"),
                                (off, "bar-developer-mode.png")] {
            let session = try await openMain(fixture, size: Self.wikiSize)
            try write(Self.scaled(Self.picture(ofWindow: session.window), width: 1600, height: 1040), name, to: out)
        }
    }

    /// The sidebar: Update chips on Clips and Photos under Update All (2),
    /// with two devices; then a new user's, with none connected.
    func test_sidebar() async throws {
        let out = try Self.outputDirectory()
        for (fixture, name) in [(Self.withUpdates, "sidebar-update-chip.png"),
                                (Self.newUser.opening("clips"), "sidebar-no-devices.png")] {
            let session = try await openMain(fixture, size: Self.wikiSize)
            let picture = try Self.picture(ofWindow: session.window)
            let pane = try Self.paneRect(of: session.window)
            try write(Self.cropped(picture, to: NSRect(x: 0, y: 0, width: pane.minX, height: picture.size.height),
                                   background: nil), name, to: out)
        }
    }

    /// The first run on a release build: Welcome on an Intel Mac, the
    /// account question, a free Apple ID's done screen, and the paid
    /// review, which says whether each connected device is in the profile.
    func test_first_run() async throws {
        let out = try Self.outputDirectory()
        let dir = FileManager.default.temporaryDirectory.appending(path: "screenshot_init_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try (Self.freeInit + "\n").write(to: dir.appending(path: "free.jsonl"), atomically: true, encoding: .utf8)
        try (Self.paidInit + "\n").write(to: dir.appending(path: "paid.jsonl"), atomically: true, encoding: .utf8)
        // The paid review reads the .p12's password from stdin.
        let script = try ScriptCLI("""
        case " $* " in
          *" --account free "*) /bin/cat '\(dir.path)/free.jsonl' ;;
          *" --account paid "*) /bin/cat > /dev/null; /bin/cat '\(dir.path)/paid.jsonl' ;;
        esac
        """, test: self)
        let defaults = try scratchDefaults()
        func screen(_ store: AccountSetupStore, _ mac: MacSupport = .appleSilicon) -> NSWindow {
            let view = SetupView(need: .config(path: "/tmp/example/config.yaml"), isChecking: false,
                                 onCheckAgain: {}, accountSetup: store, isRelease: true)
                .environment(\.macSupport, mac)
                .modifier(AppChrome(defaults: defaults))
            return Self.sheetWindow(view, width: 940, height: 600)
        }
        func shoot(_ window: NSWindow, _ name: String) async throws {
            try await settle(window, seconds: 1)
            let drawn = try Self.drawing(of: XCTUnwrap(window.contentView))
            try write(Self.cropped(drawn, to: NSRect(x: 0, y: 0, width: drawn.size.width,
                                                     height: Self.contentEnd(of: drawn))), name, to: out)
        }

        let intel = AccountSetupStore(runner: script.runner, hold: TerminationHold(control: InertControl()))
        try await shoot(screen(intel, .intel), "first-run-intel-welcome.png")

        let free = AccountSetupStore(runner: script.runner, hold: TerminationHold(control: InertControl()))
        let freeWindow = screen(free)
        free.begin()
        try await shoot(freeWindow, "first-run-question.png")
        await free.chooseFree()
        guard case .done = free.step else { throw NotReady(description: "the free setup didn't finish: \(free.step)") }
        try await shoot(freeWindow, "first-run-free-done.png")

        let paid = AccountSetupStore(runner: script.runner, hold: TerminationHold(control: InertControl()))
        let paidWindow = screen(paid)
        paid.begin()
        paid.choosePaid()
        paid.form.p12Path = "/signing/development.p12"
        paid.form.profilePath = "/signing/wildcard.mobileprovision"
        await paid.review()
        guard case .paidReview = paid.step else { throw NotReady(description: "no paid review: \(paid.step)") }
        try await shoot(paidWindow, "first-run-paid-review.png")
    }

    /// Help › Check for Updates… while it asks: "Checking for Graft
    /// updates…" at the bottom of the window.
    func test_checking_for_graft_updates() async throws {
        let out = try Self.outputDirectory()
        var fixture = Self.delivered
        fixture.holdsUpdateCheck = true
        let session = try await openMain(fixture, size: Self.wikiSize, graftUpdates: true)
        let cli = session.cli
        addTeardownBlock { cli.release() }
        let updates = try XCTUnwrap(session.updates)
        let asking = Task { await updates.checkNow() }
        try await waitFor("Check for Updates… asking") { updates.checkingByHand }
        try await settle(session.window, seconds: 1)
        try write(Self.scaled(Self.picture(ofWindow: session.window), width: 1600, height: 1040),
                  "checking-for-updates.png", to: out)
        // Down before the check answers: its answer is an alert on the window.
        session.window.orderOut(nil)
        session.window.contentViewController = nil
        cli.release()
        await asking.value
    }

    /// What's New on a short release (2.3.3, opened after an update from
    /// 2.3.2), sized to it; then Show earlier releases pressed, every
    /// release, the window grown.
    func test_whats_new_short_and_earlier() async throws {
        let out = try Self.outputDirectory()
        let changelog = try XCTUnwrap(Changelog.bundled, "the test host carries no CHANGELOG.md")
        let defaults = try scratchDefaults()
        let store = WhatsNewStore()
        store.show(.since(last: "2.3.2", current: "2.3.3"))
        let view = WhatsNewView(changelog: changelog, store: store, open: { _ in })
            .modifier(AppChrome(defaults: defaults))
        let window = Self.plainWindow(view, size: NSSize(width: 680, height: 720), title: WhatsNew.windowTitle)
        try await settle(window, seconds: 1.5)
        try write(Self.picture(ofPlainWindow: window), "whats-new-short.png", to: out)
        store.expand()
        try await settle(window, seconds: 1.5)
        // Down to where the short release ends and the one before it starts,
        // so the picture shows the earlier releases, not the newest again.
        try AccessibilityTree.requireServed()
        let nodes = try AccessibilityTree.nodes(in: window)
        let earlier = try XCTUnwrap(nodes.first { (($0.value as? String) ?? $0.name).hasPrefix("2.3.2 (") },
                                    "no 2.3.2 heading among the release notes")
        try Self.scroll(window, by: Self.axFrame(earlier, in: window).minY - 260)
        try await settle(window, seconds: 0.5)
        try write(Self.picture(ofPlainWindow: window), "whats-new-earlier-shown.png", to: out)
    }

    /// Add App's From URL and Manual.
    func test_add_app_url_and_manual() async throws {
        let out = try Self.outputDirectory()
        for (mode, name) in [(AddAppSheet.Mode.url, "add-app-url.png"), (.manual, "add-app-manual.png")] {
            let cli = try fakeCLI(Self.marketing)
            let defaults = try scratchDefaults()
            let store = ConfigStore(runner: cli.runner, notify: { _ in })
            let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
            let root = AddAppSheet(store: store, appStore: appStore, initialMode: mode)
                .modifier(AppChrome(defaults: defaults))
            let window = Self.sheetWindow(root, width: 480)
            try await settle(window, seconds: 1)
            Self.fitHeight(window)
            try await settle(window, seconds: 0.5)
            try write(Self.picture(ofSheet: window), name, to: out)
        }
    }

    /// Add App's From IPA: a read IPA, and an encrypted one on an Intel Mac.
    func test_add_app_from_ipa() async throws {
        let out = try Self.outputDirectory()
        let file = URL(fileURLWithPath: "/Users/x/Downloads/Example.ipa")
        let read = IPAInfoRecord(
            ok: true, path: file.path, filename: "Example.ipa", sizeBytes: 312_456_789,
            bundleId: "com.example.app", version: "21.16.2", displayName: "Example",
            nameSource: "display_name", suggestedName: "example", minimumIOS: "16.0",
            deviceFamily: ["iphone", "ipad"], encrypted: false
        )
        var encrypted = read
        encrypted.encrypted = true
        encrypted.decryptReady = false
        for (record, support, name) in [
            (read, MacSupport.appleSilicon, "add-app-from-ipa.png"),
            (encrypted, MacSupport.intel, "add-app-from-ipa-encrypted-intel.png"),
        ] {
            let cli = try fakeCLI(Self.marketing)
            let defaults = try scratchDefaults()
            let store = ConfigStore(runner: cli.runner, notify: { _ in })
            let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
            let root = AddAppSheet(store: store, appStore: appStore, initialMode: .fromIPA,
                                   initialOutcome: .show(.read(record, file)))
                .environment(\.macSupport, support)
                .modifier(AppChrome(defaults: defaults))
            let window = Self.sheetWindow(root, width: 480)
            try await settle(window, seconds: 1)
            Self.fitHeight(window)
            try await settle(window, seconds: 0.5)
            try write(Self.picture(ofSheet: window), name, to: out)
        }
    }

    /// Attach Tweaks with nothing in the library.
    func test_attach_tweaks_empty() async throws {
        let out = try Self.outputDirectory()
        var fixture = Self.journey(staged: true, tweaks: [])
        fixture.tweaks = []
        let cli = try fakeCLI(fixture)
        let defaults = try scratchDefaults()
        let config = ConfigStore(runner: cli.runner, notify: { _ in }, hold: TerminationHold(control: InertControl()))
        let loaded = try await config.loadApps()
        let photos = try XCTUnwrap(loaded.first { $0.name == "photos" })
        let tweaks = TweaksStore(runner: cli.runner)
        let sheet = AttachTweaksSheet(store: config, app: photos, tweaksStore: tweaks)
            .modifier(AppChrome(defaults: defaults))
        let window = Self.sheetWindow(sheet, width: 480, height: 520)
        try await waitFor("the tweak library read") { cli.ran(" --tweaks ") }
        try await settle(window, seconds: 1)
        try write(Self.picture(ofSheet: window), "attach-tweaks-empty.png", to: out)
    }

    // MARK: 2.4's half-online update marks (F1)

    /// `plan`, as a CLI that says which source it couldn't ask writes it:
    /// `store.lookup_failed`, and each attached tweak in `attached_tweaks`.
    private static func saying(_ plan: [String: Any], storeDown: Bool) -> [String: Any] {
        var plan = plan
        var store = plan["store"] as? [String: Any] ?? [:]
        store["lookup_failed"] = storeDown
        if storeDown, store["skipped_reason"] is NSNull { store["skipped_reason"] = CLIContract.Update.lookupFailed }
        plan["store"] = store
        let app = delivered.apps.first { $0.name == plan["app"] as? String }
        plan["attached_tweaks"] = (app?.tweaks ?? []).map { file -> [String: Any] in
            let tweak = libraryTweaks.first { $0.filename == file }
            return ["filename": file, "package_id": tweak?.name.map { "com.example.\($0)" } as Any? ?? NSNull(),
                    "version": tweak?.version as Any? ?? NSNull()]
        }
        return plan
    }

    /// Photos' plan: the App Store's 4.2.0 on both devices, unless it
    /// couldn't be asked now, and `tweaks`.
    private static func photosPlan(storeDown: Bool, tweaks: [[String: Any]] = [], store: String = "4.2.0")
        -> [String: Any] {
        let work = !storeDown || tweaks.contains { $0["to"] is String && !($0["unchecked"] as? Bool ?? false) }
        return saying(F.app("photos", displayName: "Photos", from: "4.1.0", to: storeDown ? nil : store,
                            tweaks: tweaks, install: work,
                            targets: [phone, pad].map { F.target($0.name, udid: $0.udid, install: work) }),
                      storeDown: storeDown)
    }

    /// Clips' plan: sample-tweak 2.0.0 → 2.1.0 on the iPhone, unless
    /// canister.me couldn't be asked now.
    private static func clipsPlan(storeDown: Bool, canisterDown: Bool, store: String? = nil,
                                  tweak given: [String: Any]? = nil) -> [String: Any] {
        let tweak = given ?? (canisterDown
            ? F.tweak("sample-tweak.deb", name: "sample-tweak", from: "2.0.0", to: nil, unchecked: true,
                      lookupFailed: true, staleIndex: false)
            : F.tweak("sample-tweak.deb", name: "sample-tweak", from: "2.0.0", to: "2.1.0", lookupFailed: false,
                      staleIndex: false))
        let work = (!storeDown && store != nil) || (tweak["to"] is String && !(tweak["unchecked"] as? Bool ?? false))
        return saying(F.app("clips", displayName: "Clips", from: "3.2.0", to: storeDown ? nil : store,
                            tweaks: [tweak], install: work,
                            targets: [F.target(phone.name, udid: phone.udid, install: work)]),
                      storeDown: storeDown)
    }

    /// Every app of `delivered`, F1's way: Photos and Clips as given, the
    /// others with nothing to do.
    private static func f1Plans(storeDown: Bool, photos: [String: Any], clips: [String: Any]) -> [[String: Any]] {
        delivered.apps.map { app -> [String: Any] in
            switch app.name {
            case "photos": return photos
            case "clips": return clips
            default: return saying(quietPlan(app, devices: [phone, pad]), storeDown: storeDown)
            }
        }
    }

    /// `--appstore-check`'s line for `name` while the App Store can't be asked,
    /// as the CLI says it offline: no store version, and the request's error.
    /// The pane's own check fails with the update check's.
    private static func storeUnreachable(_ name: String) -> String? {
        guard let app = delivered.apps.first(where: { $0.name == name }) else { return nil }
        let cached = app.staged ? "\"\(app.version)\"" : "null"
        return #"{"type":"appstore-version","app":"\#(app.name)","bundle_id":"\#(app.bundleId)","store_version":null,"cached_version":\#(cached),"update_available":false,"held_version":null,"setup_missing":null,"error":"iTunes lookup request failed: Failed to resolve 'itunes.apple.com'"}"#
    }

    /// The last online check: Photos' App Store 4.2.0 and Clips' sample-tweak.
    private static let f1Online = f1Plans(storeDown: false, photos: photosPlan(storeDown: false),
                                          clips: clipsPlan(storeDown: false, canisterDown: false))

    /// `delivered` with F1's online check, on `open`.
    private static func f1Fixture(_ open: String, full: [[String: Any]]? = nil,
                                  online: [[String: Any]] = ScreenshotTests.f1Online) -> Fixture {
        var fixture = delivered.opening(open)
        fixture.plans = online
        fixture.fullPlans = full
        return fixture
    }

    /// The sidebar after the online check, then a check by hand with one
    /// source down: Photos keeps the App Store's Update chip, or Clips keeps
    /// sample-tweak's. The window is on the kept app, with the sidebar wide
    /// enough for whole bundle ids beside the chips, and keeps its height;
    /// then its pane, cut below the update line's note that says which
    /// source it couldn't check.
    func test_f1_kept_chips() async throws {
        try AccessibilityTree.requireServed()
        let out = try Self.outputDirectory()
        let storeDown = Self.f1Plans(storeDown: true, photos: Self.photosPlan(storeDown: true),
                                     clips: Self.clipsPlan(storeDown: true, canisterDown: false))
        let canisterDown = Self.f1Plans(storeDown: false, photos: Self.photosPlan(storeDown: false),
                                        clips: Self.clipsPlan(storeDown: false, canisterDown: true))
        for (app, title, down, name) in [("photos", "Photos", storeDown, "f1-store-kept"),
                                         ("clips", "Clips", canisterDown, "f1-tweak-kept")] {
            var fixture = Self.f1Fixture(app)
            // The App Store down: the pane's own check of it fails too.
            if down.contains(where: { ($0["store"] as? [String: Any])?["lookup_failed"] as? Bool == true }) {
                fixture.versionLine = Self.storeUnreachable(app)
            }
            // Both checks before the window opens, so it lays out with them.
            func checks(_ cli: FakeCLI, _ appUpdates: AppUpdatesStore) async throws {
                await appUpdates.checkNow()
                try cli.answer("quick", [F.planLine(down, quick: true)])
                await appUpdates.checkNow()
            }
            let session = try await openMain(fixture, size: Self.wikiSize, sidebarWidth: 300, before: checks)
            let plan = try XCTUnwrap(session.appUpdates.plans[app])
            XCTAssertTrue(plan.showsUpdateChip, "premise: \(app) keeps its chip")
            XCTAssertFalse(plan.isActionable, "premise: only a kept answer")
            let note = try XCTUnwrap(AppUpdateText.paneLine(plan, title: title)?.notes.first,
                                     "\(app)'s line says which source it couldn't check")
            try await settle(session.window, seconds: 1)
            XCTAssertEqual(session.window.frame.height, Self.wikiSize.height, "the window keeps its height")
            let picture = try Self.picture(ofWindow: session.window)
            try write(Self.scaled(picture, width: 1600, height: 1040), name + "-chip.png", to: out)

            let nodes = try AccessibilityTree.nodes(in: session.window)
            let shown = try XCTUnwrap(nodes.first { ($0.value as? String) == note }, "the note, on the pane")
            let below = try Self.axFrame(shown, in: session.window).maxY + Metrics.innerPadding
            let pane = try Self.paneRect(of: session.window)
            try write(Self.cropped(picture, to: NSRect(x: pane.minX, y: pane.minY, width: pane.width,
                                                       height: (below - pane.minY).rounded())),
                      name + "-pane-line.png", to: out)
        }
    }

    /// The update sheet, F1's way, after the online check: `full`, the
    /// confirmation's plan, for `apps`.
    private func f1Sheet(_ apps: [String], full: [[String: Any]], online: [[String: Any]] = ScreenshotTests.f1Online,
                         _ name: String) async throws {
        let out = try Self.outputDirectory()
        let (store, _, window) = try await updateSheet(Self.f1Fixture(apps[0], full: full, online: online))
        store.announce = { _ in }
        await store.checkNow()
        store.openConfirmation(apps: apps)
        try await waitFor("the confirmation's plan") { store.confirmation?.plan != nil }
        Self.fitHeight(window)
        try await settle(window, seconds: 1)
        print("ScreenshotTests: \(name): note \(store.confirmation?.offlineNote ?? store.confirmation?.sourceNote ?? "none"), "
              + "runs \(store.confirmation?.runnable ?? [])")
        try write(Self.picture(ofSheet: window), name, to: out)
    }

    /// Its three notes: the App Store down (Photos, kept only: Done),
    /// canister.me down (Clips, kept only: Done), and both.
    func test_f1_sheet_notes() async throws {
        try await f1Sheet(["photos"], full: [Self.photosPlan(storeDown: true)], "f1-sheet-store.png")
        try await f1Sheet(["clips"], full: [Self.clipsPlan(storeDown: false, canisterDown: true)],
                          "f1-sheet-canister.png")
        try await f1Sheet(["photos", "clips"],
                          full: [Self.photosPlan(storeDown: true), Self.clipsPlan(storeDown: true, canisterDown: true)],
                          "f1-sheet-both.png")
    }

    /// The kept App Store change beside work of its own, example-tweak's
    /// update, which runs: Update.
    func test_f1_kept_beside_work() async throws {
        let tweak = F.tweak("example-tweak.deb", name: "example-tweak", from: "1.0.0", to: "1.1.0",
                            lookupFailed: false, staleIndex: false)
        let online = Self.f1Plans(storeDown: false, photos: Self.photosPlan(storeDown: false, tweaks: [tweak]),
                             clips: Self.clipsPlan(storeDown: false, canisterDown: false))
        try await f1Sheet(["photos"], full: [Self.photosPlan(storeDown: true, tweaks: [tweak])], online: online,
                          "f1-sheet-kept-beside-work.png")
    }

    /// Rows with a tweak canister.me answered unusably for, and one whose
    /// repo index is over a day old.
    func test_f1_unchecked_reasons() async throws {
        let gone = F.tweak("example-tweak.deb", name: "example-tweak", from: "1.0.0", to: nil, unchecked: true,
                           lookupFailed: false, staleIndex: false,
                           lookupError: "canister.me no longer has the repository repo.example.com")
        let stale = F.tweak("sample-tweak.deb", name: "sample-tweak", from: "2.0.0", to: nil, unchecked: true,
                            lookupFailed: false, staleIndex: true)
        let plans = Self.f1Plans(storeDown: false, photos: Self.photosPlan(storeDown: false, tweaks: [gone]),
                            clips: Self.clipsPlan(storeDown: false, canisterDown: false, store: "3.3.0", tweak: stale))
        let full = plans.filter { ["photos", "clips"].contains($0["app"] as? String) }
        try await f1Sheet(["photos", "clips"], full: full, online: plans, "f1-sheet-unchecked-reasons.png")
    }

    /// Settings › Updates' Check for updates now, the App Store down: which
    /// source it couldn't check, then what the merged plans show.
    func test_f1_check_now() async throws {
        let out = try Self.outputDirectory()
        let (store, cli, _) = try await updateSheet(Self.f1Fixture("photos"))
        store.announce = { _ in }
        await store.checkNow()
        try cli.answer("quick", [F.planLine(Self.f1Plans(storeDown: true, photos: Self.photosPlan(storeDown: true),
                                                    clips: Self.clipsPlan(storeDown: true, canisterDown: false)),
                                            quick: true)])
        await store.checkNow()
        print("ScreenshotTests: Check for updates now said: \(store.checkResult?.message ?? "nothing")")
        let defaults = try scratchDefaults()
        let toggle = AppUpdatesToggle(store: store)
            .padding(.horizontal, Metrics.cardPadding).padding(.vertical, Metrics.innerPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
            .padding(Metrics.paneGutter)
            .frame(width: 940)
            .background(Palette.bg)
            .modifier(AppChrome(defaults: defaults))
        let window = Self.sheetWindow(toggle, width: 940)
        try await settle(window, seconds: 1)
        try write(Self.drawing(of: XCTUnwrap(window.contentView)), "f1-check-now.png", to: out)
    }

    // MARK: 2.5's

    /// Edit App's groups (D§6.4), for the wiki. The form scrolls
    /// (`EditAppSheet.formMaxHeight`), so each is scrolled to what it shows:
    /// a LiveContainer app from the Modifications heading (Files locked with
    /// its tag, the Compatibility Mode tag), and the same app as Sideload at
    /// the form's end (the entitlements line).
    func test_wiki_edit_app_advanced() async throws {
        let out = try Self.outputDirectory()
        let cli = try fakeCLI(Fixture(apps: Self.delivered.apps, open: "forum"))
        let defaults = try scratchDefaults()
        for (delivery, name) in [(DeliveryMode.livecontainer, "edit-app-advanced-livecontainer.png"),
                                 (.sideload, "edit-app-advanced-sideload.png")] {
            let line = #"{"type":"app","name":"forum","bundle_id":"com.example.forum","preferred_version":"latest","tweaks":[],"display_name":"Forum","delivery":"\#(delivery.rawValue)","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6,"account":"paid","lc_bundle_id":null,"store_country":"US","app_version":"99.0","minimum_ios":"15.0","icon":null,"info_plist":{"UIRequiresFullScreen":true,"UIDeviceFamily":[1,2]},"export_entitlements":{},"remove_watch_app":true,"enable_documents":\#(delivery == .sideload),"export_fakesign":false,"thin":false}"#
            guard case let .app(app) = try BuildEvent.decode(line: line) else { return XCTFail("not an app") }
            let sheet = EditAppSheet(
                app: app, store: ConfigStore(runner: cli.runner, notify: { _ in }),
                liveContainer: LiveContainerStore(runner: cli.runner), devices: DevicesStore(runner: cli.runner),
                settings: SettingsStore(runner: cli.runner), stagedVersion: "4.2.0", appIcon: nil, onClose: {}
            ).modifier(AppChrome(defaults: defaults))
            let window = Self.sheetWindow(sheet, width: 460, height: 900)
            try await settle(window, seconds: 1)
            if delivery == .sideload {
                try Self.scrollToEnd(in: window)
            } else {
                try AccessibilityTree.requireServed()
                let nodes = try AccessibilityTree.nodes(in: window)
                let heading = try XCTUnwrap(
                    nodes.first {
                        $0.name == AdvancedOptions.modificationsHeader
                            || ($0.value as? String) == AdvancedOptions.modificationsHeader
                    },
                    "no Modifications heading in the sheet")
                try Self.scroll(window, by: Self.axFrame(heading, in: window).minY - 110)
            }
            try await settle(window, seconds: 0.5)
            try write(Self.picture(ofSheet: window), name, to: out)
        }
    }

    /// Edit App B (D§6.4) in the states its review reads: a paid
    /// LiveContainer app from the top (General, Source, Installation), the
    /// same app on a free Apple ID, a Sideload app on a free Apple ID and on
    /// a paid one with no App Store Connect key, and an Apple TV app from the
    /// top and at the end. Not for the wiki: for reading the sheet against
    /// the spec and the mockup.
    func test_edit_app_b() async throws {
        let out = try Self.outputDirectory()
        let defaults = try scratchDefaults()
        func appLine(delivery: DeliveryMode, platform: String = "ios") -> String {
            #"{"type":"app","name":"forum","bundle_id":"com.example.forum","preferred_version":"latest","tweaks":[],"display_name":"Forum","delivery":"\#(delivery.rawValue)","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6,"lc_bundle_id":null,"store_country":"US","platform":"\#(platform)","app_version":"99.0","minimum_ios":"15.0","icon":null,"info_plist":{"UIRequiresFullScreen":true,"UIDeviceFamily":[1,2]},"export_entitlements":{},"remove_watch_app":true,"enable_documents":false,"export_fakesign":false,"thin":false}"#
        }
        let noKey = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c","signing_profile":"/p","signing_team_id":"T","app_store_connect":null}"#
        // The heading each is scrolled to, or nil for the top; "end" for the end.
        let shots: [(String, String, DeliveryMode, String, String?)] = [
            ("edit-app-b-livecontainer.png", "paid", .livecontainer, "ios", nil),
            ("edit-app-b-livecontainer-installation.png", "paid", .livecontainer, "ios", "Installation"),
            ("edit-app-b-free.png", "free", .livecontainer, "ios", "Installation"),
            ("edit-app-b-free-sideload.png", "free", .sideload, "ios", "Installation"),
            ("edit-app-b-sideload-no-key.png", "paid", .sideload, "ios", "Installation"),
            ("edit-app-b-appletv-top.png", "paid", .sideload, "tvos", nil),
            ("edit-app-b-appletv-end.png", "paid", .sideload, "tvos", "end"),
        ]
        for (name, account, delivery, platform, scrollTo) in shots {
            let store = try await accountTestStore([accountEventLine(account),
                                                    appLine(delivery: delivery, platform: platform)])
            let app = try XCTUnwrap(store.apps.first)
            let settings = SettingsStore(runner: accountTestShell)
            _ = try await settings.loadSettings(argsOverride: ["-c", "printf '%s\\n' '\(noKey)'"])
            let sheet = EditAppSheet(
                app: app, store: store, liveContainer: LiveContainerStore(runner: accountTestShell),
                devices: DevicesStore(runner: accountTestShell), settings: settings, stagedVersion: "4.2.0",
                appIcon: nil, onClose: {}, onOpenSettings: {}
            ).modifier(AppChrome(defaults: defaults))
            let window = Self.sheetWindow(sheet, width: 460, height: 900)
            try await settle(window, seconds: 1)
            if scrollTo == "end" {
                try Self.scrollToEnd(in: window)
            } else if let scrollTo {
                try AccessibilityTree.requireServed()
                let nodes = try AccessibilityTree.nodes(in: window)
                let heading = try XCTUnwrap(
                    nodes.first { $0.role == "AXHeading" && $0.name == scrollTo },
                    "no \(scrollTo) heading in the sheet")
                try Self.scroll(window, by: Self.axFrame(heading, in: window).minY - 110)
            }
            try await settle(window, seconds: 0.5)
            try write(Self.picture(ofSheet: window), name, to: out)
        }
    }

    // MARK: 2.5's Open with JIT

    private static func appRecords(_ apps: [PlaceholderApp]) -> [AppRecord] {
        listLines(apps).joined(separator: "\n").buildEvents().compactMap { event -> AppRecord? in
            if case let .app(record) = event { return record }
            return nil
        }
    }

    /// `apps` with Example and Sample in place of Photos and Clips, for Open
    /// with JIT's shots alone: Apple ships apps by those two names, and a
    /// sheet that says "Photos asks for JIT when it needs it" speaks for one
    /// (the release review's J5). Everything else about each app is kept.
    private static func jitRenamed(_ apps: [PlaceholderApp]) -> [PlaceholderApp] {
        let names = ["photos": ("example", "Example"), "clips": ("sample", "Sample")]
        return apps.map { app in
            guard let placeholder = names[app.name] else { return app }
            return PlaceholderApp(
                name: placeholder.0, displayName: placeholder.1, symbol: app.symbol, colors: app.colors, glyphSize: app.glyphSize,
                delivery: app.delivery, tweaks: app.tweaks, state: app.state, version: app.version,
                staged: app.staged, storeVersion: app.storeVersion, needsDeveloperMode: app.needsDeveloperMode,
                preferredVersion: app.preferredVersion)
        }
    }

    /// `delivered`'s apps, renamed (`jitRenamed`), with Example as Sideload:
    /// they're all in LiveContainer there, and Open with JIT's sheet differs
    /// between the two. Sample stays in LiveContainer.
    private static let jitApps: [PlaceholderApp] = jitRenamed(delivered.apps).map { app in
        var copy = app
        if copy.name == "example" { copy.delivery = "sideload" }
        return copy
    }

    /// A `--jit-check` line for `device`: iPhone 15 Pro on iOS 26.1, where
    /// apps must ask, the app's code asking the tested way, and no disk image
    /// set up yet.
    private static func jitCheck(_ device: PlaceholderDevice) -> String {
        JITStoreTests.checkLine(seen: #""legacy""#, tested: "true")
            .replacingOccurrences(of: JITStoreTests.udid, with: device.udid)
    }

    /// Open with JIT's sheet for an app installed directly: before it runs
    /// (the wiki's open-with-jit.png), waiting for the app to ask, and done;
    /// and a LiveContainer app's multitask steps (open-with-jit-livecontainer.png).
    func test_open_with_jit_sheet() async throws {
        let out = try Self.outputDirectory()
        let defaults = try scratchDefaults()
        let device = try XCTUnwrap(Self.deviceRecords([Self.phone]).first)
        let apps = Self.appRecords(Self.jitApps)
        let direct = try XCTUnwrap(apps.first { $0.delivery == .sideload }, "premise: Example is Sideload")
        XCTAssertEqual(direct.shownName, "Example", "premise: the one Sideload app is Example")
        let lc = try XCTUnwrap(apps.first { $0.name == "sample" && $0.delivery == .livecontainer },
                               "premise: Sample is in LiveContainer")
        let check = try JITStoreTests.record(Self.jitCheck(Self.phone))
        let cli = try ScriptCLI(":", test: self)
        let jit = JITStore(runner: cli.runner, hold: TerminationHold(control: InertControl()), announce: { _ in })
        var waiting = JITStore.Session(key: .init(app: direct.name, udid: device.udid),
                                       appName: direct.shownName, deviceName: device.name, livecontainer: false)
        waiting.phase = .waiting
        waiting.txm = true
        var done = waiting
        done.ending = .done
        let shots: [(String, JITStore.Session?, AppRecord)] = [
            ("open-with-jit.png", nil, direct), ("open-with-jit-waiting.png", waiting, direct),
            ("open-with-jit-done.png", done, direct), ("open-with-jit-livecontainer.png", nil, lc),
        ]
        for (name, session, app) in shots {
            jit.session = session
            let sheet = OpenWithJITSheet(store: jit, app: app, device: device, check: check)
                .modifier(AppChrome(defaults: defaults))
            // The sheet's own width (`OpenWithJITSheet.body`).
            let window = Self.sheetWindow(sheet, width: 520)
            try await settle(window, seconds: 0.5)
            try write(Self.picture(ofSheet: window), name, to: out)
        }
    }

    /// The device page's JIT section, on iOS 27 with the disk image Graft set
    /// up on Dec 6 and Remove (device-jit.png, D§6.2): iPhone 15 Pro with
    /// `delivered`'s Forum and Photos, Photos renamed
    /// Example (`jitRenamed`), so the section is in the window, as the
    /// Decrypt card's shots have it.
    func test_device_page_jit_section() async throws {
        let out = try Self.outputDirectory()
        var phone = Self.phone
        phone.iosVersion = "27.0"
        phone.jitCheck = JITStoreTests.checkLine(ios: "27.0", ddi: "mounted", persists: "until-removed",
                                                 ours: true, untested: true, setUpAt: "2026-12-06T18:00:00Z")
            .replacingOccurrences(of: JITStoreTests.udid, with: phone.udid)
        let apps = Self.jitRenamed(Self.delivered.apps).filter { ["forum", "example"].contains($0.name) }
        let fixture = Fixture(apps: apps, open: "forum", devices: [phone], tweaks: Self.libraryTweaks)
        let session = try await devicePage(fixture, phone, checks: false, jit: true)
        try await waitFor("the JIT check") { session.cli.ran(" --jit-check ") }
        try await waitFor("the JIT section's check") { session.jit?.check(app: nil, udid: phone.udid) != nil }
        try await settle(session.window, seconds: 1)
        try write(Self.scaled(Self.picture(ofWindow: session.window), width: 1600, height: 1040),
                  "device-jit.png", to: out)
    }

    /// For review: Example's pane at 1000 pt with Open with JIT in its header
    /// (open-with-jit-header.png), then with a hidden session waiting for the
    /// app, its one line under the header with Show and Stop
    /// (open-with-jit-pane-line.png).
    func test_open_with_jit_pane() async throws {
        let out = try Self.outputDirectory()
        var phone = Self.phone
        phone.jitCheck = Self.jitCheck(phone)
        let fixture = Fixture(apps: Self.jitApps, open: "example", devices: [phone], tweaks: Self.libraryTweaks)
        let session = try await openMain(fixture, size: NSSize(width: 1000, height: 700), jit: true)
        let jit = try XCTUnwrap(session.jit)
        try await waitFor("the app's JIT check") { jit.check(app: "example", udid: phone.udid) != nil }
        try await settle(session.window, seconds: 1)
        try write(Self.picture(ofWindow: session.window), "open-with-jit-header.png", to: out)

        var waiting = JITStore.Session(key: .init(app: "example", udid: phone.udid), appName: "Example",
                                       deviceName: phone.name, livecontainer: false)
        waiting.phase = .waiting
        waiting.txm = true
        waiting.hidden = true
        jit.session = waiting
        try await settle(session.window, seconds: 1)
        try write(Self.picture(ofWindow: session.window), "open-with-jit-pane-line.png", to: out)
        jit.session = nil
    }

    // MARK: 2.4's placeholder answers

    /// Settings › Preflight for a sideloaded app on iPad mini, which isn't
    /// in the profile and has Developer Mode off: `--check`'s rows, in its
    /// words (`preflight.py`).
    private static let preflightRows: [String] = [
        #"{"type":"preflight-check","name":"cyan","ok":true,"detail":"/Applications/Graft.app/Contents/Helpers/cyan (bundled)","source":"bundled"}"#,
        #"{"type":"preflight-check","name":"zsign","ok":true,"detail":"/Applications/Graft.app/Contents/Helpers/zsign (bundled)","source":"bundled"}"#,
        #"{"type":"preflight-check","name":"security","ok":true,"detail":"/usr/bin/security"}"#,
        #"{"type":"preflight-check","name":"signing.cert (.p12)","ok":true,"detail":"/signing/development.p12"}"#,
        #"{"type":"preflight-check","name":"signing.team_id","ok":true,"detail":"ABCDE12345"}"#,
        #"{"type":"preflight-check","name":".p12 password","ok":true,"detail":"keychain entry present","action_key":"set-p12-password"}"#,
        #"{"type":"preflight-check","name":"signing profile (.mobileprovision)","ok":true,"detail":"/signing/wildcard.mobileprovision"}"#,
        #"{"type":"preflight-check","name":"profile expiry","ok":true,"detail":"2027-06-01T12:00:00+00:00 (expires in 6 months)"}"#,
        #"{"type":"preflight-check","name":"connected ios device(s)","ok":true,"detail":"0000XXXX-XXXXXXXXXXXXXX02"}"#,
        #"{"type":"preflight-check","name":"device in provisioning profile","ok":false,"detail":"iPad mini isn't in this provisioning profile","hint":"add it at developer.apple.com › Devices, make a new profile, then use Replace certificate and profile… in Settings"}"#,
        #"{"type":"preflight-check","name":"Developer Mode","ok":false,"detail":"off on iPad mini","hint":"Turn on Developer Mode on your iPhone or iPad in Settings › Privacy & Security › Developer Mode, then restart it. If it isn't listed, use Build & Install on any app's page once to show it.","action_key":"developer-mode"}"#,
    ]

    /// Graft.app's own ipatool, which can't read a sign-in another ipatool
    /// made.
    private static let anotherIpatoolsSignIn = #"{"type":"appstore-status","ipatool":{"path":"/ipatool","present":true,"version":"2.8.0","signed_in":null,"warning":null,"email":null,"legacy_signin":true,"source":"bundled"},"unfairplay":{"path":"/unfairplay","present":true,"version":"v0.4.0","enrolled":true,"model_dir":"/model"},"setup_commands":[]}"#

    /// `graft --init --account free`'s answer, as the CLI gives it.
    private static let freeInit = #"{"type":"init-result","account":"free","config":"/tmp/example/config.yaml","change":"created","dry_run":false,"summary":"Set up for a free Apple ID: Graft builds your apps and puts them into LiveContainer.","team_id":null,"profile_name":null,"certificate":null,"device_count":null,"devices":[],"expires":null,"pinned":[],"sideloads":[],"steps":["Install LiveContainer with SideStore (https://sidestore.io) or iloader (https://github.com/nab138/iloader), using your free Apple ID. They refresh it every 7 days. LiveContainer's guide (https://livecontainer.github.io/docs/installation/lc_sidestore) has the LiveContainer+SideStore build, which uses one app slot for both.","In LiveContainer: Settings › Import Certificate from SideStore. iloader doesn't do this step. On iOS 26 and later, apps won't open until the certificate is imported."],"previous_team_id":null,"warnings":[],"connected":[]}"#

    /// The paid setup's review: a profile listing two devices, iPhone 15
    /// Pro among them and iPad mini, also connected, not.
    private static let paidInit = #"{"type":"init-result","account":"paid","config":"/tmp/example/config.yaml","change":"created","dry_run":true,"summary":"Set up for team ABCDE12345.","team_id":"ABCDE12345","profile_name":"Example Wildcard","certificate":"Apple Development: Example Developer (ABCDE12345)","device_count":2,"devices":["0000XXXX-XXXXXXXXXXXXXX01","0000XXXX-XXXXXXXXXXXXXX05"],"expires":"2027-06-01T12:00:00Z","pinned":[],"sideloads":[],"steps":[],"previous_team_id":null,"warnings":[],"connected":[{"udid":"0000XXXX-XXXXXXXXXXXXXX01","name":"iPhone 15 Pro","in_profile":true},{"udid":"0000XXXX-XXXXXXXXXXXXXX02","name":"iPad mini","in_profile":false}]}"#

    /// `graft --decrypt-check`'s answer in each state the shots show: from
    /// `decrypt_ready.check` itself, with every call to the device stubbed.
    /// Ready on frida-server 16.6.6, the app on screen; Ready to try with
    /// bagbak 5 on frida-server 17, with the steps to 16.6.6; no root
    /// password stored; and a rootful device on frida-server 16.2.1.
    private static let decryptReady = #"{"type":"decrypt-check","device":"0000XXXX-XXXXXXXXXXXXXX03","device_name":"iPhone XS","ready":true,"can_dump_from_list":true,"recommended_backend":"frida-ios-dump","frontmost_bundle_id":"com.example.forum","frontmost_name":"Forum","checks":[{"key":"frida","label":"frida","ok":true,"detail":"reachable, 112 processes","fix":null,"blocking":true,"reason":null},{"key":"ssh","label":"SSH login","ok":true,"detail":"SSH-2.0-OpenSSH_9.7, authenticated as root","fix":null,"blocking":true,"reason":null},{"key":"foreground","label":"App on screen","ok":true,"detail":"Forum (com.example.forum)","fix":null,"blocking":false,"reason":null}],"backends":[{"name":"frida-ios-dump","usable":true,"reason":null,"note":null,"proven":true},{"name":"bagbak","usable":false,"reason":"not installed","note":null,"proven":true}],"summary":"Ready","jailbreak_type":"rootless","frida_server_setup":null}"#
    private static let decryptTryOnly = #"{"type":"decrypt-check","device":"0000XXXX-XXXXXXXXXXXXXX03","device_name":"iPhone XS","ready":false,"can_dump_from_list":true,"recommended_backend":"bagbak","frontmost_bundle_id":null,"frontmost_name":null,"checks":[{"key":"frida","label":"frida","ok":false,"detail":"frida-server's major version differs from ours (we have 16.6.6)","fix":"This device runs frida-server 17. Graft is tested with 16.6.6: install it with Set up…, or try bagbak 5.x (untested).","blocking":true,"reason":null},{"key":"ssh","label":"SSH login","ok":true,"detail":"SSH-2.0-OpenSSH_9.7, authenticated as root","fix":null,"blocking":true,"reason":null},{"key":"foreground","label":"App on screen","ok":false,"detail":"can't be read without frida (see the frida check)","fix":"nothing to fix: Graft opens the app itself when you dump it","blocking":false,"reason":null}],"backends":[{"name":"frida-ios-dump","usable":false,"reason":"the device runs frida-server 17, and the frida-ios-dump Graft sets up speaks only frida 16","note":null,"proven":true},{"name":"bagbak","usable":true,"reason":null,"note":"untested against frida-server 17: it didn't dump on the device Graft was tested with. The tested setup is frida-server 16.6.6 with frida-ios-dump. frida-server answered in another major than frida-ios-dump's frida, so Graft couldn't check it further","proven":false}],"summary":"Ready to try with bagbak — untested against frida-server 17","jailbreak_type":"rootless","frida_server_setup":{"deb":"frida_16.6.6_iphoneos-arm64.deb","sha256":"2049b5a22f41997f253481788de0fc61d222de95b65383f1b321af9fb4b30a70","tested":true,"steps":["curl -fLO https://github.com/frida/frida/releases/download/16.6.6/frida_16.6.6_iphoneos-arm64.deb","echo '2049b5a22f41997f253481788de0fc61d222de95b65383f1b321af9fb4b30a70  frida_16.6.6_iphoneos-arm64.deb' | shasum -a 256 -c - && scp -o 'ProxyCommand=graft --usbmux-connect 0000XXXX-XXXXXXXXXXXXXX03 22' frida_16.6.6_iphoneos-arm64.deb root@device:/var/tmp/ && ssh -o 'ProxyCommand=graft --usbmux-connect 0000XXXX-XXXXXXXXXXXXXX03 22' root@device 'apt-mark unhold re.frida.server; dpkg -i /var/tmp/frida_16.6.6_iphoneos-arm64.deb && apt-mark hold re.frida.server && launchctl unload /var/jb/Library/LaunchDaemons/re.frida.server.plist; launchctl load /var/jb/Library/LaunchDaemons/re.frida.server.plist'"]}}"#
    private static let decryptNoPassword = #"{"type":"decrypt-check","device":"0000XXXX-XXXXXXXXXXXXXX03","device_name":"iPhone XS","ready":false,"can_dump_from_list":false,"recommended_backend":null,"frontmost_bundle_id":null,"frontmost_name":null,"checks":[{"key":"frida","label":"frida","ok":true,"detail":"reachable, 112 processes","fix":null,"blocking":true,"reason":null},{"key":"ssh","label":"SSH login","ok":false,"detail":"SSH-2.0-OpenSSH_9.7, but no root password is stored for it","fix":"set the device's root password with Set root password…, or set GRAFT_SSH_KEY to a key file. Graft never tries a password you didn't enter","blocking":true,"reason":"no_password"},{"key":"foreground","label":"App on screen","ok":false,"detail":"nothing on screen","fix":"unlock the device and open the app you want to decrypt","blocking":true,"reason":null}],"backends":[{"name":"frida-ios-dump","usable":false,"reason":"it pulls the app over SSH, and no root password is stored for the device","note":null,"proven":true},{"name":"bagbak","usable":false,"reason":"not installed","note":null,"proven":true}],"summary":"SSH-2.0-OpenSSH_9.7, but no root password is stored for it — no root password is stored: set it, or add a key","jailbreak_type":"rootless","frida_server_setup":null}"#
    private static let decryptRootful = #"{"type":"decrypt-check","device":"0000XXXX-XXXXXXXXXXXXXX04","device_name":"iPhone 8","ready":false,"can_dump_from_list":true,"recommended_backend":"frida-ios-dump","frontmost_bundle_id":null,"frontmost_name":null,"checks":[{"key":"frida","label":"frida","ok":true,"detail":"reachable, 98 processes","fix":null,"blocking":true,"reason":null},{"key":"ssh","label":"SSH login","ok":true,"detail":"SSH-2.0-OpenSSH_9.7, authenticated as root","fix":null,"blocking":true,"reason":null},{"key":"foreground","label":"App on screen","ok":false,"detail":"nothing on screen","fix":"nothing to fix: Graft opens the app itself when you dump it","blocking":false,"reason":null}],"backends":[{"name":"frida-ios-dump","usable":true,"reason":null,"note":null,"proven":true},{"name":"bagbak","usable":false,"reason":"not installed","note":null,"proven":true}],"summary":"Ready","jailbreak_type":"rootful","frida_server_setup":{"deb":"frida_16.6.6_iphoneos-arm.deb","sha256":"e0a58b8b050c895ddb76b09131917e7ecce9cbfa735e79370588952e308e8536","tested":false,"steps":["curl -fLO https://github.com/frida/frida/releases/download/16.6.6/frida_16.6.6_iphoneos-arm.deb","echo 'e0a58b8b050c895ddb76b09131917e7ecce9cbfa735e79370588952e308e8536  frida_16.6.6_iphoneos-arm.deb' | shasum -a 256 -c - && scp -o 'ProxyCommand=graft --usbmux-connect 0000XXXX-XXXXXXXXXXXXXX04 22' frida_16.6.6_iphoneos-arm.deb root@device:/var/tmp/ && ssh -o 'ProxyCommand=graft --usbmux-connect 0000XXXX-XXXXXXXXXXXXXX04 22' root@device 'apt-mark unhold re.frida.server; dpkg -i /var/tmp/frida_16.6.6_iphoneos-arm.deb && apt-mark hold re.frida.server && launchctl unload /Library/LaunchDaemons/re.frida.server.plist; launchctl load /Library/LaunchDaemons/re.frida.server.plist'"]}}"#


    // MARK: Hosting the main window

    /// A hosted `ContentView` and what drives it.
    private struct Session {
        let window: NSWindow
        let cli: FakeCLI
        let config: ConfigStore
        let appUpdates: AppUpdatesStore
        let updates: UpdateStore?
        /// Open with JIT's store, when the shot asked for one (`jit`).
        let jit: JITStore?
    }

    /// `ContentView` on `selection` (the fixture's open app by default), as
    /// `GraftApp` hosts it, with the update check on, once the pane has
    /// everything it loads and the check has answered. `graftUpdates`: with
    /// Graft's own update check, as Help › Check for Updates… has it. `jit`:
    /// with Open with JIT's store, as `GraftApp` hands it over; without it,
    /// no pane runs `--jit-check`, as every shot before 2.5's took them.
    private func openMain(
        _ fixture: Fixture, size: NSSize, selection: SidebarItem? = nil, graftUpdates: Bool = false,
        sidebarWidth: CGFloat? = nil, jit withJIT: Bool = false,
        before: ((FakeCLI, AppUpdatesStore) async throws -> Void)? = nil
    ) async throws -> Session {
        let cli = try fakeCLI(fixture)
        let defaults = try scratchDefaults()
        DumpSetting.set(fixture.dumpSwitch, defaults)
        let hold = TerminationHold(control: InertControl())
        let config = ConfigStore(runner: cli.runner, notify: { _ in }, hold: hold)
        let appUpdates = AppUpdatesStore(runner: cli.runner, config: config, defaults: defaults,
                                         now: Date.init, hold: hold)
        appUpdates.announce = { _ in }
        var updates: UpdateStore?
        if graftUpdates {
            let store = UpdateStore(runner: cli.runner, defaults: defaults, now: Date.init, appVersion: "2.4",
                                    open: { _ in }, updateLog: cli.dir.appending(path: "update.log"))
            store.announce = { _ in }
            updates = store
        }
        let jit = withJIT ? JITStore(runner: cli.runner, hold: hold, announce: { _ in }) : nil
        // What the app has already done before the window opens: a check
        // whose answer then lays out with the window, not after it.
        try await before?(cli, appUpdates)
        let shown = selection ?? .app(fixture.open)
        let root = ContentView(store: config, selection: shown, adminShell: NoAdminShell(), updates: updates,
                               appUpdates: appUpdates, jit: jit)
            .modifier(AppChrome(defaults: defaults))
            // The device poll runs only in the front window. This one draws as
            // the front window (`FrontWindow`) without the test host being
            // brought in front of whatever the Mac is doing.
            .environment(\.controlActiveState, .key)
        let window = Self.documentWindow(root, size: size)

        let loads = Self.loads(for: shown, fixture: fixture)
        let planned = fixture.plans?.count ?? fixture.apps.count
        do {
            try await waitFor("the app list") { config.apps.count == fixture.apps.count }
            try await waitFor("the pane's loads") { loads.allSatisfy(cli.ran) }
            try await waitFor("the update check") { appUpdates.plans.count == planned }
            if let sidebarWidth { try Self.widenSidebar(of: window, to: sidebarWidth) }
            try await settle(window, seconds: 2)
        } catch {
            print("ScreenshotTests ran, before it stopped:\n" + cli.argv().joined(separator: "\n"))
            throw error
        }
        print("ScreenshotTests ran:\n" + cli.argv().joined(separator: "\n"))
        return Session(window: window, cli: cli, config: config, appUpdates: appUpdates, updates: updates, jit: jit)
    }

    /// The sidebar dragged to `width`, within the 220–360 its column allows:
    /// wide enough for a bundle id beside an Update chip, which at the usual
    /// 260 is cut short in the middle.
    private static func widenSidebar(of window: NSWindow, to width: CGFloat) throws {
        let frameView = try XCTUnwrap(window.contentView?.superview, "the window's frame view")
        let split = try XCTUnwrap(descendants(of: frameView).compactMap { $0 as? NSSplitView }.first, "the split view")
        split.setPosition(width, ofDividerAt: 0)
        split.layoutSubtreeIfNeeded()
        print("ScreenshotTests: the sidebar is \(split.arrangedSubviews.first?.frame.width ?? 0) wide")
    }

    /// The commands a pane runs as it opens, as they appear in the argv
    /// (spaced, so `--devices` doesn't match `--devices-seen`).
    private static func loads(for selection: SidebarItem, fixture: Fixture) -> [String] {
        var loads = [" --devices ", " --artwork ", " --update "]
        switch selection {
        case let .app(name):
            loads += [" --cached-ipa ", " --appstore-check ", " --builds "]
            // The pane reads the tweak library only for an app with tweaks.
            if fixture.apps.contains(where: { $0.name == name && !$0.tweaks.isEmpty }) {
                loads.append(" --tweaks ")
            }
        case let .device(udid) where fixture.devices.contains(where: { $0.udid == udid && $0.appleTV }):
            // An Apple TV's page (2.6): what Graft installed there, and
            // whether Register is offered.
            loads += [" --delivery-state ", " --settings "]
        case .device:
            loads += [" --device-info ", " --delivery-state ", " --lc-status ", " --staged-ipas "]
        case .section(.tweaks):
            loads += [" --tweaks ", " --settings "]
        case .section:
            break
        }
        return loads
    }

    /// The update sheet in a window of its own, over a store whose app list
    /// is read.
    private func updateSheet(_ fixture: Fixture) async throws -> (AppUpdatesStore, FakeCLI, NSWindow) {
        let cli = try fakeCLI(fixture)
        let defaults = try scratchDefaults()
        let hold = TerminationHold(control: InertControl())
        let config = ConfigStore(runner: cli.runner, notify: { _ in }, hold: hold)
        _ = try await config.loadApps()
        let store = AppUpdatesStore(runner: cli.runner, config: config, defaults: defaults, now: Date.init, hold: hold)
        let sheet = AppUpdatesSheet(store: store, names: ContentView.displayNames(config.apps))
            .modifier(AppChrome(defaults: defaults))
        return (store, cli, Self.sheetWindow(sheet, width: 520))
    }

    private func write(_ png: Data, to url: URL) throws {
        try png.write(to: url)
        print("ScreenshotTests wrote \(url.path)")
    }

    private func write(_ rep: NSBitmapImageRep, _ name: String, to out: URL) throws {
        try write(Self.pngData(rep), to: out.appending(path: name))
    }

    /// Wait for `condition`, and fail the test *and stop it* if it never
    /// holds: `eventually` records the failure and carries on, and a run whose
    /// data never loaded would then write a picture of an empty window over a
    /// good one.
    private func waitFor(
        _ what: String, timeout: TimeInterval = 20, _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                throw NotReady(description: "\(what) never came within \(Int(timeout)) s, so no picture was written")
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private struct NotReady: Error, CustomStringConvertible {
        let description: String
    }

    /// Termination holds that hold nothing: a build or an update in a test
    /// mustn't change how the test host may be quit.
    private final class InertControl: TerminationControl, @unchecked Sendable {
        func disableSuddenTermination() {}
        func enableSuddenTermination() {}
        func disableAutomaticTermination(_ reason: String) {}
        func enableAutomaticTermination(_ reason: String) {}
    }

    // MARK: The stand-in CLI

    /// The stand-in `graft`, and the folder it answers from.
    private struct FakeCLI {
        let script: ScriptCLI
        let dir: URL

        var runner: CLIRunner { script.runner }

        func argv() -> [String] { script.argv() }

        /// Whether a command with `flag` (spaced) has run.
        func ran(_ flag: String) -> Bool {
            argv().contains { " \($0) ".contains(flag) }
        }

        /// Let a held build or update go on.
        func release() {
            FileManager.default.createFile(atPath: dir.appending(path: "go").path, contents: Data())
        }

        /// What the command answered from `name` says from now on: a plan
        /// read again after a source went down, say.
        func answer(_ name: String, _ lines: [String]) throws {
            try lines.map { $0 + "\n" }.joined()
                .write(to: dir.appending(path: "\(name).jsonl"), atomically: true, encoding: .utf8)
        }
    }

    /// A `graft` that answers every command the shots run from a file of
    /// canned events about `fixture`, and anything else with nothing.
    private func fakeCLI(_ fixture: Fixture) throws -> FakeCLI {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "screenshot_cli_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let icons = dir.appending(path: "icons")
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        for app in fixture.apps {
            try Self.iconPNG(app)
                .write(to: icons.appending(path: "\(app.bundleId).png"))
        }

        let responses = try Self.responses(fixture, icons: icons.path)
        for (name, lines) in responses {
            // An answer of no events is no output, not an empty line.
            try lines.map { $0 + "\n" }.joined()
                .write(to: dir.appending(path: "\(name).jsonl"), atomically: true, encoding: .utf8)
        }
        let r = dir.path
        func cat(_ name: String) -> String { #"/bin/cat '\#(r)/\#(name).jsonl'"# }
        // A held run waits for the test's `release`, a minute at most.
        let held = #"i=0; while [ ! -e '\#(r)/go' ] && [ "$i" -lt 600 ]; do /bin/sleep 0.1; i=$((i+1)); done"#
        // Most specific first: the quick plan before the full one before the
        // run, `--devices --brief` before `--devices`, a device's own
        // `--lc-status` before anyone's.
        var cases = [
            #"*" --update "*" --quick "*) \#(cat("quick")) ;;"#,
            #"*" --update "*" --plan "*) \#(cat("full")) ;;"#,
            fixture.update == nil
                ? #"*" --update "*) : ;;"#
                : #"*" --update "*) \#(cat("update-first")); \#(held); \#(cat("update-rest")) ;;"#,
            #"*" --brief "*) \#(cat("brief")) ;;"#,
            #"*" --pair-apple-tv "*) \#(cat("pair")); \#(held) ;;"#,
            fixture.holdsUpdateCheck ? #"*" --check-update "*) \#(held) ;;"# : #"*" --check-update "*) : ;;"#,
        ]
        for device in fixture.devices {
            cases.append(#"*" --jailbreak-probe "*" \#(device.udid) "*) \#(cat("probe-\(device.udid)")) ;;"#)
            cases.append(#"*" --decrypt-check "*" \#(device.udid) "*) \#(cat("decrypt-\(device.udid)")) ;;"#)
            cases.append(#"*" --jit-check "*" \#(device.udid) "*) \#(cat("jit-\(device.udid)")) ;;"#)
        }
        cases += [
            #"*" --devices "*) \#(cat("devices")) ;;"#,
            #"*" --list "*) \#(cat("list")) ;;"#,
            #"*" --check "*) \#(cat("check")) ;;"#,
            #"*" --artwork "*) \#(cat("artwork")) ;;"#,
            #"*" --cached-ipa "*) \#(cat("cached")) ;;"#,
            #"*" --appstore-check "*) \#(cat("version")) ;;"#,
            #"*" --appstore-status "*) \#(cat("status")) ;;"#,
            #"*" --appstore-search="*) /bin/sleep 0.2; \#(cat("search")) ;;"#,
            #"*" --appstore-versions "*) \#(cat("versions")) ;;"#,
            #"*" --builds "*) \#(cat("builds")) ;;"#,
            #"*" --tweaks "*) \#(cat("tweaks")) ;;"#,
        ]
        for device in fixture.devices {
            cases.append(#"*" --lc-status "*" \#(device.udid) "*) \#(cat("lc-\(device.udid)")) ;;"#)
            cases.append(#"*" --device-info "*" \#(device.udid) "*) \#(cat("info-\(device.udid)")) ;;"#)
        }
        cases += [
            #"*" --delivery-state "*) \#(cat("states")) ;;"#,
            #"*" --staged-ipas "*) \#(cat("staged")) ;;"#,
            #"*" --settings "*) \#(cat("settings")) ;;"#,
        ]
        if fixture.build != nil {
            // Build & Install of the open app, with no options. Once let go,
            // the list and the history say it was delivered, as the CLI would.
            cases.append(
                #"" --json \#(fixture.open) ") \#(cat("build-first")); \#(held); "#
                    + #"/bin/cp '\#(r)/list-after.jsonl' '\#(r)/list.jsonl'; "#
                    + #"/bin/cp '\#(r)/builds-after.jsonl' '\#(r)/builds.jsonl'; \#(cat("build-rest")) ;;"#
            )
        }
        let script = try ScriptCLI(
            "case \" $* \" in\n" + cases.map { "  " + $0 }.joined(separator: "\n") + "\nesac\nexit 0",
            test: self
        )
        return FakeCLI(script: script, dir: dir)
    }

    /// One file of JSON-Lines per command, in the shapes `CLIContractTests` and
    /// the decoders pin.
    private static func responses(_ fixture: Fixture, icons: String) throws -> [String: [String]] {
        let devices = fixture.devices
        let devicesEnd = #"{"type":"devices-end","count":\#(devices.count),"failed":0}"#
        var files: [String: [String]] = [:]
        files["devices"] = devices.map(deviceLine) + [devicesEnd]
        files["brief"] = devices.map {
            #"{"type":"device-brief","udid":"\#($0.udid)","connection_type":"\#($0.appleTV ? "Network" : "USB")"}"#
        } + [devicesEnd]
        // Add Apple TV…'s run, for the pairing sheet's picture: the first
        // TV found, and its PIN asked for.
        files["pair"] = devices.filter(\.appleTV).prefix(1).flatMap { tv in [
            #"{"type":"appletv-found","name":"\#(tv.name)","identifier":"EXAMPLE-PAIRING-ID"}"#,
            #"{"type":"appletv-pin","name":"\#(tv.name)"}"#,
        ] }
        for device in devices {
            files["lc-\(device.udid)"] = [liveContainerStatus(device)]
            files["info-\(device.udid)"] = [deviceInfo(device)]
            files["probe-\(device.udid)"] = probeLine(device)
            files["decrypt-\(device.udid)"] = device.decryptCheck.map { [$0] } ?? []
            files["jit-\(device.udid)"] = device.jitCheck.map { [$0] } ?? []
        }

        files["list"] = listLines(fixture.apps)
        files["states"] = fixture.apps.map(deliveryState)
        let rows = fixture.checkRows ?? []
        func passed(_ row: String) -> Bool { row.contains(#""ok":true"#) }
        files["check"] = rows + [#"{"type":"preflight-end","ok_count":\#(rows.filter(passed).count),"fail_count":\#(rows.filter { !passed($0) }.count),"account":"paid"}"#]
        files["artwork"] = fixture.apps.map {
            #"{"type":"artwork","bundle_id":"\#($0.bundleId)","path":"\#(icons)/\#($0.bundleId).png","source":"ipa","cached":false}"#
        }
        let staged = fixture.apps.filter(\.staged)
        files["staged"] = staged.map {
            stagedIPAStreamLine(bundleId: $0.bundleId, version: $0.version,
                                displayName: $0.displayName ?? $0.name, sizeBytes: 86_245_376)
        } + [stagedIPAsEndLine(staged.count)]

        // What the pane asks about the open app.
        let open = try XCTUnwrap(fixture.apps.first { $0.name == fixture.open }, "no placeholder app \(fixture.open)")
        let ipa = "\(open.bundleId)_\(open.version).ipa"
        // As the CLI says it: a missing IPA's event has no more fields, and
        // nothing staged counts as an update available. A staged one says
        // `--save-ipa` can save it, as 2.5.1's CLI does, so the page offers
        // Save IPA… on its IPA line.
        files["cached"] = [open.staged
            ? #"{"type":"cached-ipa","app":"\#(open.name)","exists":true,"bundle_id":"\#(open.bundleId)","version":"\#(open.version)","filename":"\#(ipa)","path":"/cache/\#(ipa)","size_bytes":86245376,"save_ipa":true}"#
            : #"{"type":"cached-ipa","app":"\#(open.name)","exists":false}"#]
        let store = open.storeVersion ?? open.version
        let cachedVersion = open.staged ? "\"\(open.version)\"" : "null"
        let newer = !open.staged || store != open.version
        files["version"] = [fixture.versionLine
            ?? #"{"type":"appstore-version","app":"\#(open.name)","bundle_id":"\#(open.bundleId)","store_version":"\#(store)","cached_version":\#(cachedVersion),"update_available":\#(newer),"error":null}"#]
        let target = devices.first(where: \.isDefault) ?? devices.first
        files["builds"] = fixture.hasBuild ? [buildRecord(open, udid: target?.udid, secondsAgo: 120)] : []
        files["tweaks"] = (fixture.tweaks ?? exampleTweaks).map { tweakLine($0, apps: fixture.apps) }

        let defaultDevice = devices.first(where: \.isDefault).map { "\"\($0.udid)\"" } ?? "null"
        let tvosProfile = fixture.tvosProfile.map { #","signing_tvos_profile":"\#($0)""# } ?? ""
        files["settings"] = [#"{"type":"settings","default_device_udid":\#(defaultDevice),"archive_keep":2,"signing_cert":"/signing/development.p12","signing_profile":"/signing/wildcard.mobileprovision","signing_team_id":"ABCDE12345"\#(tvosProfile),"app_store_connect":{"key_id":"EXAMPLEKEY","issuer_id":"00000000-0000-0000-0000-000000000000","key_file":"/keys/AuthKey_EXAMPLEKEY.p8","key_file_exists":true}}"#]
        files["status"] = fixture.appStoreStatus.map { [$0] } ?? [#"{"type":"appstore-status","ipatool":{"path":"/ipatool","present":true,"version":"2.8.0","signed_in":true,"warning":null,"email":"someone@example.com","legacy_signin":false,"source":"bundled"},"unfairplay":{"path":"/unfairplay","present":true,"version":"v0.4.0","enrolled":true,"model_dir":"/model"},"setup_commands":[]}"#]
        let found = [
            searchResult(1, "photos", "Example Photos", price: "0", formatted: "Free", icon: "\(icons)/com.example.photos.png"),
            searchResult(2, "clips", "Example Clips", price: "0", formatted: "Free", icon: "\(icons)/com.example.clips.png", configuredAs: "clips"),
            searchResult(3, "audio", "Example Audio", price: "0", formatted: "Free", icon: "\(icons)/com.example.audio.png"),
            searchResult(4, "video", "Example Video", price: "2.99", formatted: "$2.99", icon: "\(icons)/com.example.video.png"),
            searchResult(5, "forum", "Example Forum", price: "0", formatted: "Free", icon: "\(icons)/com.example.forum.png"),
        ].prefix(fixture.searchResults)
        files["search"] = found + [
            #"{"type":"appstore-search-end","term":"\#(searchTerm)","country":"\#(searchCountry)","count":\#(found.count)}"#,
        ]
        files["versions"] = fixture.versions ?? []

        let plans = fixture.plans ?? fixture.apps.map { quietPlan($0, devices: devices) }
        files["quick"] = [F.planLine(plans, quick: true)]
        files["full"] = [F.planLine(fixture.fullPlans ?? plans, quick: false)]

        if let build = fixture.build {
            files["build-first"] = build.first
            files["build-rest"] = build.rest
            files["list-after"] = listLines(fixture.apps.map { (original: PlaceholderApp) -> PlaceholderApp in
                guard original.name == fixture.open else { return original }
                var copy = original
                copy.state = "current"
                return copy
            })
            files["builds-after"] = [buildRecord(open, udid: target?.udid, secondsAgo: 0)]
        }
        if let update = fixture.update {
            files["update-first"] = update.first
            files["update-rest"] = update.rest
        }
        return files
    }

    /// `--list`: the account, each app, then each app's delivery state.
    private static func listLines(_ apps: [PlaceholderApp]) -> [String] {
        var lines = [#"{"type":"account","account":"paid"}"#]
        for app in apps {
            let tweaks = app.tweaks.map { "\"\($0)\"" }.joined(separator: ",")
            let displayName = app.displayName.map { "\"\($0)\"" } ?? "null"
            lines.append(#"{"type":"app","name":"\#(app.name)","bundle_id":"\#(app.bundleId)","preferred_version":"\#(app.preferredVersion)","tweaks":[\#(tweaks)],"display_name":\#(displayName),"delivery":"\#(app.delivery)","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6,"account":"paid","lc_bundle_id":null,"profile_override":null,"store_country":"US","needs_developer_mode":\#(app.needsDeveloperMode)\#(app.platform.map { #","platform":"\#($0)""# } ?? "")}"#)
        }
        return lines + apps.map(deliveryState)
    }

    private static func deliveryState(_ app: PlaceholderApp) -> String {
        let pushed = #""pushed_at":"\#(pushedAt())""#
        switch app.state {
        case "current":
            return #"{"type":"delivery-state","app":"\#(app.name)","kind":"current","summary":"Up to date with the last delivery.","reasons":[],\#(pushed)}"#
        case "stale":
            return #"{"type":"delivery-state","app":"\#(app.name)","kind":"stale","summary":"Changed since the last delivery.","reasons":["example-tweak.deb updated"],\#(pushed)}"#
        default:
            return #"{"type":"delivery-state","app":"\#(app.name)","kind":"never","summary":"Not sent to a device yet.","reasons":[],"pushed_at":null}"#
        }
    }

    /// An app's quick plan with nothing to do, as the CLI says it: on each
    /// device it was delivered to, current; never delivered, "not installed
    /// yet".
    private static func quietPlan(_ app: PlaceholderApp, devices: [PlaceholderDevice]) -> [String: Any] {
        if app.state == "never" || devices.isEmpty {
            return F.app(app.name, displayName: app.displayName, from: app.staged ? app.version : nil,
                         installSkipped: CLIContract.Update.notInstalledYet)
        }
        return F.app(app.name, displayName: app.displayName, from: app.version, install: false,
                     targets: devices.map { F.target($0.name, udid: $0.udid, delivery: app.delivery, install: false) })
    }

    private static func deviceLine(_ device: PlaceholderDevice) -> String {
        if device.appleTV {
            let model = device.modelName.map { #""\#($0)""# } ?? "null"
            let seen = device.lastSeen.map { #""\#($0)""# } ?? "null"
            let registered = device.registered.map { "\($0)" } ?? "null"
            return #"{"type":"device","udid":"\#(device.udid)","name":"\#(device.name)","model":"\#(device.model)","model_name":\#(model),"ios_version":null,"os_version":"\#(device.iosVersion)","connection_type":"Network","device_class":"appletv","reachable":\#(device.reachable),"livecontainer_bundle_id":null,"livecontainer_known":false,"is_default":\#(device.isDefault),"developer_mode":\#(device.developerMode ?? true),"last_seen":\#(seen),"registered":\#(registered)}"#
        }
        let liveContainer = device.liveContainer ? #""com.example.livecontainer""# : "null"
        let developerMode = device.developerMode.map { #","developer_mode":\#($0)"# } ?? ""
        return #"{"type":"device","udid":"\#(device.udid)","name":"\#(device.name)","model":"\#(device.model)","ios_version":"\#(device.iosVersion)","connection_type":"USB","livecontainer_bundle_id":\#(liveContainer),"livecontainer_known":true,"is_default":\#(device.isDefault)\#(developerMode)}"#
    }

    /// `--jailbreak-probe`'s answer for `device`, checked a moment ago, or
    /// nothing when it has none.
    private static func probeLine(_ device: PlaceholderDevice) -> [String] {
        guard let jailbroken = device.jailbroken else { return [] }
        let banner = jailbroken ? #""SSH-2.0-OpenSSH_9.7""# : "null"
        let at = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-5))
        return [#"{"type":"jailbreak-probe","device":"\#(device.udid)","ssh_banner":\#(banner),"jailbroken":\#(jailbroken),"reason":null,"checked_at":"\#(at)"}"#]
    }

    /// The devices as `--devices` describes them, for the views that take
    /// the records.
    private static func deviceRecords(_ devices: [PlaceholderDevice]) throws -> [DeviceRecord] {
        try devices.map { (device: PlaceholderDevice) -> DeviceRecord in
            guard case let .device(record) = try BuildEvent.decode(line: deviceLine(device)) else {
                throw NotReady(description: "\(device.name)'s line isn't a device")
            }
            return record
        }
    }

    private static func deviceInfo(_ device: PlaceholderDevice) -> String {
        let iPad = device.model.hasPrefix("iPad")
        return #"{"type":"device-info","udid":"\#(device.udid)","reachable":true,"total_bytes":\#(iPad ? 128_000_000_000 : 256_000_000_000),"free_bytes":\#(iPad ? 40_265_318_400 : 91_728_093_184),"battery_percent":\#(iPad ? 64 : 82),"battery_charging":false,"developer_mode":\#(device.developerMode ?? true)}"#
    }

    /// LiveContainer as Graft installs it, or none.
    private static func liveContainerStatus(_ device: PlaceholderDevice) -> String {
        let instances = device.liveContainer
            ? #"[{"bundle_id":"com.example.livecontainer","version":"3.4.0","role":"primary","wildcard_signed":false}]"#
            : "[]"
        let managedBy = device.liveContainer ? "graft" : "unknown"
        return #"{"type":"lc-status","udid":"\#(device.udid)","reachable":true,"error":null,"instances":\#(instances),"managed_by":"\#(managedBy)","latest":{"version":"3.4.0","channel":"nightly"},"update_available":false,"sources":{},"certificate_pushed":false,"free_setup_steps":[]}"#
    }

    private static func tweakLine(_ tweak: PlaceholderTweak, apps: [PlaceholderApp]) -> String {
        let usedBy = apps.filter { $0.tweaks.contains(tweak.filename) }.map { "\"\($0.name)\"" }
            .joined(separator: ",")
        var line = #"{"type":"tweak","filename":"\#(tweak.filename)","size_bytes":\#(tweak.sizeBytes),"used_by":[\#(usedBy)]"#
        if let name = tweak.name, let version = tweak.version {
            line += #","name":"\#(name)","version":"\#(version)","section":"Tweaks","author":"Example""#
        }
        return line + "}"
    }

    private static func buildRecord(_ app: PlaceholderApp, udid: String?, secondsAgo: TimeInterval) -> String {
        let builtAt = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-secondsAgo))
        let ipa = "\(app.bundleId)_\(app.version).ipa"
        let tweaks = app.tweaks.map { "\"\($0)\"" }.joined(separator: ",")
        let device = udid.map { "\"\($0)\"" } ?? "null"
        return #"{"type":"build-record","id":7,"timestamp":"\#(builtAt)","app":"\#(app.name)","bundle_id":"\#(app.bundleId)","version":"\#(app.version)","tweaks":[\#(tweaks)],"ipa_path":"/built/\#(ipa)","ipa_sha256":"0","log_path":"/logs/7.log","signing_team":null,"udid":\#(device),"target":"device","success":true,"error":null}"#
    }

    private static func searchResult(
        _ n: Int, _ slug: String, _ name: String, price: String, formatted: String,
        icon: String, configuredAs: String? = nil
    ) -> String {
        let added = configuredAs.map { "\"\($0)\"" } ?? "null"
        return #"{"type":"appstore-search-result","track_id":10000000\#(n),"bundle_id":"com.example.\#(slug)","name":"\#(name)","developer":"Example, Inc.","version":"\#(n + 1).\#(n * 2).0","price":\#(price),"formatted_price":"\#(formatted)","currency":"USD","artwork_url":null,"icon_path":"\#(icon)","configured_as":\#(added)}"#
    }

    // MARK: A build's and an update's events

    private static func buildStart(_ app: String) -> String {
        #"{"type":"build-start","app":"\#(app)","bundle_id":"com.example.\#(app)","delivery":"livecontainer"}"#
    }

    private static func stage(_ name: String, _ status: String) -> String {
        #"{"type":"stage","name":"\#(name)","status":"\#(status)"}"#
    }

    /// The push's end, as a real one says it: where it went (2.3.1 B9).
    private static func liveContainerPushed(_ app: String, to device: PlaceholderDevice) -> String {
        #"{"type":"stage","name":"lc-push","status":"end","bundle_id":"com.example.livecontainer","size_bytes":86245376,"others":[],"documents_path":"/Documents/\#(app).ipa","dry_run":false,"udid":"\#(device.udid)","device_name":"\#(device.name)"}"#
    }

    private static func buildEnd(_ app: String, elapsed: Double) -> String {
        #"{"type":"build-end","app":"\#(app)","ok":true,"stopped":false,"error":null,"elapsed_seconds":\#(elapsed)}"#
    }

    /// `graft --update photos`, up to iPad mini's install: its own plan, the
    /// tweak step, the get, the build with the iPhone's install inside it,
    /// then the iPad's install starting.
    private static let updateFirst: [String] = [
        F.planLine([photosUpdate], quick: false),
        F.step(nil, CLIContract.Update.stepTweaks, "start", "1 tweak"),
        F.step(nil, CLIContract.Update.stepTweaks, "end"),
        F.step("photos", CLIContract.Update.stepGet, "start", "4.2.0"),
        #"{"type":"appstore-stage","app":"photos","stage":"download"}"#,
        #"{"type":"appstore-stage","app":"photos","stage":"decrypt"}"#,
        #"{"type":"appstore-stage","app":"photos","stage":"stage"}"#,
        F.step("photos", CLIContract.Update.stepGet, "end"),
        F.step("photos", CLIContract.Update.stepBuild, "start"),
        buildStart("photos"),
        stage("acquire", "start"), stage("acquire", "end"),
        stage("verify", "start"), stage("verify", "end"),
        stage("cyan", "start"), stage("cyan", "end"),
        stage("archive", "start"), stage("archive", "end"),
        F.step("photos", CLIContract.Update.stepInstall, "start", udid: phone.udid, device: phone.name),
        stage("lc-push", "start"),
        liveContainerPushed("photos", to: phone),
        F.step("photos", CLIContract.Update.stepInstall, "end", udid: phone.udid, device: phone.name),
        buildEnd("photos", elapsed: 48.2),
        F.step("photos", CLIContract.Update.stepBuild, "end"),
        F.step("photos", CLIContract.Update.stepInstall, "start", udid: pad.udid, device: pad.name),
        buildStart("photos"),
        stage("lc-push", "start"),
    ]

    /// The rest, once the picture is taken: the iPad's install ends, and the
    /// update with it.
    private static let updateRest: [String] = [
        liveContainerPushed("photos", to: pad),
        buildEnd("photos", elapsed: 6.1),
        F.step("photos", CLIContract.Update.stepInstall, "end", udid: pad.udid, device: pad.name),
        F.appEnd("photos", ok: true, done: ["tweaks", "get", "build", "install"], targets: [
            F.targetEnd(phone.udid, device: phone.name, ok: true),
            F.targetEnd(pad.udid, device: pad.name, ok: true),
        ]),
        F.end(ok: true, updated: ["photos"]),
    ]

    /// Photos' versions as the App Store lists them, newest first: two
    /// builds of 1.2.0, the app held at the older (build 1 of 2), staged.
    private static let heldVersions: [String] = {
        func release(_ id: String, _ index: Int, _ version: String, _ date: String, staged: Bool = false) -> String {
            #"{"type":"appstore-release","app":"photos","bundle_id":"com.example.photos","external_id":"\#(id)","index":\#(index),"newest":\#(index == 0),"version":"\#(version)","release_date":"\#(date)","staged":\#(staged),"error":null}"#
        }
        return [
            release("800400", 0, "1.4.0", "2026-11-10T07:00:00Z"),
            release("800300", 1, "1.3.0", "2026-09-22T07:00:00Z"),
            release("800202", 2, "1.2.0", "2026-08-04T07:00:00Z"),
            release("800201", 3, "1.2.0", "2026-07-28T07:00:00Z", staged: true),
            release("800100", 4, "1.1.0", "2026-06-02T07:00:00Z"),
            release("800000", 5, "1.0.0", "2026-04-15T07:00:00Z"),
            #"{"type":"appstore-releases-end","app":"photos","bundle_id":"com.example.photos","count":6,"offset":0,"limit":10,"held_version":"1.2.0","held_version_id":"800201"}"#,
        ]
    }()

    // MARK: Icons

    /// A placeholder app icon: a colored square with a white SF Symbol on it.
    /// Square, because `AppIcon` rounds it.
    private static func iconPNG(_ app: PlaceholderApp) throws -> Data {
        let side = 256
        let rep = try bitmap(width: side, height: side, size: NSSize(width: side, height: side))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let rect = NSRect(x: 0, y: 0, width: side, height: side)
        let glyph = try whiteSymbol(app.symbol, pointSize: app.glyphSize)
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGradient(starting: app.colors.top, ending: app.colors.bottom)?.draw(in: rect, angle: -90)
        let size = glyph.size
        over(glyph, in: NSRect(x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2,
                               width: size.width, height: size.height))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    /// The symbol in white, cut out as its one-color drawing is. A palette of
    /// just white fills the cutouts too: `record.circle.fill`'s dot.
    /// `pixelsPerPoint` 2 for one drawn into a @2x picture.
    private static func whiteSymbol(
        _ name: String, pointSize: CGFloat, weight: NSFont.Weight = .semibold, pixelsPerPoint: CGFloat = 1
    ) throws -> NSBitmapImageRep {
        let glyph = try XCTUnwrap(
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)),
            "no SF Symbol \(name)")
        let size = glyph.size
        let rep = try bitmap(width: Int((size.width * pixelsPerPoint).rounded(.up)),
                             height: Int((size.height * pixelsPerPoint).rounded(.up)), size: size)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let rect = NSRect(origin: .zero, size: size)
        glyph.draw(in: rect)
        NSColor.white.set()
        rect.fill(using: .sourceAtop)
        return rep
    }

    // MARK: Hosting and drawing

    /// What `GraftApp` puts around `ContentView`: dark, and the app's accent.
    /// Plus a throwaway defaults suite, so no `@AppStorage` reads the real app's.
    private struct AppChrome: ViewModifier {
        let defaults: UserDefaults
        func body(content: Content) -> some View {
            content
                .preferredColorScheme(.dark)
                .tint(Palette.accent)
                .defaultAppStorage(defaults)
        }
    }

    private func scratchDefaults() throws -> UserDefaults {
        let defaults = throwawayDefaults("ScreenshotTests")
        defaults.set(DeliveryMode.livecontainer.rawValue, forKey: "lastDeliveryMode")
        return defaults
    }

    /// A window that draws as the front one — colored window buttons, tinted
    /// controls — without activating the test host, which would take the
    /// keyboard from whatever the Mac is being used for. It can be made key,
    /// borderless or not, for a click sent through it.
    private final class FrontWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var canBecomeKey: Bool { true }
        // What the title bar asks. Private to AppKit, so overridden by name;
        // on a macOS without them they are never called, and the window
        // buttons come out gray.
        @objc(_hasActiveAppearance) func hasActiveAppearance() -> Bool { true }
        @objc(_hasActiveAppearanceIgnoringKeyFocus) func hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
        @objc(_hasActiveAppearanceForStandardWindowButton:)
        func hasActiveAppearance(forStandardWindowButton button: Int) -> Bool { true }
        @objc(_hasKeyAppearance) func hasKeyAppearancePrivate() -> Bool { true }
        @objc(_hasMainAppearance) func hasMainAppearancePrivate() -> Bool { true }
        @objc(hasKeyAppearance) func hasKeyAppearance() -> Bool { true }
        @objc(hasMainAppearance) func hasMainAppearance() -> Bool { true }
    }

    /// A document window like `WindowGroup`'s: full-size content under a
    /// unified toolbar, with the toolbar and title bridged from SwiftUI.
    /// Taken down, with what it runs, when the test ends (`HostedWindows`).
    private static func documentWindow<V: View>(_ view: V, size: NSSize) -> NSWindow {
        let controller = NSHostingController(rootView: view)
        // The window keeps exactly the size it's given, so every run draws
        // the same picture: by default the controller grows the window to
        // its content's ideal height (the whole sidebar list) when that's
        // taller.
        controller.sizingOptions = []
        // macOS 14's; these screenshots are taken on a newer Mac.
        if #available(macOS 14, *) { controller.sceneBridgingOptions = .all }
        let window = FrontWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.toolbarStyle = .unified
        window.contentViewController = controller
        window.setContentSize(size)
        window.center()
        window.orderFront(nil)
        HostedWindows.track(window)
        return window
    }

    /// A window like `Window`'s, for What's New: a title bar over the content.
    private static func plainWindow<V: View>(_ view: V, size: NSSize, title: String) -> NSWindow {
        let window = FrontWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.title = title
        window.backgroundColor = NSColor(Palette.bg)
        window.contentView = NSHostingView(rootView: view)
        window.setContentSize(size)
        window.center()
        window.orderFront(nil)
        HostedWindows.track(window)
        return window
    }

    /// A sheet's own window: no title bar, sized to the sheet's content, or
    /// to `height` for a sheet whose frame is fixed or that scrolls.
    private static func sheetWindow<V: View>(_ view: V, width: CGFloat, height: CGFloat? = nil) -> NSWindow {
        let host = NSHostingView(rootView: view)
        let window = FrontWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height ?? 600),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.center()
        window.orderFront(nil)
        HostedWindows.track(window)
        if height == nil { fitHeight(window) }
        return window
    }

    /// Resize a window to what its SwiftUI content asks for, keeping the top.
    private static func fitHeight(_ window: NSWindow) {
        guard let host = window.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let height = window.frameRect(forContentRect: NSRect(origin: .zero, size: host.fittingSize)).height
        var frame = window.frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        window.setFrame(frame, display: true)
    }

    private static func textFields(in view: NSView?) -> [NSTextField] {
        guard let view else { return [] }
        var found: [NSTextField] = []
        if let field = view as? NSTextField, field.isEditable { found.append(field) }
        for sub in view.subviews { found += textFields(in: sub) }
        return found
    }

    private static func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants(of:))
    }

    private static func className(_ view: NSView) -> String {
        String(describing: type(of: view))
    }

    private func settle(_ window: NSWindow, seconds: Double) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }

    /// Click the control the accessibility tree names `name`: a checkbox
    /// (`Toggle`) or a button.
    private static func clickControl(named name: String, in window: NSWindow) throws {
        let nodes = try AccessibilityTree.nodes(in: window)
        for role in [kAXCheckBoxRole, kAXButtonRole] where nodes.contains(where: { $0.role == role && $0.name == name }) {
            return try clickButton(named: name, in: window, role: role)
        }
        throw NotReady(description: "nothing to click named \(name): "
                       + nodes.map { "\($0.role) \($0.name)" }.joined(separator: ", "))
    }

    /// Where the accessibility tree puts `node`, in `window`'s points from
    /// its top left, as the pictures are cut.
    private static func axFrame(_ node: AccessibilityTree.Node, in window: NSWindow) throws -> NSRect {
        let onScreen = try XCTUnwrap(AccessibilityTree.frame(of: node), "\(node.name) has no frame")
        // The accessibility frame is top-left based on the primary screen.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: onScreen.minX - window.frame.minX, y: onScreen.minY - (primaryHeight - window.frame.maxY),
                      width: onScreen.width, height: onScreen.height)
    }

    /// The app pane: right of the sidebar, under the toolbar, in the
    /// window's points from its top left.
    private static func paneRect(of window: NSWindow) throws -> NSRect {
        let frameView = try XCTUnwrap(window.contentView?.superview, "the window's frame view")
        let glass = descendants(of: frameView).first {
            className($0) == "NSGlassEffectView" && $0.frame.width > 100
        }
        let sidebar = try XCTUnwrap(glass?.superview, "the sidebar")
        let side = sidebar.convert(sidebar.bounds, to: frameView)
        let top = (window.frame.height - window.contentLayoutRect.maxY).rounded()
        let size = frameView.bounds.size
        return NSRect(x: side.maxX.rounded(), y: top, width: size.width - side.maxX.rounded(), height: size.height - top)
    }

    /// Scroll the window's tallest scroll view down by `points`.
    private static func scroll(_ window: NSWindow, by points: CGFloat) throws {
        let views = descendants(of: try XCTUnwrap(window.contentView))
        let scroll = try XCTUnwrap(views.compactMap { $0 as? NSScrollView }.max { $0.frame.height < $1.frame.height },
                                   "no scroll view")
        let clip = scroll.contentView
        let document = try XCTUnwrap(scroll.documentView, "the scroll view's document")
        let y = document.isFlipped ? clip.bounds.minY + points : clip.bounds.minY - points
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    /// Scroll the window's tallest scroll view to its end.
    private static func scrollToEnd(in window: NSWindow) throws {
        let views = descendants(of: try XCTUnwrap(window.contentView))
        let scroll = try XCTUnwrap(
            views.compactMap { $0 as? NSScrollView }.max { $0.frame.height < $1.frame.height },
            "no scroll view: " + views.map(className).joined(separator: ", "))
        let clip = scroll.contentView
        let document = try XCTUnwrap(scroll.documentView, "the scroll view's document")
        let y = document.isFlipped ? max(0, document.frame.height - clip.bounds.height) : 0
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    // MARK: The Change menu

    /// One item of an open menu.
    private struct MenuLine {
        let title: String
        var checked = false
        var separator = false
        var enabled = true
    }

    /// A menu as it opens from its control: where the control is (the
    /// window's points from its top left), its items, and where they came
    /// from, for the log.
    private struct OpenMenu {
        let anchor: NSRect
        let lines: [MenuLine]
        let source: String
    }

    /// `BuildTargetBar`'s Change menu in `window`, as it opens.
    ///
    /// The items are read off the `NSMenu` behind the control when it has
    /// any (`menuNeedsUpdate` asks it to fill itself). SwiftUI's
    /// `SwiftUIPopupButton` (macOS 26) leaves its menu empty until a real
    /// click opens it, posting its will-pop-up notifications included, so
    /// they come from the functions the menu's own body calls
    /// (`changeMenuLines`): its labels, its checkmark rule and its "Make …
    /// the default" rule. The log says which.
    private static func changeMenu(in window: NSWindow, devices: [DeviceRecord]) throws -> OpenMenu {
        let frameView = try XCTUnwrap(window.contentView?.superview ?? window.contentView, "the window's views")
        func topLeft(_ view: NSView) -> NSRect {
            let r = view.convert(view.bounds, to: frameView)
            let y = frameView.isFlipped ? r.minY : frameView.bounds.height - r.maxY
            return NSRect(x: r.minX, y: y, width: r.width, height: r.height)
        }
        // `BuildTargetBar.changeMenu`'s accessibility label.
        let name = "Change the device for Build & Install"
        let control = descendants(of: frameView).first { view in
            if let button = view as? NSButton, button.title == "Change" { return true }
            return view.accessibilityLabel() == name
        }
        if let control {
            if let menu = (control as? NSPopUpButton)?.menu ?? control.menu {
                menu.delegate?.menuNeedsUpdate?(menu)
                menu.update()
                var items = menu.items
                // A pull-down's first item is its title, never shown.
                if let popUp = control as? NSPopUpButton, popUp.pullsDown, !items.isEmpty { items.removeFirst() }
                let lines = items.filter { !$0.isHidden }.map { item in
                    MenuLine(title: item.title, checked: item.state == .on, separator: item.isSeparatorItem,
                             enabled: item.isEnabled)
                }
                if lines.contains(where: { !$0.separator && !$0.title.isEmpty }) {
                    return OpenMenu(anchor: topLeft(control), lines: lines,
                                    source: "the NSMenu behind \(className(control))")
                }
            }
            return OpenMenu(anchor: topLeft(control), lines: changeMenuLines(devices),
                            source: "BuildTargetBar's own labels (\(className(control)) has no menu to read)")
        }
        let nodes = try AccessibilityTree.nodes(in: window)
        guard let node = nodes.first(where: { $0.name == name }) else {
            throw NotReady(description: "no Change control among "
                           + Set(descendants(of: frameView).map(className)).sorted().joined(separator: ", "))
        }
        return OpenMenu(anchor: try axFrame(node, in: window), lines: changeMenuLines(devices),
                        source: "BuildTargetBar's own labels (the control is \(node.role) to the accessibility tree)")
    }

    /// The Change menu's items, as `BuildTargetBar.changeMenu` lists them,
    /// with no pick: each device (the next Build & Install's checked), then
    /// "Make … the default" when there is one to make, and Open default
    /// device settings.
    private static func changeMenuLines(_ devices: [DeviceRecord]) -> [MenuLine] {
        let current = BuildTargetBar.currentTarget(devices: devices, pick: nil)
        var lines = devices.map {
            MenuLine(title: BuildTargetBar.menuLabel($0, delivery: .livecontainer), checked: $0.udid == current)
        }
        if !devices.isEmpty { lines.append(MenuLine(title: "", separator: true)) }
        if let candidate = BuildTargetBar.makeDefaultCandidate(devices: devices, pick: nil) {
            lines.append(MenuLine(title: "Make \(candidate.name) the default"))
        }
        lines.append(MenuLine(title: BuildTargetBar.settingsRow(platform: .ios).openLabel))
        return lines
    }

    // A dark menu's look: its material as macOS composites it over this
    // window, its rows and separators, in points.
    private static let menuColor = NSColor(srgbRed: 44 / 255, green: 44 / 255, blue: 48 / 255, alpha: 1)
    private static let menuRadius: CGFloat = 12
    private static let menuInset: CGFloat = 6
    private static let menuRowHeight: CGFloat = 24
    private static let menuSeparatorHeight: CGFloat = 11
    private static let menuTextX: CGFloat = 28
    private static let menuFont = NSFont.menuFont(ofSize: 13)

    /// `picture` with `menu` open under its control, its left edge on the
    /// control's, as macOS opens a pull-down menu. The canvas grows to hold
    /// it where it runs past the window, transparent there. The menu's rect,
    /// in points from the top left.
    private static func withMenu(_ picture: NSBitmapImageRep, _ menu: OpenMenu) throws -> (NSBitmapImageRep, NSRect) {
        let size = picture.size
        let check = try whiteSymbol("checkmark", pointSize: 11, weight: .bold, pixelsPerPoint: scale)
        let widest = menu.lines.filter { !$0.separator }.map {
            NSAttributedString(string: $0.title, attributes: [.font: menuFont]).size().width
        }.max() ?? 0
        let width = max(180, (menuTextX + widest + 24).rounded(.up))
        let height = 2 * menuInset + menu.lines.reduce(0) { $0 + ($1.separator ? menuSeparatorHeight : menuRowHeight) }
        let rect = NSRect(x: menu.anchor.minX, y: menu.anchor.maxY + 4, width: width, height: height)
        // Room for the menu and its shadow past the window.
        let canvas = NSSize(width: max(size.width, (rect.maxX + 40).rounded(.up)),
                            height: max(size.height, (rect.maxY + 40).rounded(.up)))

        let out = try bitmap(width: Int(canvas.width * scale), height: Int(canvas.height * scale), size: canvas)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        over(picture, in: NSRect(x: 0, y: canvas.height - size.height, width: size.width, height: size.height))

        // The drawing's coordinates are bottom-up.
        let box = NSRect(x: rect.minX, y: canvas.height - rect.maxY, width: rect.width, height: rect.height)
        let shape = NSBezierPath(roundedRect: box, xRadius: menuRadius, yRadius: menuRadius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -6)
        shadow.set()
        menuColor.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(0.14).setStroke()
        shape.lineWidth = 1
        shape.stroke()

        var top = box.maxY - menuInset
        for line in menu.lines {
            if line.separator {
                NSColor.white.withAlphaComponent(0.12).setFill()
                NSRect(x: box.minX + 12, y: (top - menuSeparatorHeight / 2).rounded() - 0.5,
                       width: box.width - 24, height: 1).fill()
                top -= menuSeparatorHeight
                continue
            }
            let row = NSRect(x: box.minX, y: top - menuRowHeight, width: box.width, height: menuRowHeight)
            let color = NSColor.white.withAlphaComponent(line.enabled ? 0.9 : 0.35)
            let text = NSAttributedString(string: line.title, attributes: [.font: menuFont, .foregroundColor: color])
            let textSize = text.size()
            text.draw(in: NSRect(x: box.minX + menuTextX, y: row.midY - textSize.height / 2,
                                 width: textSize.width + 2, height: textSize.height))
            if line.checked {
                let mark = check.size
                check.draw(in: NSRect(x: box.minX + 10, y: row.midY - mark.height / 2, width: mark.width, height: mark.height),
                           from: .zero, operation: .sourceOver, fraction: line.enabled ? 0.9 : 0.35,
                           respectFlipped: false, hints: nil)
            }
            top -= menuRowHeight
        }
        return (out, rect)
    }

    // MARK: Pictures

    private static let scale: CGFloat = 2

    /// The window's corner radius, for cutting the corners out of the picture.
    private static let cornerRadius: CGFloat = 16

    /// The sidebar's Liquid Glass over this app's dark window, as macOS
    /// composites it: sampled from a screen capture of this sidebar (the 1.1
    /// README screenshot). Glass is a backdrop the window server draws, so
    /// AppKit's own drawing leaves it out.
    private static let sidebarColor = NSColor(srgbRed: 30 / 255, green: 35 / 255, blue: 51 / 255, alpha: 1)

    /// A toolbar button's glass over the sidebar's, likewise: sampled from
    /// screen captures of this window (the 2.0 wiki's pictures).
    private static let buttonColor = NSColor(srgbRed: 59 / 255, green: 65 / 255, blue: 83 / 255, alpha: 1)

    /// A selected sidebar row's highlight, which is likewise a material: the
    /// app's accent (the AccentColor asset, `Palette.accentSelect`) as macOS
    /// draws it under the default Multicolor accent, in the shape macOS gives
    /// it.
    private static let selectionColor = NSColor(Palette.accentSelect)
    private static let selectionRadius: CGFloat = 10

    private static func bitmap(width: Int, height: Int, size: NSSize) throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = size
        return rep
    }

    /// AppKit's own drawing of `view` and everything in it, at 2x, with the
    /// view's appearance current so dynamic colors resolve as on screen.
    private static func drawing(of view: NSView) throws -> NSBitmapImageRep {
        let bounds = view.bounds
        let rep = try bitmap(width: Int((bounds.width * scale).rounded()),
                             height: Int((bounds.height * scale).rounded()), size: bounds.size)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: bounds, to: rep)
        }
        return rep
    }

    /// Core Animation's drawing of `layer` into `rep`, the right way up.
    /// The context is already in points: `rep.size` is.
    private static func render(_ layer: CALayer, into rep: NSBitmapImageRep) throws {
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)).cgContext
        if layer.contentsAreFlipped() {
            context.translateBy(x: 0, y: layer.bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        layer.render(in: context)
        context.flush()
    }

    /// Hide `views` while `body` runs.
    private static func hiding<T>(_ views: [NSView], _ body: () throws -> T) rethrows -> T {
        let shown = views.filter { !$0.isHidden }
        shown.forEach { $0.isHidden = true }
        defer { shown.forEach { $0.isHidden = false } }
        return try body()
    }

    /// The whole window, title bar included.
    ///
    /// AppKit draws it all but the materials, which the window server
    /// composites: the sidebar's glass and the toolbar buttons', the selected
    /// row's highlight, the sidebar's scroll-edge blur, and the vibrant
    /// coloring of the sidebar's text and symbols. Those are left out of the
    /// drawing and put back by hand: the glass as the color macOS shows it,
    /// the highlight in the app's fill, the vibrant text through its own color
    /// matrix (`Vibrant`). The blur stays out; over an unscrolled list it
    /// shows nothing on screen either.
    ///
    /// So it is drawn in four layers, back to front: the window without its
    /// sidebar, the sidebar, the title bar again where it overlaps the
    /// sidebar, and the toolbar's buttons.
    private static func picture(ofWindow window: NSWindow) throws -> NSBitmapImageRep {
        let frameView = try XCTUnwrap(window.contentView?.superview, "the window's frame view")
        let bounds = frameView.bounds
        let glass = descendants(of: frameView).first {
            className($0) == "NSGlassEffectView" && $0.frame.width > 100
        }
        let sidebar = try XCTUnwrap(glass?.superview, "the sidebar")
        // What the glass holds. The glass itself draws an opaque stand-in for
        // its material when AppKit draws it, so it is drawn from inside.
        let sidebarContent = try XCTUnwrap(
            glass?.subviews.first { className($0) == "ContentHolderView" }?.subviews.first,
            "the sidebar's content")
        let titleBar = try XCTUnwrap(
            frameView.subviews.first { className($0) == "NSTitlebarContainerView" }, "the title bar")
        let list = try XCTUnwrap(
            descendants(of: sidebar).compactMap { $0 as? NSOutlineView }.first, "the sidebar's list")
        let listLayer = try XCTUnwrap(list.layer, "the sidebar list's layer")
        let clip = try XCTUnwrap(list.enclosingScrollView?.contentView, "the sidebar's clip view")
        // The list's scroll-edge blur.
        let blur = descendants(of: sidebar).filter { ["BackdropView", "NSScrollPocket"].contains(className($0)) }
        let highlights = list.subviews.flatMap { row in row.subviews.compactMap { $0 as? NSVisualEffectView } }
        let vibrant = Vibrant.layers(in: listLayer)
        // The toolbar's round buttons, each on a glass of its own.
        let buttons = descendants(of: titleBar).filter {
            className($0) == "NSGlassEffectView" && $0.frame.width <= 100
        }

        // Transparent rather than hidden, so the split view keeps its layout.
        let back = try transparent([sidebar] + buttons) { try drawing(of: frameView) }
        let side = try hiding(blur + highlights) {
            try Vibrant.hiding(vibrant) { try drawing(of: sidebarContent) }
        }
        let top = try transparent(buttons) { try drawing(of: titleBar) }
        let faces = try buttons.map { button in
            let face = try XCTUnwrap(
                button.subviews.first { className($0) == "ContentHolderView" }?.subviews.first,
                "a toolbar button's content")
            return (button.convert(button.bounds, to: frameView), try drawing(of: face),
                    face.convert(face.bounds, to: frameView))
        }
        let marks = try vibrant.map { item in
            (try item.colored(),
             list.convert(listLayer.convert(item.layer.bounds, from: item.layer), to: frameView),
             item.additive)
        }

        let picture = try bitmap(width: back.pixelsWide, height: back.pixelsHigh, size: bounds.size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).addClip()
        over(back, in: bounds)
        let sidebarRect = sidebar.convert(sidebar.bounds, to: frameView)
        sidebarColor.setFill()
        sidebarRect.fill()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: clip.convert(clip.bounds, to: frameView)).addClip()
        selectionColor.setFill()
        for highlight in highlights {
            let rect = highlight.convert(highlight.bounds, to: frameView)
            NSBezierPath(roundedRect: rect, xRadius: selectionRadius, yRadius: selectionRadius).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        over(side, in: sidebarContent.convert(sidebarContent.bounds, to: frameView))
        for (mark, rect, additive) in marks {
            over(mark, in: rect, operation: additive ? .plusLighter : .sourceOver)
        }
        // The title bar again, over the sidebar: its buttons sit on the glass.
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: sidebarRect).addClip()
        over(top, in: titleBar.convert(titleBar.bounds, to: frameView))
        NSGraphicsContext.restoreGraphicsState()
        // The toolbar's buttons, on their glass.
        buttonColor.setFill()
        for (glass, face, rect) in faces {
            let radius = min(glass.width, glass.height) / 2
            NSBezierPath(roundedRect: glass, xRadius: radius, yRadius: radius).fill()
            over(face, in: rect)
        }
        NSGraphicsContext.restoreGraphicsState()
        return picture
    }

    /// A window with no sidebar (What's New), title bar included, its
    /// corners cut out.
    private static func picture(ofPlainWindow window: NSWindow) throws -> NSBitmapImageRep {
        let frameView = try XCTUnwrap(window.contentView?.superview, "the window's frame view")
        let drawn = try drawing(of: frameView)
        let bounds = frameView.bounds
        let picture = try bitmap(width: drawn.pixelsWide, height: drawn.pixelsHigh, size: bounds.size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).addClip()
        over(drawn, in: bounds)
        NSGraphicsContext.restoreGraphicsState()
        return picture
    }

    /// `rep` shrunk to `width`×`height` pixels, smoothly. Still @2x: half as
    /// many points.
    private static func scaled(_ rep: NSBitmapImageRep, width: Int, height: Int) throws -> NSBitmapImageRep {
        let size = NSSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        let small = try bitmap(width: width, height: height, size: size)
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: small))
        context.imageInterpolation = .high
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        rep.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1,
                 respectFlipped: false, hints: nil)
        context.flushGraphics()
        return small
    }

    /// The part of `rep` in `rect` (points, from its top left), pixel for
    /// pixel. Whatever of `rect` lies past `rep`, or is transparent in it,
    /// is `background`: the window's, or nil to leave it transparent.
    private static func cropped(
        _ rep: NSBitmapImageRep, to rect: NSRect, background: NSColor? = NSColor(Palette.bg)
    ) throws -> NSBitmapImageRep {
        let out = try bitmap(width: Int((rect.width * scale).rounded()), height: Int((rect.height * scale).rounded()),
                             size: rect.size)
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: out))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .none
        if let background {
            background.setFill()
            NSRect(origin: .zero, size: rect.size).fill()
        }
        // `rep`'s bottom left, in the crop's bottom-up coordinates.
        let origin = NSPoint(x: -rect.minX, y: rect.maxY - rep.size.height)
        rep.draw(in: NSRect(origin: origin, size: rep.size), from: .zero, operation: .sourceOver, fraction: 1,
                 respectFlipped: false, hints: nil)
        context.flushGraphics()
        return out
    }

    /// Whether pixel row `row` of `rep` is one color across `xs` (points):
    /// an edge there cuts nothing.
    private static func isQuiet(_ rep: NSBitmapImageRep, row: Int, xs: ClosedRange<CGFloat>) -> Bool {
        guard row >= 0, row < rep.pixelsHigh, let data = rep.bitmapData else { return false }
        let bytes = rep.bitsPerPixel / 8
        let start = max(0, Int(xs.lowerBound * scale))
        let end = min(rep.pixelsWide - 1, Int(xs.upperBound * scale))
        let line = data + row * rep.bytesPerRow
        let first = line + start * bytes
        for x in stride(from: start, through: end, by: 2) {
            let pixel = line + x * bytes
            for k in 0..<3 where abs(Int(pixel[k]) - Int(first[k])) > 3 { return false }
        }
        return true
    }

    /// The top of a crop `height` tall nearest `preferred`, within `reach`,
    /// whose top and bottom edges both cut nothing across `xs`: no line of
    /// text or control sliced. `preferred` when there's none, said in the log.
    private static func quietTop(
        in rep: NSBitmapImageRep, xs: ClosedRange<CGFloat>, preferred: CGFloat, reach: CGFloat, height: CGFloat
    ) -> CGFloat {
        func quiet(_ y: CGFloat) -> Bool {
            let row = Int((y * scale).rounded())
            return isQuiet(rep, row: row, xs: xs) && isQuiet(rep, row: row - 1, xs: xs)
        }
        for step in 0...Int(reach * scale) {
            for top in [preferred + CGFloat(step) / scale, preferred - CGFloat(step) / scale] where top >= 0 {
                if quiet(top), quiet(top + height) { return top }
            }
        }
        print("ScreenshotTests: no crop edges off the text within \(reach) pt of \(preferred)")
        return preferred
    }

    /// Draw `views` fully transparent while `body` runs.
    private static func transparent<T>(_ views: [NSView], _ body: () throws -> T) rethrows -> T {
        let alphas = views.map(\.alphaValue)
        views.forEach { $0.alphaValue = 0 }
        defer { zip(views, alphas).forEach { $0.alphaValue = $1 } }
        return try body()
    }

    /// A layer SwiftUI draws vibrant in the sidebar: alpha-only text, or a
    /// template symbol, colored by a `vibrantColorMatrix` filter. Offscreen
    /// drawing skips the filter, so without this every label comes out black.
    @MainActor
    private struct Vibrant {
        let layer: CALayer
        /// The filter's 4×5 matrix, row by row: r' = m[0]r + m[1]g + m[2]b + m[3]a + m[4].
        let matrix: [Double]
        /// Added to what is behind it rather than laid over it. Text's matrix
        /// is a `filters` entry and comes out added (a header's (51, 51, 51)
        /// over the glass's (30, 35, 51) is the (81, 86, 102) a screen capture
        /// shows); a symbol's is a "…SourceOver" compositing filter.
        let additive: Bool

        static func layers(in root: CALayer) -> [Vibrant] {
            var found: [Vibrant] = []
            func walk(_ layer: CALayer) {
                if !layer.isHidden, let (matrix, additive) = matrix(of: layer) {
                    found.append(Vibrant(layer: layer, matrix: matrix, additive: additive))
                }
                for sub in layer.sublayers ?? [] { walk(sub) }
            }
            walk(root)
            return found
        }

        private static func matrix(of layer: CALayer) -> ([Double], Bool)? {
            let filters: [(Any, Bool)] = (layer.filters ?? []).map { ($0, true) }
                + (layer.compositingFilter.map { [($0, false)] } ?? [])
            for (filter, additive) in filters {
                let object = filter as AnyObject
                guard String(describing: object).contains("vibrantColorMatrix"),
                      let value = object.value(forKey: "inputColorMatrix") as? NSValue
                else { continue }
                var size = 0
                NSGetSizeAndAlignment(value.objCType, &size, nil)
                if size == 20 * MemoryLayout<Float>.size {
                    var m = [Float](repeating: 0, count: 20)
                    m.withUnsafeMutableBytes { value.getValue($0.baseAddress!, size: size) }
                    return (m.map(Double.init), additive)
                }
                if size == 20 * MemoryLayout<Double>.size {
                    var m = [Double](repeating: 0, count: 20)
                    m.withUnsafeMutableBytes { value.getValue($0.baseAddress!, size: size) }
                    return (m, additive)
                }
            }
            return nil
        }

        static func hiding<T>(_ items: [Vibrant], _ body: () throws -> T) rethrows -> T {
            items.forEach { $0.layer.isHidden = true }
            defer { items.forEach { $0.layer.isHidden = false } }
            return try body()
        }

        /// The layer drawn on its own, then through its matrix.
        func colored() throws -> NSBitmapImageRep {
            let size = layer.bounds.size
            let rep = try ScreenshotTests.bitmap(
                width: max(1, Int((size.width * ScreenshotTests.scale).rounded(.up))),
                height: max(1, Int((size.height * ScreenshotTests.scale).rounded(.up))), size: size)
            try ScreenshotTests.render(layer, into: rep)
            let pixels = try XCTUnwrap(rep.bitmapData)
            for i in stride(from: 0, to: rep.bytesPerRow * rep.pixelsHigh, by: 4) {
                let a = Double(pixels[i + 3]) / 255
                guard a > 0 else { continue }
                let r = Double(pixels[i]) / 255 / a, g = Double(pixels[i + 1]) / 255 / a
                let b = Double(pixels[i + 2]) / 255 / a
                func row(_ n: Int) -> Double {
                    let m = Array(matrix[(n * 5)..<(n * 5 + 5)])
                    return min(1, max(0, m[0] * r + m[1] * g + m[2] * b + m[3] * a + m[4]))
                }
                let alpha = row(3)
                pixels[i] = UInt8((row(0) * alpha * 255).rounded())
                pixels[i + 1] = UInt8((row(1) * alpha * 255).rounded())
                pixels[i + 2] = UInt8((row(2) * alpha * 255).rounded())
                pixels[i + 3] = UInt8((alpha * 255).rounded())
            }
            return rep
        }
    }

    /// A sheet: its content, with the corners cut out.
    private static func picture(ofSheet window: NSWindow) throws -> NSBitmapImageRep {
        let view = try XCTUnwrap(window.contentView, "the sheet's content")
        let drawn = try drawing(of: view)
        let picture = try bitmap(width: drawn.pixelsWide, height: drawn.pixelsHigh, size: view.bounds.size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
        NSBezierPath(roundedRect: view.bounds, xRadius: cornerRadius, yRadius: cornerRadius).addClip()
        over(drawn, in: view.bounds)
        NSGraphicsContext.restoreGraphicsState()
        return picture
    }

    /// Draw `rep` over what is there. `draw(in:)` copies, transparent pixels
    /// and all.
    private static func over(
        _ rep: NSBitmapImageRep, in rect: NSRect, operation: NSCompositingOperation = .sourceOver
    ) {
        rep.draw(in: rect, from: .zero, operation: operation, fraction: 1,
                 respectFlipped: false, hints: nil)
    }

    /// sRGB, for the web, and 144 dpi, so it reads as @2x.
    private static func pngData(_ rep: NSBitmapImageRep) throws -> Data {
        let srgb = try XCTUnwrap(rep.converting(to: .sRGB, renderingIntent: .default))
        srgb.size = rep.size
        return try XCTUnwrap(srgb.representation(using: .png, properties: [:]))
    }

    private static func outputDirectory() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["GRAFT_SCREENSHOT_DIR"], !path.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_GRAFT_SCREENSHOT_DIR to a folder to write the screenshots")
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

// MARK: - A free Apple ID's Apple TV, through Xcode (opt-in, for review)

/// The Xcode route's screens, drawn into PNGs for review, each at its default
/// and its narrowest width (Add Apple TV at its one width): Add Apple TV on
/// a free Apple ID with two checklist rows to do, a free Apple ID's TV page
/// once its setup is ready, and Settings › Apple TV with the same-Apple-ID
/// line. (Not the offer to
/// install without extensions: it's AppKit's alert, whose glass the window
/// server draws, so an alert never shown draws blank, and showing one is a
/// dialog. `XcodeTVTests.testExtensionsOfferWords` holds its words.)
///
/// **Drawn off screen.** Each window is placed far off every display before
/// it's ordered in, and none is made key: nothing appears on the Mac's
/// screen and nothing takes focus. (The renders above center theirs.) Every
/// command goes to `XcodeTVFixture`'s stand-in `graft`.
extension ScreenshotTests {
    /// Add Apple TV's width, which is fixed.
    private static let freeTVSheetWidths: [(name: String, width: CGFloat)] = [("default", AddAppleTVSheet.width)]
    /// The detail pane: the wiki's 1200-point window with the sidebar at its
    /// ideal 260, and the 900-point minimum with it at its 360 maximum.
    private static let freeTVPaneWidths: [(name: String, width: CGFloat)] = [("default", 940), ("narrow", 540)]

    /// `sheetWindow`, placed off every display.
    private static func offscreenWindow<V: View>(_ view: V, width: CGFloat) -> NSWindow {
        let window = FrontWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(Palette.bg)
        window.contentView = NSHostingView(rootView: view)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFront(nil)
        HostedWindows.track(window)
        fitHeight(window)
        return window
    }

    func test_free_tv_add_apple_tv_two_rows_to_do() async throws {
        let out = try Self.outputDirectory()
        let (xcodeTV, cli) = try await XcodeTVFixture.loaded(rows: XcodeTVFixture.twoFailing, test: self)
        for (name, width) in Self.freeTVSheetWidths {
            let defaults = try scratchDefaults()
            let pairing = AppleTVStore(runner: cli.runner)
            let root = AddAppleTVSheet(store: pairing, settings: SettingsStore(runner: cli.runner), account: .free,
                                       xcodeTV: xcodeTV)
                .frame(width: width)
                .modifier(AppChrome(defaults: defaults))
            let window = Self.offscreenWindow(root, width: width)
            try await settle(window, seconds: 1)
            Self.fitHeight(window)
            try await settle(window, seconds: 0.5)
            try write(Self.picture(ofSheet: window), "free-tv-add-apple-tv-\(name).png", to: out)
            pairing.cancelPairing()
        }
    }

    func test_free_tv_page_ready() async throws {
        let out = try Self.outputDirectory()
        let (xcodeTV, cli) = try await XcodeTVFixture.loaded(rows: XcodeTVFixture.allOK, test: self)
        // The page draws its own TV's answer.
        await xcodeTV.refresh(tv: XcodeTVFixture.tv)
        let config = try await accountTestStore([
            accountEventLine("free"),
            AppPageLayoutBTests.appLine(delivery: "sideload", platform: "tvos", name: "video", displayName: "Video",
                                        bundleId: "com.example.video"),
        ])
        let line = XcodeTVFixture.tvLine.replacingOccurrences(of: #""developer_mode":true"#,
                                                              with: #""developer_mode":true,"registered":true"#)
        let device = try XcodeTVFixture.device(line)
        for (name, width) in Self.freeTVPaneWidths {
            let defaults = try scratchDefaults()
            let page = AppleTVDetailView(
                device: device, appleTV: AppleTVStore(runner: cli.runner), config: config,
                settings: SettingsStore(runner: cli.runner), delivery: DeviceDeliveryStore(runner: cli.runner),
                artwork: ArtworkStore(runner: cli.runner), xcodeTV: xcodeTV
            )
            .frame(width: width, height: 700)
            .modifier(AppChrome(defaults: defaults))
            let window = Self.offscreenWindow(page, width: width)
            try await settle(window, seconds: 1)
            try write(Self.drawing(of: XCTUnwrap(window.contentView)), "free-tv-page-ready-\(name).png", to: out)
        }
    }

    /// A free Apple ID's TV page with one free-signed app (spec §5.6): its
    /// expiry line and Re-sign, in four states. `ends` is how far from now
    /// its profile ends (negative: it ended); `failure` is what a re-sign says
    /// when it fails, pressed once before the picture. `removed`: the loop's
    /// re-sign found the TV without the app (`not_on_tv`), once before the
    /// picture.
    private func freeTVExpiryShot(_ name: String, ends: TimeInterval, failure: String? = nil,
                                  removed: Bool = false) async throws {
        let out = try Self.outputDirectory()
        let tv = XcodeTVFixture.tv
        let stamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(ends))
        let state = #"{"type":"delivery-state","app":"video","kind":"current","summary":"Up to date with the last delivery.","reasons":[],"pushed_at":null,"profile_expires":"\#(stamp)"}"#
        let status = XcodeTVFixture.statusLine(rows: XcodeTVFixture.allOK)
        let gone = #"{"type":"build-end","app":"video","ok":false,"stopped":false,"elapsed_seconds":2.0,"error":"video isn't on Example TV anymore, so Graft didn't put it back.","not_on_tv":true}"#
        let resign = failure.map { "printf 'error: %s\\n' '\($0.replacingOccurrences(of: "'", with: "'\\''"))' >&2; exit 7" }
            ?? (removed ? "printf '%s\\n' '\(gone.replacingOccurrences(of: "'", with: "'\\''"))'; exit 0" : "exit 0")
        let cli = try ScriptCLI(#"""
        case "$*" in
          *" --xcode-tv-status"*) printf '%s\n' '\#(status)' ;;
          *" --delivery-state"*) printf '%s\n' '\#(state)' ;;
          *" --resign-tv "*) \#(resign) ;;
        esac
        exit 0
        """#, test: self)
        let xcodeTV = XcodeTVFixture.store(cli)
        await xcodeTV.refresh(tv: tv)
        await xcodeTV.loadExpiries(tvs: [tv])
        if failure != nil { await xcodeTV.resign(app: "video", tv: tv) }
        if removed {
            await xcodeTV.resignDueApps(busy: false)
            XCTAssertEqual(xcodeTV.rowExpiry(app: "video", tv: tv, now: Date())?.text, XcodeTVExpiry.removed)
        }
        let config = try await accountTestStore([
            accountEventLine("free"),
            AppPageLayoutBTests.appLine(delivery: "sideload", platform: "tvos", name: "video", displayName: "Video",
                                        bundleId: "com.example.video"),
        ])
        let line = XcodeTVFixture.tvLine.replacingOccurrences(of: #""developer_mode":true"#,
                                                              with: #""developer_mode":true,"registered":true"#)
        let device = try XcodeTVFixture.device(line)
        for (size, width) in Self.freeTVPaneWidths {
            let defaults = try scratchDefaults()
            let page = AppleTVDetailView(
                device: device, appleTV: AppleTVStore(runner: cli.runner), config: config,
                settings: SettingsStore(runner: cli.runner), delivery: DeviceDeliveryStore(runner: cli.runner),
                artwork: ArtworkStore(runner: cli.runner), xcodeTV: xcodeTV
            )
            .frame(width: width, height: 700)
            .modifier(AppChrome(defaults: defaults))
            let window = Self.offscreenWindow(page, width: width)
            try await settle(window, seconds: 1)
            try write(Self.drawing(of: XCTUnwrap(window.contentView)), "free-tv-page-\(name)-\(size).png", to: out)
        }
    }

    func test_free_tv_page_expires_in_three_days() async throws {
        try await freeTVExpiryShot("expires", ends: 3 * 86_400 + 3600)
    }

    func test_free_tv_page_stopped_opening() async throws {
        try await freeTVExpiryShot("stopped", ends: -3600)
    }

    func test_free_tv_page_resign_failed() async throws {
        try await freeTVExpiryShot(
            "resign-failed", ends: -3600,
            failure: "Xcode didn't make a new profile yet. Graft tries again within the hour.")
    }

    func test_free_tv_page_removed_from_the_tv() async throws {
        try await freeTVExpiryShot("removed", ends: -3600, removed: true)
    }

    func test_free_tv_settings_same_apple_id() async throws {
        let out = try Self.outputDirectory()
        let (xcodeTV, cli) = try await XcodeTVFixture.loaded(rows: XcodeTVFixture.allOK, sameAppleID: true, test: self)
        XCTAssertTrue(xcodeTV.isReady)
        let settings = SettingsStore(runner: cli.runner)
        settings.announce = { _ in }
        _ = try await settings.loadSettings()
        settings.reseedDraftIfIdle()
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        for (name, width) in Self.freeTVPaneWidths {
            let defaults = try scratchDefaults()
            let card = AppleTVSettingsSection(store: settings, devicesStore: devices, account: .free,
                                              onAddAppleTV: {}, xcodeTV: xcodeTV)
                .padding(Metrics.paneGutter)
                .frame(width: width)
                .background(Palette.bg)
                .modifier(AppChrome(defaults: defaults))
            let window = Self.offscreenWindow(card, width: width)
            try await settle(window, seconds: 1)
            Self.fitHeight(window)
            try await settle(window, seconds: 0.5)
            try write(Self.drawing(of: XCTUnwrap(window.contentView)), "free-tv-settings-\(name).png", to: out)
        }
    }
}
