import SwiftUI

/// The app page's build card (D§6.1 set 2, as the 2.7 hands-on settled it):
/// everything about building, in one card under the header. Top to bottom:
///
///  - the device row: the device line with Change, and Build & Install's
///    buttons at the row's right end (`DeviceRowLayout`), which go under the
///    line when the two don't fit side by side;
///  - the status line, plain, with no card of its own;
///  - the option pills the build carries (`BuildOptionPills`);
///  - the links (`BuildLinks`).
///
/// It lays out what the page hands it. The page keeps the state, the sheets
/// and the builds; the card says only where each part goes, so a test can
/// lay it out with stand-ins in its five places.
///
/// It sits in the page's scroll view, which takes the height of whatever
/// wraps in it: a long device name, an out-of-date app's reasons.
struct BuildCard<Device: View, Build: View, Status: View, Options: View, Links: View>: View {
    let device: Device
    let build: Build
    let status: Status
    let options: Options
    let links: Links

    init(
        @ViewBuilder device: () -> Device,
        @ViewBuilder build: () -> Build,
        @ViewBuilder status: () -> Status,
        @ViewBuilder options: () -> Options,
        @ViewBuilder links: () -> Links
    ) {
        self.device = device()
        self.build = build()
        self.status = status()
        self.options = options()
        self.links = links()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            DeviceRowLayout {
                device
                build
            }
            status
            // Closer to each other than to the status above: what the next
            // build carries, then the other ways to build.
            VStack(alignment: .leading, spacing: 6) {
                options
                links
            }
        }
        .padding(Metrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }
}

/// The build card's first row: the device line, then Build & Install's
/// buttons at the row's right end, the two level on their first line of text.
/// The row lays out each button itself, in the order the page hands them.
///
/// The break: the buttons stay on the row while the device line laid out on
/// one line, the gap and the buttons at their widest fit its width.
/// Otherwise they go under the line, at its left edge, and the line wraps in
/// the row's whole width, so a long device name is never cut short. The line
/// is never squeezed beside the buttons: it either fits on one line there or
/// has the row.
///
/// The buttons at their widest have Stop, which shows only while the app
/// builds. While it doesn't, the page hands the row Stop's room as a reserve
/// (`deviceRowReserve()`), which the row counts in the break and never
/// draws, so a build starting or ending doesn't change the arrangement.
/// Stop (`deviceRowStop()`) shows in that room. Beside the line, the room is
/// at the buttons' left end, so the buttons after it hold still when Stop
/// shows. Under the line, the buttons start at its left edge in the page's
/// order, Stop in its place among them, and the room takes no space: the
/// buttons before Stop hold still, and those after it make way.
struct DeviceRowLayout: Layout {
    /// Between the line and the buttons beside it: two controls' gap, as
    /// between Change and Stop.
    static let gap = Metrics.controlGap
    /// Between the line and the buttons under it: the card's gap between
    /// rows.
    static let wrapGap = Metrics.rowGap
    /// Between two of the buttons, and between a button and Stop's room:
    /// closer than the line is to them, so they read as one group. With
    /// `gap`, it lets the usual LiveContainer line ("Delivers to
    /// LiveContainer on iPhone 15 Pro" and Change) sit beside them, Stop's
    /// room counted, in Graft's default window, its narrowest, with a few
    /// points to spare.
    static let buttonGap: CGFloat = 6

    /// Marks a subview the row measures and never shows: Stop's room while
    /// Stop doesn't show (`deviceRowReserve()`).
    struct Reserve: LayoutValueKey {
        static let defaultValue = false
    }

    /// Marks the subview that shows in the reserve's room: Stop, while the
    /// app builds (`deviceRowStop()`).
    struct Stop: LayoutValueKey {
        static let defaultValue = false
    }

    /// Whether a row `width` wide holds a device line `line` wide on one
    /// line and buttons `buttons` wide side by side.
    static func sideBySide(line: CGFloat, buttons: CGFloat, width: CGFloat) -> Bool {
        line + gap + buttons <= width + 0.5
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, arrangement.frames) {
            guard let frame else {
                // A reserve, hidden: placed at the row's corner, with no
                // room of its own.
                subview.place(at: bounds.origin, anchor: .topLeading, proposal: .zero)
                continue
            }
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    /// Whether `button` is Stop or its room, which lead the buttons beside
    /// the line.
    private static func isStopsPlace(_ button: LayoutSubview) -> Bool {
        button[Reserve.self] || button[Stop.self]
    }

    /// Where each subview goes, in the subviews' order: the line first, then
    /// the buttons. A reserve's frame is nil: it isn't shown.
    private struct Arrangement {
        var frames: [CGRect?]
        var size: CGSize
    }

    private func arrange(width: CGFloat?, subviews: Subviews) -> Arrangement {
        var frames = [CGRect?](repeating: nil, count: subviews.count)
        guard let line = subviews.first else { return Arrangement(frames: frames, size: .zero) }
        let buttons = Array(subviews.dropFirst())
        let sizes = buttons.map { $0.sizeThatFits(.unspecified) }
        // At their widest: every button and Stop's room, with the gaps
        // between them. As tall as the tallest, Stop's room included, so Stop
        // showing changes neither.
        let widest = sizes.reduce(0) { $0 + $1.width } + Self.buttonGap * CGFloat(max(buttons.count - 1, 0))
        let height = sizes.map(\.height).max() ?? 0
        let oneLine = line.sizeThatFits(.unspecified).width
        let row = width ?? (oneLine + Self.gap + widest)
        guard buttons.contains(where: { !$0[Reserve.self] }),
              Self.sideBySide(line: oneLine, buttons: widest, width: row) else {
            return under(width: width, line: line, buttons: buttons, sizes: sizes, height: height)
        }
        // Side by side, the buttons end at the row's right end, Stop's place
        // first, so the others are where they are whether Stop shows or not.
        var buttonFrames: [Int: CGRect] = [:]
        let order = buttons.indices.filter { Self.isStopsPlace(buttons[$0]) }
            + buttons.indices.filter { !Self.isStopsPlace(buttons[$0]) }
        var x = row - widest
        for index in order {
            let size = sizes[index]
            if !buttons[index][Reserve.self] {
                buttonFrames[index] = CGRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height)
            }
            x += size.width + Self.buttonGap
        }
        // The line takes what the buttons leave, and the two share a first
        // baseline: the sentence reads level with the top title among the
        // buttons that always show, as an `HStack` would line them up, so
        // the line holds still when Stop shows. Never less than its one-line
        // width: `sideBySide` allows half a point short of it, and the line
        // proposed that much less would wrap beside the buttons.
        let lineWidth = max(row - Self.gap - widest, oneLine)
        let lineSize = line.dimensions(in: ProposedViewSize(width: lineWidth, height: nil))
        let lineBaseline = lineSize[VerticalAlignment.firstTextBaseline]
        let titled = buttons.indices.filter { !Self.isStopsPlace(buttons[$0]) }
        let buttonBaseline = (titled.isEmpty ? Array(buttons.indices) : titled).compactMap { index -> CGFloat? in
            let size = sizes[index]
            return buttons[index].dimensions(in: ProposedViewSize(size))[explicit: VerticalAlignment.firstTextBaseline]
                .map { (height - size.height) / 2 + $0 }
        }.min() ?? height
        let baseline = max(lineBaseline, buttonBaseline)
        let lineY = baseline - lineBaseline
        let buttonY = baseline - buttonBaseline
        frames[0] = CGRect(x: 0, y: lineY, width: lineWidth, height: lineSize.height)
        for (index, frame) in buttonFrames {
            frames[index + 1] = frame.offsetBy(dx: 0, dy: buttonY)
        }
        return Arrangement(frames: frames,
                           size: CGSize(width: row, height: max(lineY + lineSize.height, buttonY + height)))
    }

    /// The line in the row's whole width, then the buttons under it, at its
    /// left edge, in their order; a reserve takes no room there. A row wider
    /// than it's given reports its width, as a `VStack` would, so the page's
    /// fit checks still see it.
    private func under(width: CGFloat?, line: LayoutSubview, buttons: [LayoutSubview], sizes: [CGSize],
                       height: CGFloat) -> Arrangement {
        var frames = [CGRect?](repeating: nil, count: buttons.count + 1)
        let lineSize = line.sizeThatFits(ProposedViewSize(width: width, height: nil))
        frames[0] = CGRect(x: 0, y: 0, width: width ?? lineSize.width, height: lineSize.height)
        let shown = buttons.indices.filter { !buttons[$0][Reserve.self] }
        guard !shown.isEmpty else {
            return Arrangement(frames: frames, size: CGSize(width: max(width ?? 0, lineSize.width),
                                                            height: lineSize.height))
        }
        let y = lineSize.height + Self.wrapGap
        var x: CGFloat = 0
        for index in shown {
            let size = sizes[index]
            frames[index + 1] = CGRect(x: x, y: y + (height - size.height) / 2, width: size.width, height: size.height)
            x += size.width + Self.buttonGap
        }
        return Arrangement(frames: frames, size: CGSize(width: max(width ?? 0, lineSize.width, x - Self.buttonGap),
                                                        height: y + height))
    }
}

extension View {
    /// This view as Stop's room on the build card's device row
    /// (`DeviceRowLayout.Reserve`): counted in the row's break, never drawn,
    /// pressed or read by VoiceOver.
    func deviceRowReserve() -> some View {
        hidden()
            .disabled(true)
            .accessibilityHidden(true)
            .layoutValue(key: DeviceRowLayout.Reserve.self, value: true)
    }

    /// This view as Stop on the build card's device row
    /// (`DeviceRowLayout.Stop`): shown in the room the reserve keeps.
    func deviceRowStop() -> some View {
        layoutValue(key: DeviceRowLayout.Stop.self, value: true)
    }
}

/// A pill for each option a build carries, each one clearing its option:
/// the next Build & Install's, or the running build's while it runs, when
/// they wait (`isDisabled`). A row of their own in the build card, over the
/// links, where no device name competes with them for room.
///
/// Up to five can show at once, and one of them is named after the device,
/// so its width is a phone's name. That one gives first (`gives`): the
/// others keep their whole labels, and it's cut short at its end. Each keeps
/// `lineLimit(1)` and a `.help` with its full label, so what a pill loses is
/// recoverable.
struct BuildOptionPills: View {
    struct Pill: Hashable {
        let option: BuildOptions.Option
        let label: String

        /// Whether this pill gives up its width first: the device's, whose
        /// label is a device name of any length.
        var gives: Bool {
            if case .device = option { return true }
            return false
        }
    }

    let pills: [Pill]
    let isDisabled: Bool
    let onClear: (BuildOptions.Option) -> Void

    var body: some View {
        if !pills.isEmpty {
            HStack(spacing: Metrics.controlGap) {
                ForEach(pills, id: \.self) { pill in
                    Button {
                        onClear(pill.option)
                    } label: {
                        HStack(spacing: 4) {
                            Text(pill.label).font(AppFont.monoSmall).lineLimit(1)
                            Symbols.clearOption.image(size: 8)
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Palette.warn.opacity(0.18))
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.warn)
                    .help("Clear \(pill.label)")
                    .disabled(isDisabled)
                    .layoutPriority(pill.gives ? -1 : 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The links at the foot of the build card (D§6.1 set 2): Build without
/// installing; Build for this Mac where Build options offers it, with Get
/// PlayCover when PlayCover isn't installed and, on a Mac without Apple
/// silicon, Build options' line saying why neither can run; and Open with
/// JIT… where the header had it (`offersOpenWithJIT`).
///
/// Each keeps the label, tooltip and wait it has elsewhere: Build without
/// installing `NoDeviceLine`'s, Build for this Mac and Get PlayCover
/// `MacBuildSection`'s, Open with JIT… the header button's. The page owns
/// what each one does and when it waits.
struct BuildLinks: View {
    /// One link's state and press, which the page owns.
    struct Entry {
        let isDisabled: Bool
        let help: String
        let action: () -> Void
    }

    let withoutInstalling: Entry
    /// Build for this Mac; nil where Build options doesn't offer it (an
    /// Apple TV app, `AppDetailView.offersMacBuild`).
    var macBuild: Entry? = nil
    /// Whether PlayCover is installed, and its releases page, for Get
    /// PlayCover.
    var playCover: PlayCover = .inert
    /// Open with JIT…; nil where the header wouldn't have shown it.
    var openWithJIT: Entry? = nil
    /// Without Apple silicon, Build for this Mac can't run here
    /// (`MacSupport.unavailableLine`), as in Build options.
    @Environment(\.macSupport) private var mac

    /// Whether the row offers Open with JIT…: exactly where the header showed
    /// it (`JITStore.placement` is `.header`), on a device without TXM for
    /// any app and on a TXM device for an app known to request JIT. Any other
    /// app has it in Build options only, and with no check, nowhere.
    static func offersOpenWithJIT(_ check: JITCheckRecord?) -> Bool {
        JITStore.placement(check: check) == .header
    }

    var body: some View {
        let unavailable = mac.unavailableLine
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: Metrics.columnGutter) {
                link(NoDeviceLine.buildLabel, withoutInstalling)
                if let macBuild {
                    link(MacBuildSection.buildLabel,
                         Entry(isDisabled: macBuild.isDisabled || unavailable != nil,
                              help: unavailable ?? macBuild.help, action: macBuild.action))
                    // Asked on each draw, as Build options asks it, so
                    // PlayCover installed while Graft is open counts. The
                    // link is the page's whole word on PlayCover missing:
                    // Build options' sentence about it stays in Build options.
                    if !playCover.isInstalled {
                        link(MacBuildSection.getLabel,
                             Entry(isDisabled: unavailable != nil, help: unavailable ?? MacBuildSection.getHelp,
                                  action: { playCover.openReleasesPage() }))
                    }
                }
                if let openWithJIT {
                    link(JITStore.buttonLabel, openWithJIT)
                }
            }
            // Why the two Mac links wait on a Mac without Apple silicon, dim,
            // in Build options' words (`MacBuildSection`).
            if macBuild != nil, let unavailable {
                Text(unavailable)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// One link, in the style of `NoDeviceLine`'s Build without installing.
    /// Dim while it waits: a borderless button in a color of its own doesn't
    /// dim when disabled, and mid-build the links wait.
    private func link(_ title: String, _ link: Entry) -> some View {
        Button(title, action: link.action)
            .buttonStyle(.borderless)
            .foregroundStyle(link.isDisabled ? Palette.textDim : Palette.accent)
            .controlSize(.small)
            .fixedSize()
            .disabled(link.isDisabled)
            .help(link.help)
    }
}
