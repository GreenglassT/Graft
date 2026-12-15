import SwiftUI

/// "Set up jailbreak dumping" (spec 2.4 §3.3): what's missing on the device,
/// each with the CLI's own copyable commands, rechecked with Check again.
/// Graft shows the steps; it doesn't run them.
///
/// Every row comes from `--decrypt-check`'s answer: `frida_server_setup` for
/// the frida-server steps (the deb picked from the jailbreak type the CLI
/// detected, its pinned SHA-256, the commands), `checks[]` for the rest, and,
/// while nothing can dump, `backends[]`: each tool's own reason. Nothing here
/// composes a command.
struct SetupJailbreakDumpingSheet: View {
    struct Row: Hashable {
        let title: String
        let detail: String
        /// Said in the warning colour under the detail: the rootful deb has
        /// never been installed on a real device.
        let caveat: String?
        /// Shell lines for the person to run on this Mac, in order.
        let commands: [String]
        /// Whether Set root password… goes under it.
        var offersPassword = false
        /// Said behind a disclosure under the commands: what a failed step
        /// leaves, and the way out.
        var recovery: String? = nil
        /// The disclosure's title.
        var recoveryTitle: String? = nil
    }

    static let title = "Set up jailbreak dumping"
    static let rootPasswordTitle = "Root password"
    static let toolsTitle = "Dump tools"
    static let notReadyTitle = "No dump tool is ready"
    static let nothingMissing = "Nothing is missing."
    static let untestedCaveat = "untested on a rootful device"
    /// The sheet's intro (spec §7.8).
    static let intro = "Graft doesn't run these steps. Run them in Terminal, then click Check again."
    static let noAnswer = "The check returned no result. Click Check again."
    /// The frida-server row's account of a failed `dpkg -i` (spec 2.4 §3.3,
    /// the release session's review of the steps): what state that leaves,
    /// and the two ways out. Behind the disclosure `dpkgTitle`.
    static let dpkgTitle = "If dpkg -i fails"
    static let dpkgFailed = "The old frida-server stays installed and running, but unheld. Fix apt (often "
        + "apt-get -f install), then run the last step again, or hold it again with "
        + "apt-mark hold re.frida.server."

    /// The frida-server row's line above its commands, naming the device.
    static func fridaLine(deviceName: String) -> String {
        "Run these in Terminal on this Mac, in order. They check the file's SHA-256, then install it as "
            + "root on \(deviceName)."
    }

    /// "frida-server 16.6.6", from the deb's own name
    /// (`frida_16.6.6_iphoneos-arm64.deb`), so the version is the CLI's.
    static func fridaTitle(deb: String) -> String {
        let parts = deb.split(separator: "_")
        guard parts.count >= 2, parts[0] == "frida" else { return "frida-server" }
        return "frida-server \(parts[1])"
    }

    static func rows(checks: [DecryptCheckRecord.Check], setup: FridaServerSetup?,
                     deviceName: String = "this device") -> [Row] {
        var out: [Row] = []
        if let setup {
            out.append(Row(
                title: fridaTitle(deb: setup.deb),
                detail: fridaLine(deviceName: deviceName),
                caveat: setup.tested ? nil : untestedCaveat,
                commands: setup.steps,
                recovery: dpkgFailed, recoveryTitle: dpkgTitle
            ))
        }
        let ssh = checks.first { $0.key == CLIContract.DecryptCheck.ssh && !$0.ok }
        if ssh?.reason == CLIContract.DecryptCheck.SSHReason.noPassword {
            out.append(Row(
                title: rootPasswordTitle,
                detail: "Set it with Set root password…, or set GRAFT_SSH_KEY to a key file.",
                caveat: nil, commands: [], offersPassword: true
            ))
        } else if let ssh {
            // The SSH check's other failures, in the CLI's words: OpenSSH not
            // answering, the stored password refused, which
            // the same button fixes, or the key refused (`key_rejected`),
            // which it doesn't: its fix is the key.
            out.append(Row(
                title: ssh.label, detail: ssh.fix ?? ssh.detail, caveat: nil, commands: [],
                offersPassword: ssh.reason == CLIContract.DecryptCheck.SSHReason.loginRejected
            ))
        }
        // Not "App on screen": a dump opens the app itself.
        for c in checks where !c.ok && c.key != CLIContract.DecryptCheck.ssh
            && c.key != CLIContract.DecryptCheck.foreground {
            out.append(Row(title: c.label, detail: c.fix ?? c.detail, caveat: nil, commands: []))
        }
        return out
    }

    /// Everything the sheet lists for this answer: the checks' and the
    /// setup's rows, and, while nothing can dump (`can_dump_from_list`
    /// false), why each tool can't, in the card's words
    /// (`DeviceDecryptSection.backendLines`). A check can pass and the setup
    /// name nothing while every tool is still blocked (frida-ios-dump not set
    /// up, bagbak without Node): those reasons are what's missing then.
    static func rows(for readiness: DecryptCheckRecord, deviceName: String = "this device") -> [Row] {
        var out = rows(checks: readiness.checks, setup: readiness.fridaServerSetup, deviceName: deviceName)
        guard !readiness.canDumpFromList else { return out }
        let lines = DeviceDecryptSection.backendLines(readiness.backends.filter { !$0.usable })
        if !lines.isEmpty {
            out.append(Row(title: toolsTitle, detail: lines.map(\.text).joined(separator: "\n"),
                           caveat: nil, commands: []))
        }
        if out.isEmpty {
            // Nothing can dump and nothing says why: the CLI's own line, not
            // a sheet that reads as done.
            out.append(Row(title: notReadyTitle,
                           detail: DeviceDecryptSection.headline(summary: readiness.summary,
                                                                 canDumpFromList: false),
                           caveat: nil, commands: []))
        }
        return out
    }

    /// "Nothing is missing.": only when something can dump and no row is left.
    static func saysNothingIsMissing(_ readiness: DecryptCheckRecord) -> Bool {
        readiness.canDumpFromList && rows(for: readiness).isEmpty
    }

    let device: DeviceRecord
    @ObservedObject var deviceApps: DeviceAppsStore
    /// Closes this sheet and opens the root password one: the card presents
    /// this, and the device page presents that (`DeviceDetailView`).
    let onSetSSHPassword: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let readiness = deviceApps.readiness[device.udid]
        let rows = readiness.map { Self.rows(for: $0, deviceName: device.name) } ?? []
        // The rows scroll and the buttons stay pinned below them, as
        // `SetUpLiveContainerSheet`'s do: eight frida-server steps and every
        // check failing is taller than a laptop's sheet, and Done must stay
        // in reach.
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Self.title)
                            .font(AppFont.bodyMedium)
                            .foregroundStyle(Palette.text)
                        Text(Self.intro)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.textDim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if readiness == nil {
                        Text(deviceApps.isChecking ? "Checking the \(device.kindName)…"
                                                   : Self.noAnswer)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.textDim)
                    } else if let readiness, Self.saysNothingIsMissing(readiness) {
                        Text(Self.nothingMissing)
                            .font(AppFont.monoSmall)
                            .foregroundStyle(Palette.textDim)
                    }
                    ForEach(rows, id: \.self) { row in
                        rowView(row)
                    }
                }
                .padding(Metrics.popoverGutter)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().background(Palette.line)
            HStack(spacing: Metrics.controlGap) {
                Button("Check again") { Task { await deviceApps.checkReadiness(udid: device.udid) } }
                    .disabled(deviceApps.isChecking)
                if deviceApps.isChecking {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(Metrics.popoverGutter)
        }
        // A fixed width, as `SSHPasswordSheet`'s: the commands and the detail
        // wrap at it rather than ask the window for theirs. The height is the
        // scroll view's to give: it has no ideal height of its own.
        .frame(width: 560)
        .frame(minHeight: 320, idealHeight: 560)
        .background(Palette.bg)
    }

    private func rowView(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: Metrics.titleGap) {
            Text(row.title)
                .font(AppFont.bodyMedium)
                .foregroundStyle(Palette.text)
            Text(row.detail)
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.textDim)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let caveat = row.caveat {
                Text(caveat)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.warn)
            }
            if !row.commands.isEmpty {
                AppStoreSettingsSection.SetupCommands(commands: row.commands)
            }
            if let recovery = row.recovery, let title = row.recoveryTitle {
                DisclosureGroup(title) {
                    Text(recovery)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(Palette.textDim)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(Palette.textDim)
            }
            if row.offersPassword {
                Button("Set root password…", action: onSetSSHPassword)
                    .controlSize(.small)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
