import SwiftUI

/// Open with JIT's sheet (spec §7.2, §7.3, as the phone tests and the
/// release review changed them).
///
/// An app Graft installed directly: what will happen, then Open with JIT.
/// A LiveContainer app: multitask mode only (T4 failed, T4m passed), so the
/// person sets Multitask to Yes for it in LiveContainer, closes it there if
/// it's open, presses Start Watching, and taps it only once Graft says it's
/// watching: Graft takes its baseline after the tunnel and the disk image,
/// and a tap before that is lost in it (B4). Once running, the sheet shows
/// one progress line and can be hidden (the pane then shows
/// `JITSessionLine`). Its Stop goes through `JITStore.stop()`, whose
/// question `JITStopQuestion` asks at window level (B6). `device` is the
/// record `JITStore` kept (B7).
struct OpenWithJITSheet: View {
    @ObservedObject var store: JITStore
    let app: AppRecord
    let device: DeviceRecord
    let check: JITCheckRecord?

    private var appName: String { app.shownName }
    private var livecontainer: Bool { app.delivery == .livecontainer }
    private var kind: String { device.model.hasPrefix("iPad") ? "iPad" : "iPhone" }
    private var session: JITStore.Session? {
        store.session?.key == JITStore.Key(app: app.name, udid: device.udid) ? store.session : nil
    }

    // MARK: words

    static func title(appName: String, livecontainer: Bool) -> String {
        livecontainer ? "Open \(appName) with JIT in LiveContainer" : "Open \(appName) with JIT"
    }

    static func openingLine(check: JITCheckRecord, appName: String, deviceName: String, kind: String) -> String {
        switch check.txm {
        case false?:
            return "Graft opens \(appName) with JIT. It takes a few seconds."
        case nil:
            return "Graft can't tell whether this \(kind) needs apps to ask for JIT, so it waits for \(appName) "
                + "to ask. If \(appName) doesn't need to ask, it has JIT while Graft waits."
        case true?:
            let seen = check.app?.protocolSeen ?? "none"
            if seen == CLIContract.JIT.protocolUniversal, check.app?.protocolTested == false {
                return "\(appName) asks for JIT in a way Graft hasn't been tested with yet. Graft answers it, and "
                    + "says whether it worked. Keep \(deviceName) connected."
            }
            if seen != "none" {
                return "\(appName) asks for JIT when it needs it. Keep \(deviceName) connected until Graft says "
                    + "JIT is on."
            }
            return "On this \(kind), an app can use JIT only if it was built to ask for it, and most apps "
                + "aren't. If \(appName) wasn't, it opens as usual, without JIT."
        }
    }

    static func closesLine(appName: String) -> String {
        "Graft closes \(appName) if it's open, then opens it again."
    }

    static func settingLine(appName: String) -> String {
        "If \(appName) has a setting for how it gets JIT, choose the one that waits for a debugger."
    }

    static func firstTimeLine(check: JITCheckRecord, deviceName: String, kind: String) -> String? {
        guard check.ddi == "not-mounted" else { return nil }
        let stays = check.ddiPersists == CLIContract.JIT.untilRemoved
            ? "until you remove it on this \(kind)'s page in Graft" : "until it restarts"
        return "The first time after \(deviceName) restarts, Graft sets up Apple's developer disk image on it. "
            + "Graft downloads it from GitHub once (about 18 MB), and Apple approves it for this \(kind), so this "
            + "Mac needs to be online. It stays on the \(kind) \(stays)."
    }

    /// "Not tested on iOS 27 yet.": the major version, as people say it.
    static func untestedLine(check: JITCheckRecord) -> String? {
        guard check.iosUntested else { return nil }
        let major = check.iosVersion?.split(separator: ".").first.map(String.init) ?? "this version"
        return "Not tested on iOS \(major) yet."
    }

    static func multitaskStep(appName: String, deviceName: String) -> String {
        "In LiveContainer on \(deviceName), touch and hold \(appName), tap Settings, and set Multitask to Yes."
    }

    /// Graft attaches only to a LiveProcess that starts once it's watching,
    /// so an app already open there is never attached to (the hands-on's D6).
    static func closeFirstStep(appName: String) -> String {
        "If \(appName) is already open in LiveContainer, close it first: swipe it away in the App Switcher."
    }

    static func tapStep(appName: String) -> String {
        "Press Start Watching. When Graft says it's watching, tap \(appName) in LiveContainer."
    }

    /// The LiveContainer sheet's numbered steps, in order.
    static func livecontainerSteps(appName: String, deviceName: String) -> [String] {
        [multitaskStep(appName: appName, deviceName: deviceName), closeFirstStep(appName: appName),
         tapStep(appName: appName)]
    }

    static func notYet(appName: String) -> String { "Don't tap \(appName) yet: Graft says when." }

    /// A LiveContainer session that isn't watching yet holds the tap back.
    static func holdsTheTap(_ s: JITStore.Session) -> Bool {
        guard s.livecontainer, s.ending == nil else { return false }
        switch s.phase {
        case .starting, .connecting, .downloading, .approving, .mounting: return true
        default: return false
        }
    }

    static func footnote(appName: String) -> String {
        "If another JIT tool opens when you tap \(appName), go back to LiveContainer."
    }

    static func primaryButton(livecontainer: Bool) -> String { livecontainer ? "Start Watching" : "Open with JIT" }

    static let stopTitle = "Stop waiting?"
    static func stopBody(appName: String) -> String { "If \(appName) asks for JIT after Graft lets go, it closes." }
    static let keepWaiting = "Keep Waiting"
    static let stopButton = "Stop"

    // MARK: view

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.sectionGap) {
            Text(Self.title(appName: appName, livecontainer: livecontainer))
                .font(AppFont.title)
                .lineLimit(2)
            if let session { running(session) } else { before }
        }
        .padding(Metrics.paneGutter)
        .frame(width: 520)
        // Graft's own background, as every sheet has: the window's is
        // another color, and the words are drawn for this one.
        .background(Palette.bg)
    }

    @ViewBuilder private var before: some View {
        VStack(alignment: .leading, spacing: 8) {
            if livecontainer {
                let steps = Self.livecontainerSteps(appName: appName, deviceName: device.name)
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in numbered(index + 1, step) }
            } else if let check {
                line(Self.openingLine(check: check, appName: appName, deviceName: device.name, kind: kind))
                line(Self.closesLine(appName: appName))
            }
            if let check, let seen = check.app?.protocolSeen, seen != "none" {
                line(Self.settingLine(appName: appName))
            }
            if let check, let first = Self.firstTimeLine(check: check, deviceName: device.name, kind: kind) {
                line(first, dim: true)
            }
            if let check, let untested = Self.untestedLine(check: check) { line(untested, dim: true) }
            if livecontainer { line(Self.footnote(appName: appName), dim: true) }
        }
        HStack {
            Spacer()
            Button("Cancel") { store.dismiss() }.keyboardShortcut(.cancelAction)
            Button(Self.primaryButton(livecontainer: livecontainer)) {
                store.start(app: app.name, appName: appName, device: device, livecontainer: livecontainer)
            }
            .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private func running(_ s: JITStore.Session) -> some View {
        if let ending = JITStore.endingLine(s) {
            line(ending)
            if case let .failed(_, hint?) = s.ending { line(hint, dim: true) }
            if case let .nextStep(_, hint?) = s.ending { line(hint, dim: true) }
            HStack {
                Spacer()
                if case .failed = s.ending {
                    Button("Try Again") {
                        store.start(app: app.name, appName: appName, device: device, livecontainer: livecontainer)
                    }
                }
                Button("Done") { store.dismiss() }.keyboardShortcut(.defaultAction)
            }
        } else {
            HStack(spacing: Metrics.controlGap) {
                ProgressView().controlSize(.small)
                line(JITStore.progressLine(s))
            }
            if Self.holdsTheTap(s) { line(Self.notYet(appName: appName), dim: true) }
            if livecontainer { line(Self.footnote(appName: appName), dim: true) }
            HStack {
                Spacer()
                Button("Hide") { store.hide() }
                Button(Self.stopButton) { store.stop() }.disabled(s.stopRequested)
            }
        }
    }

    private func line(_ text: String, dim: Bool = false) -> some View {
        Text(text)
            .font(dim ? AppFont.monoSmall : AppFont.body)
            .foregroundStyle(dim ? Palette.textDim : Palette.text)
            .lineLimit(5)
    }

    private func numbered(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(n).").font(AppFont.body).foregroundStyle(Palette.textDim)
            line(text)
        }
    }
}
