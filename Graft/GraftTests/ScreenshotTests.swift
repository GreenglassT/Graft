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
/// `docs/superpowers/notes/2.3.1-shots.md` lists every test, the files it
/// writes, what each shows and the fixture behind it.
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

        var bundleId: String { "com.example.\(name)" }
    }

    /// A device, named for its model, as a person names theirs.
    private struct PlaceholderDevice {
        let udid: String
        let name: String
        let model: String
        var liveContainer = true
        var isDefault = false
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

    /// Add App's: the App Store's icons for the search results, and `clips`
    /// already added, which the results mark.
    private static let marketing = Fixture(apps: apps, open: "clips", devices: [phone], hasBuild: true)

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
    /// and iPad mini connected, Clips and Photos marked under Update All
    /// (2), and Photos' update line with Update & Install.
    ///
    /// 1100×706, about the smallest window where nothing is cut, with the
    /// sidebar at its usual 260: Photos' header beside Build & Install, its
    /// App Store line beside its two gets, every bundle id in the sidebar,
    /// and the sidebar down to Settings (706 is the list's own height, two
    /// devices and Update All included). At 900 wide the header or the
    /// sidebar's ids are cut, and the App Store line always is.
    func test_main_window() async throws {
        let out = try Self.outputDirectory()
        let session = try await openMain(Self.withUpdates, size: NSSize(width: 1100, height: 706))
        try write(Self.picture(ofWindow: session.window), "graft-main-window.png", to: out)
    }

    // MARK: The wiki's

    /// Getting Started: the main window as a new user sees it, apps added
    /// and one open, nothing staged, built or plugged in.
    func test_wiki_getting_started_main() async throws {
        try await wikiShot(Self.newUser.opening("clips"), "getting-started-main.png")
    }

    /// Getting an IPA: an app with no IPA yet, so Source IPA offers the drop
    /// area, Choose IPA… and the App Store's two gets.
    func test_wiki_ipa_drop() async throws {
        try await wikiShot(Self.newUser.opening("forum"), "ipa-drop.png")
    }

    /// Building and Delivery: an app ready to build, its IPA staged and two
    /// tweaks attached, with no phone plugged in.
    func test_wiki_app_ready() async throws {
        try await wikiShot(Self.newUser.opening("photos"), "app-ready.png")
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

    /// The device bar with its Change menu open, over Photos' pane: both
    /// devices, the default checked, then Open Settings. The menu opens where
    /// macOS opens a pull-down, its left edge on the button's, so it hangs
    /// past the window's right edge; what's past the window is transparent.
    /// The homepage's is the window's right end, with the whole menu.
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
        let left = right - Self.beyondSize.width
        let top = Self.quietTop(in: open, xs: left...(pane.maxX - 4), preferred: pane.minY + 4, reach: 4,
                                height: Self.beyondSize.height)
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

    /// Get an older version…'s sheet, with Photos held at 1.2.0, the older of
    /// two builds of that number: "1.2.0 (build 1 of 2)", held and staged.
    /// Then Photos' pane, where the Source IPA section's App Store line says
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
        let title = try frame("Source IPA") { text($0).caseInsensitiveCompare("Source IPA") == .orderedSame }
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
        let cli = try fakeCLI(Self.marketing)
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
    private func writePaneTop(_ picture: NSBitmapImageRep, of window: NSWindow, _ name: String) throws {
        let out = try Self.outputDirectory()
        let pane = try Self.paneRect(of: window)
        let top = Self.quietTop(in: picture, xs: pane.minX...(pane.maxX - 4), preferred: pane.minY + 4, reach: 4,
                                height: Self.startHeight)
        try write(Self.cropped(picture, to: NSRect(x: pane.minX, y: top, width: pane.width,
                                                   height: Self.startHeight)), name, to: out)
    }

    // MARK: Hosting the main window

    /// A hosted `ContentView` and what drives it.
    private struct Session {
        let window: NSWindow
        let cli: FakeCLI
        let config: ConfigStore
        let appUpdates: AppUpdatesStore
    }

    /// `ContentView` on `selection` (the fixture's open app by default), as
    /// `GraftApp` hosts it, with the update check on, once the pane has
    /// everything it loads and the check has answered.
    private func openMain(
        _ fixture: Fixture, size: NSSize, selection: SidebarItem? = nil
    ) async throws -> Session {
        let cli = try fakeCLI(fixture)
        let defaults = try scratchDefaults()
        let hold = TerminationHold(control: InertControl())
        let config = ConfigStore(runner: cli.runner, notify: { _ in }, hold: hold)
        let appUpdates = AppUpdatesStore(runner: cli.runner, config: config, defaults: defaults,
                                         now: Date.init, hold: hold)
        let shown = selection ?? .app(fixture.open)
        let root = ContentView(store: config, selection: shown, adminShell: NoAdminShell(), appUpdates: appUpdates)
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
            try await settle(window, seconds: 2)
        } catch {
            print("ScreenshotTests ran, before it stopped:\n" + cli.argv().joined(separator: "\n"))
            throw error
        }
        print("ScreenshotTests ran:\n" + cli.argv().joined(separator: "\n"))
        return Session(window: window, cli: cli, config: config, appUpdates: appUpdates)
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
            #"{"type":"device-brief","udid":"\#($0.udid)","connection_type":"USB"}"#
        } + [devicesEnd]
        for device in devices {
            files["lc-\(device.udid)"] = [liveContainerStatus(device)]
            files["info-\(device.udid)"] = [deviceInfo(device)]
        }

        files["list"] = listLines(fixture.apps)
        files["states"] = fixture.apps.map(deliveryState)
        files["check"] = [#"{"type":"preflight-end","ok_count":12,"fail_count":0,"account":"paid"}"#]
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
        // nothing staged counts as an update available.
        files["cached"] = [open.staged
            ? #"{"type":"cached-ipa","app":"\#(open.name)","exists":true,"bundle_id":"\#(open.bundleId)","version":"\#(open.version)","filename":"\#(ipa)","path":"/cache/\#(ipa)","size_bytes":86245376}"#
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
        files["settings"] = [#"{"type":"settings","default_device_udid":\#(defaultDevice),"archive_keep":2,"signing_cert":"/signing/development.p12","signing_profile":"/signing/wildcard.mobileprovision","signing_team_id":"ABCDE12345","app_store_connect":{"key_id":"EXAMPLEKEY","issuer_id":"00000000-0000-0000-0000-000000000000","key_file":"/keys/AuthKey_EXAMPLEKEY.p8","key_file_exists":true}}"#]
        files["status"] = [#"{"type":"appstore-status","ipatool":{"path":"/ipatool","present":true,"version":"2.8.0","signed_in":true,"warning":null,"email":"someone@example.com","legacy_signin":false,"source":"bundled"},"unfairplay":{"path":"/unfairplay","present":true,"version":"v0.4.0","enrolled":true,"model_dir":"/model"},"setup_commands":[]}"#]
        files["search"] = [
            searchResult(1, "photos", "Example Photos", price: "0", formatted: "Free", icon: "\(icons)/com.example.photos.png"),
            searchResult(2, "clips", "Example Clips", price: "0", formatted: "Free", icon: "\(icons)/com.example.clips.png", configuredAs: "clips"),
            searchResult(3, "audio", "Example Audio", price: "0", formatted: "Free", icon: "\(icons)/com.example.audio.png"),
            searchResult(4, "video", "Example Video", price: "2.99", formatted: "$2.99", icon: "\(icons)/com.example.video.png"),
            searchResult(5, "forum", "Example Forum", price: "0", formatted: "Free", icon: "\(icons)/com.example.forum.png"),
            #"{"type":"appstore-search-end","term":"\#(searchTerm)","country":"\#(searchCountry)","count":5}"#,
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
            lines.append(#"{"type":"app","name":"\#(app.name)","bundle_id":"\#(app.bundleId)","preferred_version":"\#(app.preferredVersion)","tweaks":[\#(tweaks)],"display_name":\#(displayName),"delivery":"\#(app.delivery)","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6,"account":"paid","lc_bundle_id":null,"profile_override":null,"store_country":"US","needs_developer_mode":\#(app.needsDeveloperMode)}"#)
        }
        return lines + apps.map(deliveryState)
    }

    private static func deliveryState(_ app: PlaceholderApp) -> String {
        let pushed = #""pushed_at":"2026-11-20T16:20:00+00:00""#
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
        let liveContainer = device.liveContainer ? #""com.example.livecontainer""# : "null"
        return #"{"type":"device","udid":"\#(device.udid)","name":"\#(device.name)","model":"\#(device.model)","ios_version":"26.1","connection_type":"USB","livecontainer_bundle_id":\#(liveContainer),"livecontainer_known":true,"is_default":\#(device.isDefault)}"#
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
        return #"{"type":"device-info","udid":"\#(device.udid)","reachable":true,"total_bytes":\#(iPad ? 128_000_000_000 : 256_000_000_000),"free_bytes":\#(iPad ? 40_265_318_400 : 91_728_093_184),"battery_percent":\#(iPad ? 64 : 82),"battery_charging":false,"developer_mode":true}"#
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
                .tint(Palette.accentSelect)
                .defaultAppStorage(defaults)
        }
    }

    private func scratchDefaults() throws -> UserDefaults {
        let name = "ScreenshotTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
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
        let element = node.element
        let frame = AccessibilityTree.offMain { () -> CGRect? in
            guard let position = AccessibilityTree.attribute(element, kAXPositionAttribute),
                  let size = AccessibilityTree.attribute(element, kAXSizeAttribute)
            else { return nil }
            var origin = CGPoint.zero
            var extent = CGSize.zero
            AXValueGetValue(position as! AXValue, .cgPoint, &origin)
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
            return CGRect(origin: origin, size: extent)
        } ?? nil
        let onScreen = try XCTUnwrap(frame, "\(node.name) has no frame")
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
    /// "Make … the default" when there is one to make, and Open Settings.
    private static func changeMenuLines(_ devices: [DeviceRecord]) -> [MenuLine] {
        let current = BuildTargetBar.currentTarget(devices: devices, pick: nil)
        var lines = devices.map {
            MenuLine(title: BuildTargetBar.menuLabel($0, delivery: .livecontainer), checked: $0.udid == current)
        }
        if !devices.isEmpty { lines.append(MenuLine(title: "", separator: true)) }
        if let candidate = BuildTargetBar.makeDefaultCandidate(devices: devices, pick: nil) {
            lines.append(MenuLine(title: "Make \(candidate.name) the default"))
        }
        lines.append(MenuLine(title: "Open Settings"))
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
    /// app's tint (`GraftApp`'s `.tint(Palette.accentSelect)`), in the shape
    /// macOS gives it.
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
    /// the highlight in the app's tint, the vibrant text through its own color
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
