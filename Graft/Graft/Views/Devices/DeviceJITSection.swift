import SwiftUI

/// The device page's JIT section (spec §7.4, D§6.2), shown only when it has
/// something to say (`shows`): during a session, when Graft's disk image can
/// be removed, when the disk image can't be read, or on an untested iOS.
/// Whether this iPhone gives JIT only to apps that request it is the Open
/// with JIT sheet's line, where it matters. No Open button: the action
/// belongs to an app. Every line is `lineLimit`-ed, never `fixedSize`
/// (`DeviceDetailLayoutTests`).
struct DeviceJITSection: View {
    @ObservedObject var store: JITStore
    let device: DeviceRecord
    let check: JITCheckRecord

    private var kind: String { device.model.hasPrefix("iPad") ? "iPad" : "iPhone" }

    static let removingLine = "Removing the developer disk image…"

    /// Whether the page shows the section: a session on this device, the
    /// disk image Graft set up that a restart won't take off (Remove), a disk
    /// image the check couldn't read, or an iOS Graft hasn't tested.
    static func shows(check: JITCheckRecord, sessionHere: Bool) -> Bool {
        sessionHere || offersRemove(check: check) || check.ddi == nil || check.iosUntested
    }

    /// The image as the check read it: on the device, not, or unread (the
    /// check couldn't read the device's image mounter: `ddi` nil), which is
    /// no answer, so not "not set up". The one Graft set up, with its date,
    /// reads "Developer disk image (set up by Graft on Dec 6)" beside Remove.
    static func diskImageLine(check: JITCheckRecord, kind: String) -> String {
        guard let ddi = check.ddi else {
            return "Developer disk image: Graft couldn't read it on this \(kind)."
        }
        guard ddi == "mounted" else {
            return "Developer disk image: not set up. Graft sets it up the first time you open an app with JIT."
        }
        if offersRemove(check: check), let at = check.ddiSetUpAt, let date = DateHelpers.parseISO8601(at) {
            return "Developer disk image (set up by Graft on \(setUpDay(date)))"
        }
        return check.ddiPersists == CLIContract.JIT.untilRemoved
            ? "Developer disk image: on this \(kind) until you remove it"
            : "Developer disk image: on this \(kind) until it restarts"
    }

    /// "Dec 6": the month and day, in the reader's locale.
    static func setUpDay(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter.string(from: date)
    }

    /// Remove only the image Graft set up (`ddi_ours`: its record and what
    /// the device reports for the image agree), and only one a restart won't
    /// take off.
    static func offersRemove(check: JITCheckRecord) -> Bool {
        check.ddi == "mounted" && check.ddiOurs && check.ddiPersists == CLIContract.JIT.untilRemoved
    }

    /// Remove's tooltip. On iOS 27 nothing on the device tells Graft's setup
    /// from another tool's of the same version, so it says what removing the
    /// image means for such a tool.
    static func removeHelp(kind: String) -> String {
        "Remove the developer disk image Graft set up on this \(kind). If Xcode or another tool uses it "
            + "too, that tool sets it up again when it needs it."
    }

    static func sessionLine(_ s: JITStore.Session) -> String {
        switch s.phase {
        case .waiting: return "\(s.appName): waiting for a JIT request"
        case .attachedAfterAsking: return "\(s.appName): JIT is on; Graft stays connected"
        default: return "\(s.appName): opening with JIT…"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("JIT").labelCaps()
            HStack(spacing: Metrics.controlGap) {
                dim(Self.diskImageLine(check: check, kind: kind))
                if store.removing == device.udid {
                    ProgressView().controlSize(.small)
                    dim(Self.removingLine)
                } else if Self.offersRemove(check: check) {
                    let why = store.removeRefusal(udid: device.udid)
                    Button("Remove") { Task { await store.removeDDI(udid: device.udid) } }
                        .controlSize(.small)
                        .disabled(why != nil)
                        .help(why ?? Self.removeHelp(kind: kind))
                }
            }
            if let error = store.removeErrors[device.udid] {
                Text(error).font(AppFont.monoSmall).foregroundStyle(Palette.danger).lineLimit(3)
            }
            if let untested = OpenWithJITSheet.untestedLine(check: check) { dim(untested) }
            if let s = store.session, s.key.udid == device.udid, s.ending == nil {
                HStack(spacing: Metrics.controlGap) {
                    dim(Self.sessionLine(s))
                    Button("Stop") { store.stop() }.controlSize(.small).disabled(s.stopRequested)
                }
            }
        }
    }

    private func dim(_ text: String) -> some View {
        Text(text).font(AppFont.monoSmall).foregroundStyle(Palette.textDim).lineLimit(3)
    }
}
