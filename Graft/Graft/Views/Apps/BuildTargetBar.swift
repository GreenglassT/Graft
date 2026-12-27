import SwiftUI

/// Where the next build of this app is about to land.
///
/// An enum rather than a formatted `String?`, because the answers are not
/// shades of the same sentence. There are three groups of them: one says where
/// the build lands, one says it deliberately lands nowhere, and six say this
/// pane cannot promise a destination — each for a different reason, with a
/// different remedy. Rendering them from one optional string would either lose
/// that distinction or smuggle it back in by inspecting the prose.
///
/// Eight cases is a lot for one line of text, and the count is the point: every
/// one of them was a sentence this bar had been getting wrong. The list grew
/// from three when a review asked what the resolver could actually *see* —
/// `devices` alone cannot tell "nothing is connected" from "nobody has looked
/// yet" or from "something is connected that we could not read", and it knows
/// nothing at all about the options the build will carry.
///
/// **The sentences, longest first, because they are what has to fit one line at
/// the app's 900pt minimum width.** Counted with "iPhone 15 Pro" and "iPad Air"
/// where a sentence names a device: `.fallback` 85 characters, `.noDevice` 81,
/// `.overrideUnreadable` 80, `.thisBuild` 77, `.overrideMissing` 72,
/// `.defaultUnreadable` 71, `.liveContainerMissing` 36 (and 49 on a second line,
/// with Switch to Sideload after it),
/// `.fallback` with no default set 65, `.unreadable` 64 at two phones and one
/// more per decimal digit of the count, `.notDelivering` up to 63 when it
/// speaks up about several devices, `.defaultMissing` 60, `.noDefault` 60,
/// `.notDelivering` up to 55 when it stays quiet ("Install skipped …"),
/// `.notDelivering` 47 when it speaks up about a
/// chosen device, `.notDelivering` 36 when it speaks up about
/// an empty bench, `.scanning` 20. The two longest put their parenthetical and
/// their "· then …" at the lowest `layoutPriority`, so those give first.
///
/// A paid account's missing LiveContainer takes two lines, its offer of
/// Sideload under the fact: as one 90-character sentence it was cut, and
/// `AppDetailLayoutTests` reads the two back off the accessibility tree to
/// hold them to the minimum width.
///
/// This inventory is documentation and nothing more — **no test can hold it to
/// account, and one used to claim it could.** Every sentence below renders
/// `lineLimit(1)` with `.truncationMode(.tail)`, and a `Text` that truncates
/// stops demanding width; that is what truncating *is*. So a layout assertion
/// measures the identical pane whether the line fitted or lost its tail, and
/// two cases in `AppDetailLayoutTests` spent their doc comments claiming
/// otherwise. Substituting a 504-character string for either sentence left both
/// of them green. Keep the counts honest by recounting them, not by trusting a
/// suite to fail.
///
/// It also makes the decision testable without touching a view. Asserting on a
/// rendered SwiftUI body is expensive and brittle — the same reason
/// `DeviceSidebarRow.subtitle(for:)` and `DeliveryKind.statusLabel` are
/// members of a type — and the part worth pinning here is a pure function of
/// what the last scan saw and what the next build will carry.
enum BuildTarget: Equatable {
    /// A connected phone is marked as the default, so the destination is known.
    case device(name: String, mode: String)
    /// A device picked for the next Build & Install only (the bar's Change,
    /// or Build options' Device), connected. `then` is where the build after
    /// it goes: "back to iPhone 15 Pro", or `BuildTargetBar.askEachTime`. The
    /// pick goes when that build ends (`ConfigStore.launchBuild`). An update
    /// never takes it: it goes to the device the app was last delivered to.
    case thisBuild(name: String, mode: String, then: String)
    /// Nothing picked, and spec §5b's table chose: the only device connected,
    /// because the default isn't ("iPhone 15 Pro, your default, isn't
    /// connected") or none is set ("no default device is set"). Nil when none
    /// is set and it's the only device Graft knows (2.3.2): with nothing to
    /// choose between, a reason reads as a problem.
    case fallback(name: String, mode: String, because: String?)
    /// The default is set and not connected, several others are, and none
    /// was picked: the person picks, and Build & Install waits.
    case defaultMissing(name: String)
    /// The default is on the bus and the CLI couldn't describe it. The build
    /// still goes there (the CLI's usbmux listing sees a locked phone) and
    /// may fail at the install.
    case defaultUnreadable(name: String)
    /// A LiveContainer app, and the device the build goes to has none, as a
    /// listing that could read its apps said (`DeviceRecord.livecontainerKnown`).
    /// Build & Install waits. `kind` is "iPhone", "iPad", "iPod touch" or
    /// "device" (`deviceKind`). `sideload`: the account is known to be paid,
    /// so the app could be switched to Sideload instead, and the bar says so.
    case liveContainerMissing(name: String, udid: String, kind: String, sideload: Bool = false)
    /// Several devices are connected, Settings names no default (Ask each
    /// time), and none was picked for Build & Install: the person picks, and
    /// Build & Install waits (spec §5b's table).
    ///
    /// **Not a tie to break.** `installer.resolve_target` raises "several
    /// devices are connected: pick one" here, so the bar must not guess a
    /// name either: picking the first device would print a confident
    /// destination the CLI then refuses. With a default set and absent, the
    /// same row is `.defaultMissing`, which can name it.
    case noDefault
    /// Nothing is connected at all.
    case noDevice
    /// The device picked for Build & Install (Change, or Build options' Device) is not connected.
    ///
    /// **Not `.noDefault`.** That case means "nothing is marked" — the config
    /// is quiet and the CLI will pick something. This one is the user having
    /// said exactly which phone, and that phone not being here:
    /// `installer.select_device` walks the connected list for the requested
    /// udid and raises "requested device … not connected" when it is missing,
    /// so the build has a known outcome rather than an unpredictable one. It
    /// earns its own case because the two need opposite advice — plug *that*
    /// phone in or clear the pill, versus mark one in Settings.
    ///
    /// Carries the udid, which is what the CLI's own error quotes, and the
    /// device's name when anything still knows it: the name the pick was
    /// made with (`ConfigStore.devicePickName(for:)`), else the remembered
    /// one (`device-seen`). Build & Install waits on it (`blocksBuild`), with
    /// ✕ as the way out, rather than failing minutes in.
    case overrideMissing(udid: String, name: String? = nil)
    /// The phone picked for Build & Install is on the bus, and the CLI could not
    /// describe it.
    ///
    /// **Split out of `.unreadable`, which this situation was violating the
    /// definition of.** That case says "phones are on the bus that the CLI could
    /// not describe, *and none that it could*" — an answer about the bench as a
    /// whole, reached only when `devices` is empty. The override branch was
    /// returning it with `devices` non-empty: chosen phone locked, a perfectly
    /// readable phone on the next port, and the bar said "3 connected phones
    /// couldn't be read." Three facts wrong in one line — the bench was not the
    /// problem, the readable phone was irrelevant, and the count was not even
    /// the reason for the state. The one actionable fact, that the phone *you
    /// chose* is locked, was the one thing not said.
    ///
    /// Carries the udid rather than a count for that reason: the count belongs
    /// to a question nobody asked here. Like `.overrideMissing` it cannot carry
    /// a name — a phone the CLI could not describe has no name to carry, which
    /// is the definition of the case.
    ///
    /// **Not a certain failure**, which is why it stays distinct from
    /// `.overrideMissing` rather than folding into it. `installer.select_device`
    /// walks `list_connected_devices_with_transport()`, and that is a bare
    /// usbmux enumeration through pymobiledevice3 with no lockdown query, so
    /// a passcode-locked phone is in the list it walks. The build resolves this
    /// udid and then may fail later, at the install, for a different reason.
    case overrideUnreadable(udid: String)
    /// No device scan has completed, so an empty list means nothing yet.
    ///
    /// `DevicesStore.hasLoaded` exists for exactly this and argues it at
    /// length; `SidebarView` has read it as the difference between "No devices
    /// connected" and "Looking for devices…" since before this bar was written.
    /// A full `--devices` costs 0.90–1.03s per phone in lockdown handshakes, so
    /// this is a second of every launch — and it is not only a moment:
    /// `ContentView`'s listing runs inside `.task(id: controlActiveState)` and
    /// is torn down when the window stops being frontmost, so a scan the user
    /// interrupted by cmd-tabbing leaves the list empty and unearned
    /// indefinitely. Amber "a build has nowhere to install" is the wrong thing
    /// to hold up in either window.
    case scanning
    /// Phones are on the bus that the CLI could not describe, and none that it
    /// could.
    ///
    /// **The case that must not be `.noDevice`.** `DevicesStore.deviceErrors`
    /// exists because a locked or untrusted phone lands there instead of in
    /// `devices`, and its doc says why it matters in the same words: "'no
    /// devices connected' sends them looking for a cable when the cable is
    /// fine and the phone is locked." `SidebarView` guards its own empty state
    /// on `devices.isEmpty && deviceErrors.isEmpty` for this reason; this bar
    /// printed the sentence that store explicitly warns against.
    ///
    /// The "and none that it could" half is load-bearing and was once only
    /// aspirational: see `.overrideUnreadable`, which exists because the
    /// override branch used to return this case with readable phones in the
    /// list. Reaching it now requires `devices.isEmpty`, so the count really is
    /// the whole bench.
    case unreadable(count: Int)
    /// The build carries an option that stops it reaching any phone, so the
    /// destination question is moot.
    ///
    /// **Carries the option, not its prose.** It used to carry
    /// `reason: String` off `EffectiveDelivery.notDeliveringReason`, and that
    /// string is where this case's defect lived: "Dry run" and "Install
    /// skipped" are one type to the resolver and two completely different
    /// promises about the phone. See `BuildOptions.Option.stillResolvesDevice`
    /// — `--skip-install` stops `cli.py` looking for a device at all, while
    /// `--dry-run` resolves one and only then declines to use it. Recovering
    /// the difference by matching the sentence back against those two literals
    /// would make the wording load-bearing, so the option itself is what is
    /// carried and every derived fact hangs off it.
    ///
    /// **Carries the answer it suppressed, too.** `notDelivering` outranks every
    /// device state — rightly, for `--skip-install` — but outranking is not the
    /// same as being irrelevant, and for a dry run it is not irrelevant at all.
    /// `device` is what `target(...)` would have said with the option absent,
    /// obtained by recursing with `notDelivering: nil`, so the bar can be quiet
    /// about a device problem that genuinely cannot bite and speak up about one
    /// that certainly will. `indirect` because of exactly that nesting; the
    /// recursion is one level deep by construction, since the inner call passes
    /// nil.
    indirect case notDelivering(option: BuildOptions.Option, device: BuildTarget)
    /// A `delivery: sideload` app in a config for a free Apple ID. Nothing on
    /// the bench matters: the CLI refuses every build of it, dry runs and
    /// skipped installs included, before it looks for a device.
    case needsPaidAccount
    /// An Apple TV app on a free Apple ID whose Xcode setup isn't ready yet
    /// (spec §5.1): the CLI refuses every build of it until the checklist
    /// in Settings › Apple TV passes. The bar says so, with the way there.
    case needsXcodeTVSetup
    /// The same app while the first check of Xcode's setup runs: Build &
    /// Install waits, in a neutral word, with nothing to do yet.
    case checkingXcodeTV

    /// The device a build started on this answer goes to, by name, or nil
    /// when it goes nowhere this bar can name: what a Sideload build's status
    /// line and Stop's question call the device.
    var deliveryDevice: String? {
        switch self {
        case let .device(name, _), let .thisBuild(name, _, _), let .fallback(name, _, _),
             let .defaultUnreadable(name):
            return name
        case .defaultMissing, .liveContainerMissing, .noDefault, .noDevice, .overrideMissing,
             .overrideUnreadable, .scanning, .unreadable, .notDelivering, .needsPaidAccount,
             .needsXcodeTVSetup, .checkingXcodeTV:
            return nil
        }
    }

    /// Whether this answer wants something done about it — amber on the bar
    /// rather than muted — and the one place that decision is written.
    ///
    /// `tint` and `sentence` both read it instead of switching separately: a
    /// color and a wording that disagree about whether something is wrong is
    /// worse than either being wrong alone. `DeliveryKind.needsAttention`
    /// records what the other direction cost — there, the wording *was* the
    /// decision until a fourth state needed words and nearly badged them all.
    ///
    /// The interesting case is the last. A build that delivers nothing is
    /// normally nothing to fix — it is what the user asked for — but a **dry
    /// run still resolves a device**, so a dry run against an empty bench is a
    /// build that is already certain to die in `select_device`. Reassuring the
    /// user in muted gray that "nothing reaches a device on this build" is, for
    /// that run, a lie of omission about a failure that has already been
    /// decided. The usual argument for silence — a false alarm costs more than
    /// a silence, because it is the one that sends someone looking for a cable
    /// — is about *speculative* device problems. This one is not speculative.
    var needsAttention: Bool {
        switch self {
        case .noDefault, .overrideMissing, .overrideUnreadable, .unreadable,
             .needsPaidAccount, .needsXcodeTVSetup, .defaultMissing, .defaultUnreadable, .liveContainerMissing:
            return true
        // Nothing is wrong with an empty bench (B4): Build & Install waits for
        // a device, and the bar says so in a neutral voice.
        case .device, .scanning, .thisBuild, .fallback, .noDevice, .checkingXcodeTV:
            return false
        case let .notDelivering(option, device):
            return option.stillResolvesDevice && device.isCertainDeviceFailure
        }
    }

    /// The half-sentence naming what is wrong, for the answers a build that
    /// resolves a device is *guaranteed* to fail on — nil for every other
    /// answer, which is what makes it the definition of "guaranteed" as well as
    /// the wording for it.
    ///
    /// Three are guaranteed, each by a `raise` in `installer.resolve_target`
    /// with nothing conditional in front of it: an empty list raises "no iOS
    /// devices connected", a `--device` that is not in the list raises
    /// "requested device … not connected", and several devices with none the
    /// default and none picked raise "several devices are connected: pick
    /// one" (`.noDefault`, `.defaultMissing`).
    ///
    /// The rest are deliberately absent, and each for its own reason rather
    /// than for want of checking:
    ///
    ///  - `.unreadable` and `.overrideUnreadable` — the list `select_device`
    ///    walks comes from a usbmux enumeration (`preflight.
    ///    list_connected_devices_with_transport`, through pymobiledevice3)
    ///    without a lockdown query, so a phone that defeated the descriptive
    ///    scan is still in it. The build resolves and may fail later, at the
    ///    install, which is a different claim and not one to make here.
    ///  - `.scanning` — nothing has looked yet, so there is nothing to be
    ///    certain about.
    ///  - `.notDelivering` — unreachable: the only construction of that case
    ///    recurses with `notDelivering: nil`.
    ///
    /// Phrased to follow a reason ("Dry run, and …") rather than as a standalone
    /// line, because that is its only call site and a clause that reads as a
    /// sentence on its own invites one.
    var certainFailureClause: String? {
        switch self {
        case .noDevice: return "no device is connected."
        case .overrideMissing: return "the chosen device isn't connected."
        case .noDefault, .defaultMissing: return "several devices are connected and none was chosen."
        case .device, .overrideUnreadable, .scanning, .unreadable, .notDelivering,
             .needsPaidAccount, .needsXcodeTVSetup, .checkingXcodeTV, .thisBuild, .fallback, .defaultUnreadable,
             .liveContainerMissing:
            return nil
        }
    }

    /// Whether a build that gets as far as resolving a device is guaranteed to
    /// fail on this answer.
    ///
    /// Derived from the clause rather than switching a second time. The two
    /// were separate switches for one revision of this file, which is one
    /// revision longer than a codebase that has already watched
    /// `DeliveryKind.needsAttention` and its wording drift apart should allow:
    /// a state added to one list and not the other would render amber with no
    /// sentence, or a sentence with no amber.
    var isCertainDeviceFailure: Bool { certainFailureClause != nil }

    /// Whether Build & Install waits: a device to pick, a picked device that
    /// isn't connected, no device at all, or no LiveContainer on the device
    /// the build would go to (spec §5b). Only for a build that
    /// installs: a dry run or a skipped install is `.notDelivering`, which
    /// never waits.
    var blocksBuild: Bool {
        switch self {
        // `.noDevice` too (B4): `select_device` raises "no iOS devices
        // connected", which reached the pane as a red failure card.
        case .noDefault, .defaultMissing, .liveContainerMissing, .overrideMissing, .noDevice:
            return true
        case .device, .thisBuild, .fallback, .defaultUnreadable,
             .overrideUnreadable, .scanning, .unreadable, .notDelivering, .needsPaidAccount,
             .needsXcodeTVSetup, .checkingXcodeTV:
            return false
        }
    }

    /// "iPad", "iPod touch" or "iPhone", from a product type such as
    /// `iPad13,16`: how a sentence names the kind of device ("the iPad's
    /// page"), as the CLI does (`devices.family_from_lockdown`). A model
    /// none of them starts is a "device": not guessed to be an iPhone.
    static func deviceKind(model: String) -> String {
        if model.hasPrefix("iPad") { return "iPad" }
        if model.hasPrefix("iPod") { return "iPod touch" }
        if model.hasPrefix("iPhone") { return "iPhone" }
        return "device"
    }

    /// The bar's sentence for `.noDevice` (D§6.1 item 9), beside Build
    /// without installing (`NoDeviceLine`).
    static let noDeviceLine = NoDeviceLine.text(.ios)

    /// The bar's sentences for the devices the CLI couldn't read (B1): what
    /// to do, on the line, not only on a tooltip.
    static func unreadableLine(count: Int) -> String {
        "\(pluralized(count, "connected device")) couldn't be read: unlock \(count == 1 ? "it" : "them") "
            + "and tap Trust."
    }

    static func defaultUnreadableLine(name: String) -> String {
        "\(name), your default, couldn't be read: unlock it and tap Trust."
    }

    static let overrideUnreadableLine = "The device chosen for Build & Install couldn't be read: "
        + "unlock it and tap Trust."

    /// The bar's sentence for `.needsPaidAccount`: short, because the bar is
    /// one line; the tooltip has the rest. Switch to LiveContainer beside it
    /// is the way on (`BuildTargetBar.switchOffer`), but for an Apple TV app.
    static let needsPaidAccountLine = "Sideload needs a paid Apple Developer account."
}

/// The line saying where Build & Install will put what it makes: a band under
/// the app pane's header, or the first line of the page's build card
/// (`inCard`, D§6.1 set 2).
///
/// The pane's oldest defect was that the build target is a setting you cannot
/// see from the screen that acts on it: `default_device_udid` lives in
/// Settings, the button lives here, and with two phones on the bench nothing
/// on this pane said which one was about to receive a 130 MB IPA.
///
/// As a band, it's pinned above the `ScrollView` rather than placed inside
/// it, because it annotates Build & Install, pinned in the header there — a
/// destination label that scrolls away from the button it describes is no
/// better than no label. In the build card it's beside Build & Install, and
/// the two scroll together. What follows is about the band.
///
/// **Which axis that puts at risk was predicted wrong and then measured, so the
/// measurement is what is recorded here.** The rule this pane's other sections
/// follow — above a scroll view an unbounded *height* demand escapes into the
/// window (a header injection once demanded 2267pt in a 560pt window, pushing
/// the titlebar to y = −52), inside one the scroll view absorbs height and
/// *width* escapes instead — is about a vertical stack of wrapping text. This
/// is a single-row `HStack`, and nothing in it can wrap: an over-wide item
/// makes the row wider, not taller. A 200-character `Text` with a plain
/// `.fixedSize()` injected beside the sentence took the pane to **1590pt of
/// width in a 900pt window** and left its height entirely within tolerance.
///
/// So the guard that matters for this bar is the width assertion in
/// `AppDetailLayoutTests`, which was added for it — the height one that already
/// existed would have passed straight through the injection. Practically: every
/// string here is `lineLimit(1)`, and the one unbounded string (a device name)
/// is the one carrying negative `layoutPriority`.
///
/// **How much that width assertion can actually see, measured rather than
/// assumed, because a review found the surrounding claims were neither.** With
/// `.fixedSize()` injected into `missing`/`pending`, the pane in a 900pt window
/// stays at 900pt for a sentence of 84 characters and reaches 907pt at 86 — so
/// the tripwire sits at roughly **85 characters**, measured when the longest
/// sentence was `.noDevice`'s 58; `.fallback` (85) now reaches it, which is why
/// its parenthetical truncates first. That slack is the honest
/// scope of the guard: it catches a structural regression that demands width,
/// once the demand is large enough to cross the gap, and it catches nothing at
/// all about a sentence that merely got longer, because `lineLimit(1)` means a
/// longer sentence demands no more width than a short one.
///
/// Two consequences worth keeping: a `.fixedSize()` on a *short* label here
/// would slip through, and the sentence inventory on `BuildTarget` is
/// documentation that has to be maintained by hand.
struct BuildTargetBar: View {
    let target: BuildTarget
    /// The connected devices, for the Change menu (`DevicesStore.devices`).
    var devices: [DeviceRecord] = []
    /// The app's delivery mode: the menu says whether LiveContainer is on a
    /// device only for a LiveContainer app.
    var delivery: DeliveryMode = .livecontainer
    /// This app's pick for its next Build & Install
    /// (`ConfigStore.devicePick(for:)`), or nil. The ✕ shows while there is one.
    var pick: String? = nil
    /// Pick a device for this app's next Build & Install; nil clears the pick
    /// (`ConfigStore.pickDevice(_:for:)`).
    var onPick: (String?) -> Void = { _ in }
    /// "Make … the default": write `default_device_udid`
    /// (`SettingsStore.makeDefaultDevice`).
    var onMakeDefault: (String) -> Void = { _ in }
    /// Open Set Up LiveContainer for a device (spec §5c), for "LiveContainer
    /// isn't on …": `ContentView` presents the sheet over the app pane. Nil
    /// offers no button.
    var onSetUpLiveContainer: ((String) -> Void)? = nil
    /// What the menu's last item does (`settingsRow(platform:)`): in the
    /// app, select the Settings section at that row.
    ///
    /// A closure rather than a `Binding<SidebarItem?>` reached for from here:
    /// `ContentView` owns `selection`, and this bar has no other reason to know
    /// that a sidebar exists.
    ///
    /// The item *navigates*; the menu deliberately does not lift Settings'
    /// picker into a popover. That picker writes the moment it changes, with
    /// its own failure line and its own ordering of writes
    /// (`SettingsStore.AtOnce`), so an inline copy would mean a second write
    /// path to the same config key with neither. "Make … the default" is the
    /// one exception, and it writes that one key and leaves an edited draft
    /// alone (`SettingsStore.makeDefaultDevice`).
    let onChange: () -> Void
    /// Open an Apple TV's page, whose checklist explains a wait for Xcode's
    /// setup judged for that TV (`xcodeTVPage`): `ContentView` selects it.
    /// Nil offers no button for it.
    var onOpenTV: ((String) -> Void)? = nil
    /// An Apple TV app's bar (2.6): its words name Apple TVs and Settings ›
    /// Apple TV, never a cable (`line(for:platform:)`).
    var platform: AppPlatform = .ios
    /// `ConfigStore.account`, passed by the page as it passes the delivery
    /// and the platform: it names the LiveContainer button beside
    /// "LiveContainer isn't on …" by the device page's rule
    /// (`setUpButton(account:)`). Nil, not known yet, is named as a paid
    /// account is, as on the device page.
    var account: AccountMode? = nil
    /// The Apple TV the build goes to isn't answering on the network, by
    /// the last listing (`unreachableNote`): its name, for a line under the
    /// sentence. Nil for no line.
    var unreachable: String? = nil
    /// Why Change has none of the devices around (`otherPlatformNote`): a
    /// line under the sentence, or nil for none.
    var otherPlatformNote: String? = nil
    /// Connected devices the CLI couldn't read, beside readable ones
    /// (`moreUnreadableNote`): a line under the sentence, or nil for none.
    var moreUnreadable: String? = nil
    /// Build without installing, beside `.noDevice`'s sentence
    /// (`NoDeviceLine`); nil shows the sentence alone.
    var buildWithoutInstalling: WithoutInstalling? = nil
    /// The device line in the app page's build card (D§6.1 set 2), rather
    /// than the band across the page: no band of its own, Change right after
    /// the sentence, and every line wraps rather than cutting a long device
    /// name short. The card sits in the page's scroll view, which takes the
    /// height; the band sits above it, where a line that wrapped would push
    /// the header off the top.
    var inCard = false

    /// Build without installing's state and press, which the page owns.
    struct WithoutInstalling {
        let isDisabled: Bool
        let help: String
        let action: () -> Void
    }
    /// The page's Switch to LiveContainer or Switch to Sideload: drawn on
    /// the line that offers that switch (`switchOffer`), and nowhere else.
    /// Nil draws none.
    var deliverySwitch: DeliverySwitch? = nil
    /// Says the bar's new line to VoiceOver when its answer changes
    /// (`announcement`): a device plugged in or picked moves the destination
    /// with nothing else on screen saying so. A test listens.
    var announce: (String) -> Void = { VoiceOverAnnouncement.thisMac.post($0) }

    /// Which phone a build started right now would be delivered to.
    ///
    /// The order of the guards is the whole function.
    ///
    /// **`overrideUDID` is answered first**, before "nothing connected" and
    /// before "nothing marked". It is this app's pick for Build & Install (the
    /// bar's Change menu or Build options' Device picker), and it does not
    /// *refine* the default — it replaces it: `installer.resolve_target`
    /// installs on an explicit `--device` and nowhere else, so the pick makes
    /// `default_device_udid` irrelevant for that build. Reading the marked phone first was the defect this parameter
    /// exists for: with a device chosen in Build options, the bar named the
    /// default while the build went to the other phone, forty points from a
    /// `device: <name>` pill naming the one it was really going to.
    ///
    /// An empty device list satisfies both that guard and the `.noDevice` one,
    /// and of the two only this one survives plugging a phone in — with
    /// `--device X` on the command line the build keeps failing until X
    /// specifically is back, so "no device is connected" would send the user to
    /// find a cable and then say the same thing again about the phone they just
    /// plugged in.
    ///
    /// nil and "" are both "let the CLI pick", the same equivalence
    /// `BuildOptions.activeOptions` and `cliArgs` make — an empty string
    /// treated as a choice would announce a missing device for a build whose
    /// command line carries no `--device` at all.
    ///
    /// Then, unchanged: "nothing connected" before "nothing marked", because an
    /// empty list satisfies both and only the first is the useful thing to say.
    ///
    /// Then spec §5b's table, as `installer.resolve_target` reads it: the
    /// marked default; else, when exactly one device is on the bus, that one
    /// (`.fallback`, saying why); else the person picks (`.defaultMissing`
    /// when the absent default can be named from `remembered`, `.noDefault`
    /// when none is set). A locked phone counts, because the CLI's usbmux
    /// listing sees it: `devices.count + deviceErrors.count` is the bench.
    /// `remembered` is `DevicesStore.remembered`, the `device-seen` events.
    /// A LiveContainer app whose target has no LiveContainer, as a listing
    /// that could tell said, is `.liveContainerMissing` instead.
    ///
    /// `delivery` is the *app's* configured mode, not anything read off the
    /// device. A phone can have LiveContainer installed and still be the target
    /// of a sideload — `livecontainerBundleId` describes what the phone can
    /// accept, `AppConfig.delivery` decides what this app sends.
    ///
    /// **`notDelivering` outranks everything, including the override.** It is
    /// the option `BuildOptions.deliverySuppressor` names, which
    /// `AppDetailView` already asks about fifty lines from here when it starts
    /// the build — the bar was the one caller reading raw `app.delivery`, so it
    /// promised "Installs to iPhone 15 Pro" for a run with Dry run or Skip
    /// install ticked. It goes first because `--skip-install` makes every
    /// device question moot: `cli.py` gates both `select_device` and the
    /// preflight's device checks on `will_install=not skip_install`, so no
    /// phone is looked for, and an amber "no device is connected" whose own
    /// tooltip recommends Skip install to a user who has already ticked it is
    /// worse than saying nothing.
    ///
    /// **What outranking no longer means is discarding.** `--dry-run` is *not*
    /// `--skip-install`: it still resolves a device — `select_device` sits
    /// inside `if not skip_install` and nothing gates it on `dry_run` — so a
    /// dry run with no phone, or with an absent `--device`, dies in
    /// `select_device` every time. This used to be recorded here as a known
    /// omission and defended with "a false alarm on a status line costs more
    /// than a silence". That defense is about *speculative* device problems;
    /// this one is certain, and a muted "nothing reaches a device on this build"
    /// over a build that is already guaranteed to fail is not a silence but a
    /// reassurance. So the ordering is unchanged — `notDelivering` still wins —
    /// and the case now carries `device`, the answer this guard suppressed,
    /// obtained by recursing with `notDelivering: nil`. `--skip-install` gets
    /// the quiet sentence it deserves and a doomed dry run gets told.
    ///
    /// The recursion terminates by construction: the inner call passes nil, so
    /// it cannot re-enter this branch.
    ///
    /// The three signals after it — `overrideUDID`, `deviceErrors`,
    /// `hasLoaded` — are passed as the caller's raw facts rather than as a
    /// pre-digested struct, deliberately: every precedence decision in this
    /// function is a decision this function's tests can see. A struct assembled
    /// by the view would move the first of them into the view.
    ///
    /// **Grouping those three into one `DeviceListing` value was considered and
    /// deferred**, and the reason is worth stating so it is re-decided rather
    /// than re-discovered: it would rewrite thirteen tests that are currently
    /// the strongest evidence this resolver has not regressed, in the same
    /// change that alters what it returns. Note there is exactly *one*
    /// production call site (`AppDetailView.buildTargetBar`), so the usual
    /// argument — "keep call sites stable" — is really "keep the tests stable",
    /// and it is only worth paying once the resolver is otherwise still.
    ///
    /// `overrideUDID` is defaulted, and so are the two that describe how much
    /// the device list is worth — `deviceErrors: []` and `hasLoaded: true`
    /// together mean "this list is a settled, complete answer", which is what
    /// every call that says nothing about them means.
    static func target(
        devices: [DeviceRecord],
        delivery: DeliveryMode,
        overrideUDID: String? = nil,
        deviceErrors: [DeviceErrorRecord] = [],
        hasLoaded: Bool = true,
        notDelivering: BuildOptions.Option? = nil,
        account: AccountMode? = nil,
        remembered: [SeenDeviceRecord] = [],
        overrideName: String? = nil,
        xcodeTV: XcodeTVReadiness? = nil
    ) -> BuildTarget {
        // Ahead of everything, the build options included: the refusal is the
        // first thing a build of this app does, so no device and no option
        // changes what Build & Install would do, which is fail. An Apple TV
        // app (`xcodeTV` set) builds through the person's own Xcode once its
        // setup is ready, and waits for it until then. `xcodeTV` is read for
        // the TV the build goes to, the pick else the default
        // (`AppDetailView.tvReadiness`), so a TV that is set up builds while
        // another isn't.
        if delivery == .sideload, account.isFree {
            switch xcodeTV {
            case nil: return .needsPaidAccount
            case .needsSetup?: return .needsXcodeTVSetup
            case .checking?: return .checkingXcodeTV
            case .ready?: break
            }
        }
        // Guarded on `suppressesDelivery` rather than on the option merely being
        // present: the parameter's name is a promise about which options belong
        // here, and an option that does not suppress delivery must not produce a
        // bar saying the build lands nowhere.
        if let option = notDelivering, option.suppressesDelivery != nil {
            return .notDelivering(
                option: option,
                device: target(
                    devices: devices, delivery: delivery, overrideUDID: overrideUDID,
                    deviceErrors: deviceErrors, hasLoaded: hasLoaded, notDelivering: nil,
                    account: account, remembered: remembered, overrideName: overrideName,
                    xcodeTV: xcodeTV
                )
            )
        }
        if let chosen = overrideUDID, !chosen.isEmpty {
            if let match = devices.first(where: { $0.udid == chosen }) {
                if let missing = liveContainerMissing(on: match, delivery: delivery, account: account) {
                    return missing
                }
                // Picking the default is no pick: the build goes there anyway.
                if match.isDefault { return .device(name: match.name, mode: delivery.displayName) }
                return .thisBuild(
                    name: match.name, mode: delivery.displayName,
                    then: afterwards(devices: devices, remembered: remembered)
                )
            }
            // Positive evidence beats both guards below it: a chosen phone
            // sitting in `deviceErrors` *is* connected, so "not connected"
            // would be false and "still looking" pointlessly coy.
            //
            // `.overrideUnreadable` and not `.unreadable(count:)`, which this
            // returned until a review pointed out that it broke that case's own
            // stated invariant — "and none that it could". Nothing here says
            // `devices` is empty, so with the chosen phone locked and a readable
            // phone on the next port the bar announced "3 connected phones
            // couldn't be read": an answer about the bench, when the question
            // was about one phone, carrying a count that was not the reason for
            // the state.
            if deviceErrors.contains(where: { $0.knownUDID == chosen }) {
                return .overrideUnreadable(udid: chosen)
            }
            // Absence is only evidence once something has looked. Without this
            // the first second of every launch accuses the user's own choice of
            // being unplugged.
            guard hasLoaded else { return .scanning }
            return .overrideMissing(
                udid: chosen,
                name: overrideName ?? remembered.first(where: { $0.udid == chosen })?.displayName
            )
        }
        guard !devices.isEmpty else {
            // The same three-way split `SidebarView`'s Devices section makes —
            // an empty list is "not yet", "something is there we couldn't
            // read", or "nothing is there", and only the last of the three is
            // what this bar used to say for all of them.
            //
            // Deliberately *not* "and in the same order", which this comment
            // used to claim and the sidebar does not do: `SidebarView` renders
            // an `UndescribableDeviceRow` for every error before it reaches its
            // `hasLoaded` ternary, so it is errors-then-scanning where this is
            // scanning-then-errors. It can afford to be, because a list shows
            // both at once and a one-line bar has to pick.
            //
            // `hasLoaded` is checked before `deviceErrors` because the two can
            // only be false-and-non-empty together after `invalidate()` — a
            // manual Refresh, with the previous scan's failures still standing
            // — and mid-rescan "still looking" is the more honest of the two.
            guard hasLoaded else { return .scanning }
            guard deviceErrors.isEmpty else { return .unreadable(count: deviceErrors.count) }
            return .noDevice
        }
        if let marked = devices.first(where: \.isDefault) {
            return liveContainerMissing(on: marked, delivery: delivery, account: account)
                ?? .device(name: marked.name, mode: delivery.displayName)
        }
        let absentDefault = remembered.first(where: \.isDefault)
        if let absentDefault, deviceErrors.contains(where: { $0.knownUDID == absentDefault.udid }) {
            return .defaultUnreadable(name: absentDefault.displayName)
        }
        if devices.count + deviceErrors.count == 1, let only = devices.first {
            // No default, and no other device seen: nothing to choose
            // between, so no reason to give.
            let onlyKnown = remembered.allSatisfy { $0.udid == only.udid }
            return liveContainerMissing(on: only, delivery: delivery, account: account) ?? .fallback(
                name: only.name, mode: delivery.displayName,
                because: absentDefault.map { "\($0.displayName), your default, isn't connected" }
                    ?? (onlyKnown ? nil : Self.noDefaultReason)
            )
        }
        if let absentDefault { return .defaultMissing(name: absentDefault.displayName) }
        return .noDefault
    }

    /// `.liveContainerMissing` for a LiveContainer app on `device`, when a
    /// listing that could read its apps found none; else nil. An unread
    /// listing (`livecontainerKnown` false: a locked phone, or an older CLI)
    /// says nothing, so it never blocks a build. On a paid account, known to
    /// be one, it offers Sideload too (`sideload`).
    static func liveContainerMissing(
        on device: DeviceRecord, delivery: DeliveryMode, account: AccountMode? = nil
    ) -> BuildTarget? {
        guard delivery == .livecontainer, device.livecontainerKnown,
              device.livecontainerBundleId == nil
        else { return nil }
        return .liveContainerMissing(
            name: device.name, udid: device.udid, kind: BuildTarget.deviceKind(model: device.model),
            sideload: account == .paid
        )
    }

    /// Why the build goes to the only device connected, when Graft knows
    /// others and none is the default.
    static let noDefaultReason = "no default device is set"

    /// Settings' "Ask each time", as the bar's "· later builds: …" says it.
    static let askEachTime = "Ask each time"

    /// Where the builds after a chosen one go: the default by name when it's
    /// connected, "default device" when it isn't, or Settings' Ask each time.
    static func afterwards(devices: [DeviceRecord], remembered: [SeenDeviceRecord]) -> String {
        if let marked = devices.first(where: \.isDefault) { return marked.name }
        // The default is unplugged: the build after doesn't go "back to" it
        // but wherever the table says then.
        if remembered.contains(where: \.isDefault) { return backToTheRules }
        return askEachTime
    }

    /// The "· later builds: …" for a default that isn't connected: the next
    /// build goes wherever nothing chosen goes.
    static let backToTheRules = "default device"

    var body: some View {
        // In the card a sentence may wrap, so the glyph and the controls
        // keep to its first line.
        //
        // The bar's tooltip (`explanation`) is on each of its pieces rather
        // than on the whole row, because an outer `.help` wins over a
        // control's own: the line's switch and its failure, which say their
        // own (why it waits, the failure whole), are left out of it.
        // Everything else shows the bar's tooltip, as on the whole row.
        HStack(alignment: inCard ? .firstTextBaseline : .center, spacing: Metrics.controlGap) {
            symbol.image(size: 12)
                .foregroundStyle(tint)
                // The sentence beside it says the same thing in words.
                .accessibilityHidden(true)
                .help(explanation)
            // One element for VoiceOver: the split `Text`s are for truncation,
            // not for reading word by word.
            VStack(alignment: .leading, spacing: 2) {
                Group {
                    spokenSentence
                    if let otherPlatformNote {
                        // Muted, as `sideloadOffer` is: a reason, not a problem.
                        Text(otherPlatformNote)
                            .font(AppFont.body)
                            .foregroundStyle(Palette.textMuted)
                            .modifier(BarLine(wraps: inCard))
                    }
                    if let moreUnreadable {
                        Text(moreUnreadable)
                            .font(AppFont.body)
                            .foregroundStyle(Palette.warn)
                            .modifier(BarLine(wraps: inCard))
                            .help(Self.unreadableHelp(count: 1))
                    }
                    if let unreachable {
                        Text(Self.unreachableLine(name: unreachable))
                            .font(AppFont.body)
                            .foregroundStyle(Palette.warn)
                            .modifier(BarLine(wraps: inCard))
                            .help(DeviceSidebarRow.notReachableHelp)
                    }
                }
                .help(explanation)
                if case .liveContainerMissing(_, _, _, true) = target {
                    // The paid account's other way on, under the fact, with
                    // its Switch to Sideload at the end of the line. Its own
                    // element: the sentence above reads as one, and a button
                    // inside it would be read as text.
                    HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
                        // Muted: a reason, not a problem.
                        Text(Self.sideloadOffer)
                            .font(AppFont.body)
                            .foregroundStyle(Palette.textMuted)
                            .modifier(BarLine(wraps: inCard))
                            .help(explanation)
                        switchButton(to: .sideload)
                    }
                }
                // Where the button is, as Edit App says a failed save: the
                // banner, whole in its tooltip.
                if let failure = shownSwitch?.failure {
                    ErrorBanner(message: failure)
                }
            }
            Group {
                // A pick is for one Build & Install, and says so: the ✕ takes
                // it back at once (spec §5b). Mid-build too: the build already
                // carries its own `--device`, and the cleanup leaves a changed
                // pick alone.
                if pick != nil {
                    Button { onPick(nil) } label: {
                        Symbols.clearOption.image(size: 8)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.textMuted)
                    .help("Clear the device chosen for Build & Install")
                    .accessibilityLabel("Clear the device chosen for Build & Install")
                }
                // On the band, the controls keep to its right edge. In the
                // card, Change follows the sentence: Build & Install's buttons
                // hold the row's right end (`DeviceRowLayout`).
                if !inCard {
                    Spacer(minLength: Metrics.controlGap)
                }
                action
            }
            .help(explanation)
            // Beside a free Apple ID's refusal of Sideload, the way on.
            if target == .needsPaidAccount {
                switchButton(to: .livecontainer)
            }
            // Beside an Apple TV app's wait for Xcode's setup, the way to the
            // checklist the wait was judged by: the picked TV's page, or
            // Settings › Apple TV, the Change menu's last item, on the line.
            if let page = tvPage {
                if let onOpenTV {
                    Button(XcodeTVText.openTVPage(page.name)) { onOpenTV(page.udid) }
                        .controlSize(.small)
                        .fixedSize()
                        .help(explanation)
                }
            } else if let label = Self.settingsOffer(target) {
                Button(label, action: onChange)
                    .controlSize(.small)
                    .fixedSize()
                    .help(explanation)
            }
            changeMenu
                .help(explanation)
        }
        // The card has its own padding.
        .padding(.horizontal, inCard ? 0 : Metrics.paneGutter)
        .padding(.vertical, inCard ? 0 : Metrics.controlGap)
        // Explicit rather than left to the `Spacer` above, which yields to
        // `minLength` under pressure — and the fill has to reach both edges
        // whatever the sentence does, or the band stops looking like one.
        .frame(maxWidth: .infinity, alignment: .leading)
        // A band rather than a card: it spans the pane edge to edge between two
        // dividers, so it reads as part of the header's chrome instead of as
        // the first item in the scrolling column below it. In the build card,
        // the card is the background.
        .background(inCard ? Color.clear : Palette.surface.opacity(0.5))
        .onChangeWithPrevious(of: target) { old, new in
            let page = Self.xcodeTVPage(new, pick: pick, devices: devices)
            if let line = Self.announcement(from: old, to: new, platform: platform, tvPage: page?.name) {
                announce(line)
            }
        }
    }

    /// The one button a state offers beside the menu: for a device without
    /// LiveContainer, the LiveContainer button, named as the device's page
    /// names it (`setUpButton(account:)`), which opens the sheet for it over
    /// this pane. It replaced Plan E's "Open the iPad's Page", which sent the
    /// person away from the build they were about to make.
    ///
    /// Its tooltip is the bar's `explanation`, from the `.help` on the Group
    /// around it in `body`, which names the button as it reads.
    @ViewBuilder
    private var action: some View {
        if case let (udid, _)? = Self.setUpTarget(target), let onSetUpLiveContainer {
            Button(Self.setUpButton(account: account).label) { onSetUpLiveContainer(udid) }
                .controlSize(.small)
        }
    }

    /// The LiveContainer button beside "LiveContainer isn't on …": the
    /// device page's rule (`DeviceLiveContainerSection.setUpButton`) for a
    /// device without LiveContainer, so the two pages always agree. Install
    /// LiveContainer…, or Set up LiveContainer… on a free Apple ID.
    static func setUpButton(account: AccountMode?) -> DeviceLiveContainerSection.SetUpButton {
        DeviceLiveContainerSection.setUpButton(installed: false, updateAvailable: false, account: account)
    }

    /// The page's switch, when it's the one this line offers.
    private var shownSwitch: DeliverySwitch? {
        guard let deliverySwitch, deliverySwitch.delivery == Self.switchOffer(target, platform: platform)
        else { return nil }
        return deliverySwitch
    }

    /// Switch to `delivery`, small as the bar's other buttons, when the page
    /// offers that switch here. It waits while it runs and while the app
    /// builds, with the build's reason as its tooltip.
    @ViewBuilder
    private func switchButton(to delivery: DeliveryMode) -> some View {
        if let shown = shownSwitch, shown.delivery == delivery {
            Button(Self.switchLabel(to: delivery), action: shown.action)
                .controlSize(.small)
                .disabled(shown.isDisabled)
                .paidOnly(shown.help)
        }
    }

    /// The device the bar's LiveContainer button sets up, and its kind
    /// ("iPad"), or nil when the target doesn't lack one.
    /// `liveContainerMissing(on:delivery:)` makes that case only when the
    /// scan could read the device's apps (`livecontainerKnown`), so a locked
    /// phone is never offered a setup.
    static func setUpTarget(_ target: BuildTarget) -> (udid: String, kind: String)? {
        if case let .liveContainerMissing(_, udid, kind, _) = target { return (udid, kind) }
        return nil
    }

    /// The bar's line for `.liveContainerMissing`. The LiveContainer button
    /// beside it is the way on.
    static func liveContainerMissingLine(name: String) -> String { "LiveContainer isn't on \(name)" }

    /// The other way on, for a paid account: Sideload (2.3.1 B2), with
    /// Switch to Sideload at the line's end. A line of its own under the one
    /// above: the two as one sentence, beside Set Up LiveContainer… and
    /// Change, were cut at the minimum width (`AppDetailLayoutTests`).
    static let sideloadOffer = "Sideload installs this app without LiveContainer."

    /// The page's Switch to LiveContainer or Switch to Sideload, on the line
    /// that names the switch (`switchOffer`): the change Edit App's Delivery
    /// makes, in one click (`ConfigStore.switchDelivery`).
    struct DeliverySwitch {
        let delivery: DeliveryMode
        /// While the switch runs, and while a build of the app does.
        let isDisabled: Bool
        /// Why it waits, as its tooltip: a build of the app
        /// (`ConfigStore.deliverySwitchWait`). Nil for none.
        let help: String?
        /// The last switch's failure, shown under the line; the next switch
        /// clears it (`ConfigStore.deliverySwitchFailures`).
        let failure: String?
        let action: () -> Void
    }

    /// The button's name: "Switch to LiveContainer", "Switch to Sideload".
    static func switchLabel(to delivery: DeliveryMode) -> String {
        "Switch to \(delivery.displayName)"
    }

    /// The Settings row a line offers to open, by its button's label, or nil
    /// for none: Settings › Apple TV beside an Apple TV app's wait for Xcode's
    /// setup (`PaidOnly.xcodeTVSetup`).
    static func settingsOffer(_ target: BuildTarget) -> String? {
        target == .needsXcodeTVSetup ? SettingsRow.appleTV.openLabel : nil
    }

    /// The Apple TV whose own page explains `.needsXcodeTVSetup`: the pick,
    /// whose answer the gate read (`AppDetailView.tvReadiness`), when it's
    /// paired. Nil with no pick (the default's checklist is Settings › Apple
    /// TV's), and for any other target.
    static func xcodeTVPage(_ target: BuildTarget, pick: String?, devices: [DeviceRecord]) -> DeviceRecord? {
        guard target == .needsXcodeTVSetup, let tv = AppDetailView.buildTV(pick: pick) else { return nil }
        return devices.first { $0.udid == tv && $0.isAppleTV }
    }

    /// `xcodeTVPage` for this bar.
    private var tvPage: DeviceRecord? { Self.xcodeTVPage(target, pick: pick, devices: devices) }

    /// The delivery a line offers to switch the app to, or nil for none:
    /// LiveContainer beside a free Apple ID's refusal of Sideload, and
    /// Sideload under a paid account's missing LiveContainer. Never
    /// LiveContainer for an Apple TV app: LiveContainer runs on iPhone and
    /// iPad.
    static func switchOffer(_ target: BuildTarget, platform: AppPlatform) -> DeliveryMode? {
        switch target {
        case .needsPaidAccount:
            return platform == .tvos ? nil : .livecontainer
        case .liveContainerMissing(_, _, _, true):
            return .sideload
        default:
            return nil
        }
    }

    /// The device whose Developer Mode the page warns about, by name, or nil:
    /// an app that needs it (`AppRecord.needsDeveloperMode`, a Sideload app
    /// signed with a development profile), a bar that names where the build
    /// goes, and that device's last reading off. Unknown is never off. The
    /// page says it once, in its problem card (`AppDetailView.nextStepCard`),
    /// not on this bar.
    static func developerModeNote(
        target: BuildTarget, devices: [DeviceRecord], pick: String?, needsDeveloperMode: Bool?
    ) -> String? {
        guard needsDeveloperMode == true else { return nil }
        switch target {
        case .device, .thisBuild, .fallback: break
        default: return nil
        }
        guard let udid = currentTarget(devices: devices, pick: pick),
              let device = devices.first(where: { $0.udid == udid }),
              device.developerMode == false
        else { return nil }
        return device.name
    }

    /// What Build & Install does on a device, in a tooltip's sentence:
    /// "delivers this app to LiveContainer on", or "installs this app on"
    /// (`lead`).
    static func does(mode: String) -> String {
        mode == DeliveryMode.livecontainer.displayName ? "delivers this app to LiveContainer on" : "installs this app on"
    }

    /// The line under the sentence for devices the CLI couldn't read beside
    /// readable ones (D§6.1 item 11): "1 more connected device couldn't be
    /// read." Nil when there are none, when no readable device is listed (the
    /// sentence counts them itself, `.unreadable`), or when the sentence is
    /// about the unreadable device the build goes to.
    static func moreUnreadableNote(target: BuildTarget, devices: [DeviceRecord], errors: Int) -> String? {
        guard errors > 0, !devices.isEmpty else { return nil }
        switch target {
        case .unreadable, .overrideUnreadable, .defaultUnreadable, .scanning: return nil
        default: return "\(pluralized(errors, "more connected device")) couldn't be read."
        }
    }

    /// The tooltip for devices the CLI couldn't read (D§7.18, "Locked
    /// device").
    static func unreadableHelp(count: Int) -> String {
        count == 1
            ? "A connected device couldn't be read: unlock the device and tap Trust. Retry from the sidebar. "
                + "A build may still install on it."
            : "\(count) connected devices couldn't be read: unlock the devices and tap Trust. Retry from the "
                + "sidebar. A build may still install on one."
    }

    /// Change: every connected device, the next Build & Install's target
    /// checked (picking one targets that build only; an update doesn't take
    /// it), then "Make … the default" and the way to the default's row in
    /// Settings (`settingsRow(platform:)`, spec §5b). An
    /// inline picker, so the current target carries the menu's own checkmark
    /// and VoiceOver reads it as selected. Nothing waits for a build: the
    /// build in flight already carries its device (spec §11.5).
    private var changeMenu: some View {
        Menu {
            Picker("Device for Build & Install", selection: Binding(
                get: { Self.currentTarget(devices: devices, pick: pick) },
                set: { udid in
                    guard let udid else { return }
                    onPick(Self.pick(udid, devices: devices))
                }
            )) {
                ForEach(devices) { device in
                    Text(Self.menuLabel(device, delivery: delivery)).tag(String?.some(device.udid))
                }
            }
            .controlFill()
            .pickerStyle(.inline)
            .labelsHidden()
            if !devices.isEmpty { Divider() }
            if let candidate = Self.makeDefaultCandidate(devices: devices, pick: pick) {
                Button("Make \(candidate.name) the default") { onMakeDefault(candidate.udid) }
            }
            Button(Self.settingsRow(platform: platform).openLabel) { onChange() }
        } label: {
            Text("Change")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .controlSize(.small)
        .help("Choose the device for the next Build & Install, or set the default device")
        .accessibilityLabel("Change the device for Build & Install")
    }

    /// The Settings row the menu's last item opens: Default device for an
    /// iPhone or iPad app, and for an Apple TV app the Apple TV row, which
    /// holds the Default Apple TV.
    static func settingsRow(platform: AppPlatform) -> SettingsRow {
        platform == .tvos ? .appleTV : .defaultDevice
    }

    /// The device the menu checks: the pick when it's connected, else the
    /// connected default, else the only device connected; nil when the next
    /// Build & Install has no single device to go to.
    static func currentTarget(devices: [DeviceRecord], pick: String?) -> String? {
        if let pick, devices.contains(where: { $0.udid == pick }) { return pick }
        if let marked = devices.first(where: \.isDefault) { return marked.udid }
        return devices.count == 1 ? devices.first?.udid : nil
    }

    /// One menu row: "iPad Air — iOS 26.1 · LiveContainer (default)". Whether
    /// LiveContainer is there only for a LiveContainer app, and only when the
    /// scan could tell.
    static func menuLabel(_ device: DeviceRecord, delivery: DeliveryMode) -> String {
        var label = "\(device.name) — \(device.osLabel)"
        if !device.isReachable { label += " · \(DeviceSidebarRow.notReachable)" }
        if delivery == .livecontainer, device.livecontainerKnown {
            label += device.livecontainerBundleId == nil ? " · no LiveContainer" : " · LiveContainer"
        }
        if device.isDefault { label += " (default)" }
        return label
    }

    /// What choosing `udid` in the menu sets: a pick, or none for the
    /// connected default, where a build goes anyway.
    static func pick(_ udid: String, devices: [DeviceRecord]) -> String? {
        devices.first(where: { $0.udid == udid })?.isDefault == true ? nil : udid
    }

    /// The device "Make … the default" names, or nil to leave the item out:
    /// the picked device when it isn't the default; else, with no connected
    /// default, the one device connected.
    static func makeDefaultCandidate(devices: [DeviceRecord], pick: String?) -> DeviceRecord? {
        if let pick, let picked = devices.first(where: { $0.udid == pick }), !picked.isDefault {
            return picked
        }
        guard !devices.contains(where: \.isDefault), devices.count == 1 else { return nil }
        return devices.first
    }

    /// What the bar says before the device's name, by what a build does
    /// there: a LiveContainer build is delivered into LiveContainer's
    /// Documents, where the person imports it, so it "Delivers to
    /// LiveContainer on"; only a Sideload build "Installs on" the device.
    /// `mode` is `DeliveryMode.displayName`, as the cases carry it.
    static func lead(mode: String) -> String {
        mode == DeliveryMode.livecontainer.displayName ? "Delivers to LiveContainer on " : "Installs on "
    }

    /// The bar's sentence as one line of plain text: what VoiceOver is told
    /// when it changes (`announcement`), and the words `sentence` lays out in
    /// pieces.
    static func line(for target: BuildTarget) -> String {
        switch target {
        case let .device(name, mode):
            return lead(mode: mode) + name
        case let .thisBuild(name, mode, then):
            return "Next Build & Install: \(name) via \(mode) · later builds: \(then)"
        case let .fallback(name, mode, because):
            return lead(mode: mode) + name + (because.map { " (\($0))" } ?? "")
        case let .defaultMissing(name):
            return "\(name), your default, isn't connected: choose a device."
        case let .defaultUnreadable(name):
            return BuildTarget.defaultUnreadableLine(name: name)
        case let .liveContainerMissing(name, _, _, sideload):
            return liveContainerMissingLine(name: name) + (sideload ? ". " + sideloadOffer : "")
        case .noDefault:
            return "Several devices are connected: choose one for Build & Install."
        case .noDevice:
            return BuildTarget.noDeviceLine
        case let .overrideMissing(_, name):
            return name.map { "\($0), chosen for Build & Install, isn't connected. Connect it, or clear with ✕." }
                ?? "The device chosen for Build & Install isn't connected. Connect it, or clear with ✕."
        case .overrideUnreadable:
            return BuildTarget.overrideUnreadableLine
        case let .unreadable(count):
            return BuildTarget.unreadableLine(count: count)
        case .scanning:
            return DevicesStore.scanningLine
        case .needsPaidAccount:
            return BuildTarget.needsPaidAccountLine
        case .needsXcodeTVSetup:
            return PaidOnly.xcodeTVSetup
        case .checkingXcodeTV:
            return PaidOnly.xcodeTVChecking
        case let .notDelivering(option, device):
            let reason = option.suppressesDelivery ?? option.defaultLabel
            if target.needsAttention, let clause = device.certainFailureClause {
                return "\(reason), and \(clause)"
            }
            return "\(reason): nothing reaches a device on this build."
        }
    }

    /// What VoiceOver is told when the bar's answer changes from `old` to
    /// `new`: its new line, which the eye sees change. Nil for no change, and
    /// for "Looking for devices…", which is only the wait before the answer
    /// that is said.
    static func announcement(from old: BuildTarget, to new: BuildTarget, platform: AppPlatform = .ios,
                             tvPage: String? = nil) -> String? {
        guard old != new, new != .scanning else { return nil }
        return line(for: new, platform: platform, tvPage: tvPage)
    }

    /// `line(for:)` for an app of `platform`: an Apple TV app's bar names
    /// Apple TVs, which are paired in Settings › Apple TV and never plugged
    /// in (2.6). The rest are the same words. `tvPage`: the name of the TV
    /// whose page explains a wait for Xcode's setup (`xcodeTVPage`).
    static func line(for target: BuildTarget, platform: AppPlatform, tvPage: String? = nil) -> String {
        guard platform == .tvos else { return line(for: target) }
        switch target {
        case .needsXcodeTVSetup:
            return tvPage.map { PaidOnly.xcodeTVSetup(for: $0) } ?? line(for: target)
        case .noDevice:
            return noTVLine
        case let .overrideMissing(_, name):
            return "\(name ?? "The Apple TV chosen for Build & Install") isn't paired. Pair it again, or clear with ✕."
        case let .defaultMissing(name):
            return "\(name), your default Apple TV, isn't paired: choose one."
        case .noDefault:
            return "Several Apple TVs are paired: choose one for Build & Install."
        default:
            return line(for: target)
        }
    }

    static let noTVLine = NoDeviceLine.text(.tvos)

    /// `explanation(for:account:)` for an app of `platform` (2.6), and
    /// `tvPage` as `line(for:platform:tvPage:)` takes it.
    static func explanation(for target: BuildTarget, platform: AppPlatform, account: AccountMode? = nil,
                            tvPage: String? = nil) -> String {
        guard platform == .tvos else { return explanation(for: target, account: account) }
        switch target {
        case .noDevice:
            return "No Apple TV is paired with this Mac. Pair one in Settings › Apple TV, or use "
                + "Build without installing."
        case let .overrideMissing(udid, name):
            let named = name.map { "\($0) (\(udid))" } ?? "Apple TV \(udid)"
            return "Build & Install is set to \(named), which isn't paired with this Mac, so it "
                + "waits. Pair it again in Settings › Apple TV, or clear the selection with ✕."
        case let .defaultMissing(name):
            return "Settings' default Apple TV, \(name), isn't paired with this Mac, and more than "
                + "one other Apple TV is, so Graft can't choose a target. Choose one with "
                + "Change, or pair \(name) again in Settings › Apple TV."
        case .noDefault:
            return "Several Apple TVs are paired and none is the default, so Graft can't choose a "
                + "target. Choose one for Build & Install with Change, or make one the default."
        // No switch to offer: LiveContainer runs on iPhone and iPad.
        case .needsPaidAccount:
            return needsPaidAccountTVHelp
        case .needsXcodeTVSetup:
            return tvPage.map { PaidOnly.xcodeTVSetup(for: $0) } ?? PaidOnly.xcodeTVSetup
        case .checkingXcodeTV:
            return PaidOnly.xcodeTVChecking
        default:
            return explanation(for: target, account: account)
        }
    }

    /// `.needsPaidAccount`'s tooltip on an Apple TV app's bar.
    static let needsPaidAccountTVHelp = "Sideload needs a paid Apple Developer account, so every build "
        + "of this app stops. Apple TV apps install by Sideload only."

    /// The Apple TV the bar names, by name, when the last listing found it
    /// not answering; nil otherwise, and for an iPhone or iPad.
    static func unreachableNote(target: BuildTarget, devices: [DeviceRecord], pick: String?) -> String? {
        switch target {
        case .device, .thisBuild, .fallback: break
        default: return nil
        }
        guard let udid = currentTarget(devices: devices, pick: pick),
              let device = devices.first(where: { $0.udid == udid }),
              device.isAppleTV, !device.isReachable
        else { return nil }
        return device.name
    }

    /// The line under the sentence for an Apple TV that isn't answering.
    static func unreachableLine(name: String) -> String {
        "\(name) isn't reachable now: turn it on, on the same network as this Mac"
    }

    /// The line under the sentence while the bar says there's no device of
    /// this app's platform (`.noDevice`) and devices of the other are listed
    /// (the 2.6 hands-on): Change lists only the app's own kind, so the
    /// Apple TV someone looks for on an iPhone app's bar, or the iPhone on an
    /// Apple TV app's, is never in it. Nil in every other state: a locked
    /// iPhone, a pick waiting for its device, a scan not answered yet and
    /// Skip install each say their own thing, and the other kind isn't why.
    /// `devices` is every device listed, both platforms'.
    static func otherPlatformNote(target: BuildTarget, platform: AppPlatform, devices: [DeviceRecord]) -> String? {
        guard target == .noDevice, !devices.isEmpty, devices.allSatisfy({ $0.platform != platform }) else {
            return nil
        }
        return platform == .tvos ? iPhonesOnlyLine : appleTVsOnlyLine
    }

    static let appleTVsOnlyLine = "Apple TVs install Apple TV apps only."
    static let iPhonesOnlyLine = "iPhones and iPads install iPhone and iPad apps only."

    /// The sentence as one element for VoiceOver: the split `Text`s are for
    /// truncation, not for reading word by word. Not with Build without
    /// installing beside it, which is a button of its own.
    @ViewBuilder
    private var spokenSentence: some View {
        if target == .noDevice, buildWithoutInstalling != nil {
            sentence
        } else {
            sentence.accessibilityElement(children: .combine)
        }
    }

    /// The sentence, in the three shapes it comes in.
    ///
    /// Separate `Text` views inside an `HStack` rather than one concatenated
    /// `Text`, and that is not stylistic: a concatenation truncates as a single
    /// run, and the device name sits in the *middle* of the sentence — so a
    /// long name would take "via LiveContainer" off the end with it. Split,
    /// `layoutPriority` decides what gives, the same trick the header above
    /// uses to stop a build-options pill truncating the primary button. The
    /// name is the only unbounded string here (it is whatever the user typed
    /// into Settings on the phone), so it is the one that shrinks.
    ///
    /// The words are `line(for:)`'s, in pieces.
    ///
    /// In the build card (`inCard`) the pieces are one `Text` instead,
    /// joined, which wraps as a sentence does: in an `HStack` each piece
    /// would wrap in its own column, and the last ones, given what width
    /// was left, one character a line.
    @ViewBuilder
    private var sentence: some View {
        switch target {
        case let .device(name, mode) where inCard:
            (muted(Self.lead(mode: mode)) + named(name))
                .font(AppFont.body)
                .modifier(BarLine(wraps: true))
        case let .thisBuild(name, mode, then) where inCard:
            (muted("Next Build & Install: ") + named(name) + muted(" via \(mode)")
                + muted(" · later builds: \(then)"))
                .font(AppFont.body)
                .modifier(BarLine(wraps: true))
        case let .fallback(name, mode, because) where inCard:
            (muted(Self.lead(mode: mode)) + named(name) + muted(because.map { " (\($0))" } ?? ""))
                .font(AppFont.body)
                .modifier(BarLine(wraps: true))
        case let .device(name, mode):
            HStack(spacing: 0) {
                Text(Self.lead(mode: mode))
                    .foregroundStyle(Palette.textMuted)
                    .layoutPriority(1)
                Text(name)
                    .foregroundStyle(Palette.text)
                    .fontWeight(.medium)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
            }
            .font(AppFont.body)
            .lineLimit(1)
        case let .thisBuild(name, mode, then):
            // "Next Build & Install: iPad Air via LiveContainer · later
            // builds: iPhone 15 Pro" (spec §5b, tone #31): visibly temporary,
            // and visibly Build & Install's, since an update doesn't take the
            // selection. The "· later builds" gives first.
            HStack(spacing: 0) {
                Text("Next Build & Install: ")
                    .foregroundStyle(Palette.textMuted)
                Text(name)
                    .foregroundStyle(Palette.text)
                    .fontWeight(.medium)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                Text(" via \(mode)")
                    .foregroundStyle(Palette.textMuted)
                    .layoutPriority(1)
                Text(" · later builds: \(then)")
                    .foregroundStyle(Palette.textMuted)
                    .truncationMode(.tail)
                    .layoutPriority(-2)
            }
            .font(AppFont.body)
            .lineLimit(1)
        case let .fallback(name, mode, because):
            HStack(spacing: 0) {
                Text(Self.lead(mode: mode))
                    .foregroundStyle(Palette.textMuted)
                    .layoutPriority(1)
                Text(name)
                    .foregroundStyle(Palette.text)
                    .fontWeight(.medium)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                if let because {
                    Text(" (\(because))")
                        .foregroundStyle(Palette.textMuted)
                        .truncationMode(.tail)
                        .layoutPriority(-2)
                }
            }
            .font(AppFont.body)
            .lineLimit(1)
        case let .liveContainerMissing(name, _, _, _):
            // The button beside it says what to do (`action`), and on a paid
            // account the line under the sentence says the other way, with
            // its own button (`body`).
            missing(Self.liveContainerMissingLine(name: name))
        // Muted, not amber: `needsAttention` is false for these. `.noDevice`
        // since B4; `.scanning` in the sidebar's words
        // (`DevicesStore.scanningLine`).
        case .noDevice:
            if let buildWithoutInstalling {
                NoDeviceLine(platform: platform, isDisabled: buildWithoutInstalling.isDisabled,
                             help: buildWithoutInstalling.help, onBuild: buildWithoutInstalling.action)
            } else {
                pending(Self.line(for: target, platform: platform))
            }
        case .scanning, .checkingXcodeTV:
            pending(Self.line(for: target, platform: platform))
        case .notDelivering:
            // Gated on `needsAttention`, the same property `tint` and `symbol`
            // read, so the amber sentence, the amber color and the warning
            // glyph are one decision taken once (`line(for:)` reads it too).
            if target.needsAttention {
                missing(Self.line(for: target, platform: platform))
            } else {
                pending(Self.line(for: target, platform: platform))
            }
        // The udid of `.overrideMissing` and `.overrideUnreadable` stays in
        // the tooltip. It is forty characters of hexadecimal on a single-row
        // bar that must not truncate the Change control off its own
        // right-hand edge, and it names the phone to nobody.
        case .defaultMissing, .defaultUnreadable, .noDefault, .overrideMissing,
             .overrideUnreadable, .unreadable, .needsPaidAccount, .needsXcodeTVSetup:
            missing(Self.line(for: target, platform: platform, tvPage: tvPage?.name))
        }
    }

    /// The "missing" states, worded as what is absent rather than as an error.
    /// Amber and not `danger`: none of them is a failure that has happened, and
    /// `--skip-install` makes every one of them a perfectly buildable state to
    /// be in.
    private func missing(_ text: String) -> some View {
        Text(text)
            .font(AppFont.body)
            .foregroundStyle(Palette.warn)
            .modifier(BarLine(wraps: inCard))
    }

    /// The two states that are not a problem: a scan still running, and a build
    /// the user has deliberately told not to install.
    ///
    /// Muted rather than amber, and that is the whole reason this exists beside
    /// `missing` — amber is a claim that something wants attention. Neither of
    /// these does. `--skip-install` in amber would be the app second-guessing a
    /// switch the user just flipped, and a spinner's worth of waiting in amber
    /// would make every launch look like a warning.
    private func pending(_ text: String) -> some View {
        Text(text)
            .font(AppFont.body)
            .foregroundStyle(Palette.textMuted)
            .modifier(BarLine(wraps: inCard))
    }

    /// A piece of the card's joined sentence, muted.
    private func muted(_ text: String) -> Text {
        Text(text).foregroundColor(Palette.textMuted)
    }

    /// The device's name in the card's joined sentence, as the band sets it.
    private func named(_ name: String) -> Text {
        Text(name).foregroundColor(Palette.text).fontWeight(.medium)
    }

    /// A `Symbol` rather than the glyph name this used to return.
    ///
    /// Eight symbol names lived in here, and none of them was reachable by the
    /// `Image(systemName: "…")` grep that found every other icon in the app —
    /// they were `return` values feeding a `systemName:` **120 lines away**.
    /// Counted, not estimated, and counted in the file as it then stood: at the
    /// commit before the vocabulary landed this property was `symbol: String`
    /// on line 573 and the `Image(systemName: symbol)` it fed was on line 453.
    /// `SymbolsTests` quotes the same 120. That is the case the vocabulary in
    /// `Symbols` exists for, and the case `SymbolsTests` bans by scanning for
    /// the argument label rather than for a literal shaped like a glyph.
    private var symbol: Symbol {
        switch target {
        case .device, .thisBuild: return Symbols.device
        // Not the usual device, and the reason may have truncated off the line.
        case .fallback: return Symbols.deviceFallback
        case .noDefault, .defaultMissing: return Symbols.noDefaultDevice
        // A phone that is there and can't take this app: something to fix.
        case .liveContainerMissing: return Symbols.attention
        case .noDevice: return Symbols.noDevice
        // Not `noDevice` again: that one is "no phone", and this state is
        // "a phone, and it isn't here" — an exclamation reads as the thing
        // being wrong rather than absent.
        case .overrideMissing: return Symbols.attention
        // A lock, because that is what it almost always is: the phone is on the
        // bus and the lockdown handshake was refused. Naming the likely cause
        // in the glyph is worth more here than another warning triangle.
        case .unreadable, .overrideUnreadable, .defaultUnreadable: return Symbols.deviceLocked
        case .scanning: return Symbols.scanning
        // "Nothing is going out" is the whole of this state only while the
        // build is going to survive. When it is not — a dry run that will die
        // resolving a device — the glyph has to agree with the amber sentence
        // beside it, or the row says two things at once.
        case .notDelivering: return target.needsAttention ? Symbols.attention : Symbols.notDelivering
        case .needsPaidAccount, .needsXcodeTVSetup: return Symbols.attention
        case .checkingXcodeTV: return Symbols.waiting
        }
    }

    /// Amber for the states that want something done, muted for the ones that
    /// don't.
    ///
    /// None of the amber ones is `danger`: nothing has failed yet, and
    /// `--skip-install` makes every one of them a buildable state to be in —
    /// `cli.py` only calls `select_device` inside `if not skip_install`, so an
    /// unresolvable udid costs nothing on a build that was never going to
    /// install.
    ///
    /// Derived from `BuildTarget.needsAttention` rather than switching a second
    /// time, so the color cannot disagree with the wording `sentence` picked
    /// from the same property — one list of which states are amber, read twice,
    /// rather than two lists that agree until they don't. The exhaustiveness
    /// lives there; the only thing left here is
    /// `.device`, which is neither a problem nor a wait but the bar doing its
    /// job, and so takes the accent rather than either.
    private var tint: Color {
        switch target {
        case .device, .thisBuild, .fallback: return Palette.accent
        default: break
        }
        return target.needsAttention ? Palette.warn : Palette.textMuted
    }

    /// The tooltip, which is where the consequence lives.
    ///
    /// Every sentence above is `lineLimit(1)` with `.truncationMode(.tail)`, so
    /// a line too long for the pane loses its end silently — and *nothing here
    /// can catch that*: `assertFits` measures the same pane whether the text
    /// truncated or not, because truncating is precisely how a `Text` avoids
    /// demanding width. This doc used to assert the lines "stay short enough
    /// never to truncate at the app's minimum width", which was a prediction
    /// with no measurement behind it and no test that could fail if it stopped
    /// being true. What is actually true is weaker and worth knowing: the
    /// tooltip is the only part of this bar guaranteed to be readable in full,
    /// so anything a user *must* be able to read belongs in it.
    ///
    /// It is also where the reasoning goes that no line has room for — two
    /// sentences for `.noDefault`, where the CLI behaves differently depending
    /// on which of the two causes applies and only the user can tell them
    /// apart, and the dry-run caveat under `.notDelivering`.
    private var explanation: String {
        Self.explanation(for: target, platform: platform, account: account, tvPage: tvPage?.name)
    }

    /// `explanation`, as a value a test can read. The D§7.18 tooltips word
    /// for word where it gives one; the rest follow tone §2 #137–#141.
    /// `account` names the LiveContainer button as the bar shows it
    /// (`setUpButton(account:)`).
    static func explanation(for target: BuildTarget, account: AccountMode? = nil) -> String {
        switch target {
        case let .device(name, mode):
            return "Build & Install \(Self.does(mode: mode)) \(name), your default device. "
                + "Change chooses another device for one Build & Install."
        case let .thisBuild(name, _, then):
            let later = then == askEachTime
                ? "later builds follow Settings' Ask each time"
                : then == backToTheRules ? "later builds target the default device" : "later builds target \(then)"
            return "Only the next Build & Install targets \(name); \(later). A failed or stopped build "
                + "keeps the selection. Update doesn't use it. Click ✕ to clear it."
        case let .fallback(name, mode, because):
            return "\(name) is the only device connected\(because.map { " (\($0))" } ?? ""), so Build & "
                + "Install \(Self.does(mode: mode)) it. Change chooses another device for one "
                + "Build & Install, or makes this one the default."
        case let .defaultMissing(name):
            return "Settings' default device, \(name), isn't connected, and more than one other "
                + "device is, so Graft can't choose a target. Choose one for Build & Install with "
                + "Change, or connect \(name)."
        case .noDefault:
            return "Several devices are connected and Settings is set to Ask each time, so Graft "
                + "can't choose a target. Choose one for Build & Install with Change, or make one "
                + "the default."
        case let .defaultUnreadable(name):
            return "Settings' default device, \(name), is connected but couldn't be read: it's "
                + "usually locked or doesn't trust this Mac. The build still goes to it, since a "
                + "locked iPhone or iPad still counts as connected, and may then fail at the "
                + "install. Unlock it, or choose another device with Change."
        case let .liveContainerMissing(name, _, kind, sideload):
            let waits = "This app is delivered into LiveContainer, and \(name) doesn't have "
                + "LiveContainer, so Build & Install waits. \(setUpButton(account: account).label) sets "
                + "it up on this \(kind), or choose another device with Change."
            guard sideload else { return waits }
            return waits + " Alternatively, \(switchLabel(to: .sideload)) changes this app's delivery, "
                + "and Graft installs it on \(name) as a standalone app."
        case .noDevice:
            return "Connect an iPhone or iPad to install. Build without installing makes the IPA "
                + "without a device."
        case let .overrideMissing(udid, name):
            return "\(name ?? "Device \(udid)"), chosen for the next Build & Install, isn't connected. "
                + "The build waits rather than go to another device. Connect it, or click ✕ to "
                + "clear the selection."
        case let .overrideUnreadable(udid):
            return "Build & Install is set to a device that's connected but couldn't be read: "
                + "it's usually locked or doesn't trust this Mac. The build still goes to it, and "
                + "may then fail at the install. Unlock the device and tap Trust, or click ✕ to "
                + "clear the selection. (Its UDID is \(udid).)"
        case let .unreadable(count):
            return unreadableHelp(count: count)
        case .needsPaidAccount:
            return "Sideload needs a paid Apple Developer account, so every build of this app "
                + "stops. \(switchLabel(to: .livecontainer)) changes this app's delivery: LiveContainer "
                + "signs the app when you import it."
        case .needsXcodeTVSetup:
            return PaidOnly.xcodeTVSetup
        case .checkingXcodeTV:
            return PaidOnly.xcodeTVChecking
        case .scanning:
            return "Graft is still looking for connected devices, which takes about a second "
                + "for each. Until it's done, an empty list doesn't mean nothing is connected."
        case let .notDelivering(option, device):
            let reason = option.suppressesDelivery ?? option.defaultLabel
            let opening = "\(reason) is set under Build options, so this build makes the IPA and "
                + "stops: nothing is installed on a device, even if a device is connected. "
            guard option.stillResolvesDevice else {
                return opening
                    + "Skip install also skips device lookup and the device checks, so no "
                    + "connected device can make this build fail."
            }
            // The dry-run caveat, answered against the device state this
            // build actually faces: the difference between a footnote and a
            // prediction.
            switch device {
            case .noDevice:
                return "Dry run still looks up a device and stops when none is connected. Connect "
                    + "one, or use Build without installing, which skips device lookup."
            case let .overrideMissing(udid, _):
                return "Dry run still looks up a device, and this build names device \(udid), "
                    + "which isn't connected, so it stops with \"requested device … not connected\". "
                    + "Clear it with ✕, connect that device, or use Skip install, which skips "
                    + "device lookup."
            case .noDefault, .defaultMissing:
                return "Dry run still looks up a device, and with several connected and none "
                    + "chosen it stops there, with \"several devices are connected: pick one\". "
                    + "Choose one with Change, or use Skip install, which skips device lookup."
            // `.needsPaidAccount` never sits under `.notDelivering`: `target`
            // returns it ahead of the options. Listed so the switch stays
            // exhaustive without a `default:` that would hide a new case.
            case .device, .overrideUnreadable, .scanning, .unreadable, .notDelivering,
                 .needsPaidAccount, .needsXcodeTVSetup, .checkingXcodeTV, .thisBuild, .fallback,
                 .defaultUnreadable, .liveContainerMissing:
                return opening
                    + "Note: a dry run still looks up a device, so it can fail with \"no iOS "
                    + "devices connected\" when none is connected. Skip install skips device lookup."
            }
        }
    }
}

/// One of the bar's lines: on the band, one line, cut short at its end
/// (the tooltip has it whole); in the build card, as many lines as it takes.
private struct BarLine: ViewModifier {
    let wraps: Bool

    func body(content: Content) -> some View {
        if wraps {
            content.fixedSize(horizontal: false, vertical: true)
        } else {
            content.lineLimit(1).truncationMode(.tail)
        }
    }
}
