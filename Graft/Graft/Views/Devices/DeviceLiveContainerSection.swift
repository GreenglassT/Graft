import AppKit
import SwiftUI

/// LiveContainer on **this** device: what is installed, in one line per
/// copy, and the way into installing it properly (D§6.2).
///
/// "Properly" is the point of the section. LiveContainer built like any other
/// app, through zsign, gets a wildcard profile's keychain *pattern* written
/// into its signature as a literal — which switches off LiveContainer's
/// keychain redirection, so no guest app can keep a login. The CLI's
/// `--lc-install` signs it the way AltStore does.
///
/// **The setup is one sheet** (`SetUpLiveContainerSheet`, spec §5c), which
/// the card's button opens: the install, the certificate and the steps
/// LiveContainer needs afterward. The button is named for what the device
/// needs (`SetUpButton`): **Install LiveContainer…**, **Update
/// LiveContainer…** or **Set up LiveContainer…**. What stays here is the
/// line saying what's installed, the warnings, and ⋯, whose **Remove
/// certificate and IPAs…** asks first. The header's Refresh re-reads this section
/// (`DeviceDetailView.refreshAll`), so it has no refresh of its own.
///
/// Like `DeviceDecryptSection`, it belongs to one device: `device.udid` is
/// passed to every call and nothing here can name another. And like that
/// card, it re-derives nothing — who manages the device, the latest release,
/// whether a certificate is still there — those are the CLI's answers
/// (`--lc-status`).
///
/// A device with SideStore or AltStore on it gets a read-only notice.
/// Replacing AltStore's copies would orphan every guest app's JIT-less
/// signature, and AltStore would refresh its own copy back over Graft's; the
/// CLI refuses for the same reason, so a paid account is offered no Set up
/// there. A free Apple ID's sheet is the steps a SideStore phone takes anyway,
/// so it is.
///
/// `--lc-status` and `--lc-clean` work on either account, so the listing and
/// Remove certificate and IPAs… are the same on both, and ⋯ is there for every
/// LiveContainer the phone has, whoever installed it (`blocks(for:account:)`).
struct DeviceLiveContainerSection: View {
    let device: DeviceRecord
    @ObservedObject var store: LiveContainerStore
    /// `ConfigStore.account`. Nil (not known yet) disables nothing.
    let account: AccountMode?
    /// Remove certificate and IPAs…'s question is up. Bound, as
    /// `AppStoreMoreMenu.confirmingGetAgain` is, so a test can read and
    /// raise it; `DeviceDetailView` holds it.
    @Binding var confirmingRemove: Bool
    /// Open Set Up LiveContainer for this device, with the button that
    /// opened it, whose verb the sheet uses. `ContentView` presents the
    /// sheet, through `DeviceDetailView.onSetUpLiveContainer`, which requires
    /// it; this default is for the tests that host the section alone.
    var onSetUp: (SetUpButton) -> Void = { _ in }

    /// The LiveContainer button's name on a device whose LiveContainer is
    /// neither missing nor behind (`SetUpButton`), and the app page bar's
    /// for a device without one (`BuildTargetBar`).
    static let setUpLabel = SetUpButton.setUp.label
    static let installLabel = SetUpButton.install.label
    static let updateLabel = SetUpButton.update.label
    /// The line in place of a copy's when the device has none (D§6.2).
    static let notInstalledLine = "LiveContainer not installed"

    /// The button that opens Set Up LiveContainer, named for what the
    /// device needs. Each opens the same sheet.
    enum SetUpButton: Equatable {
        /// The device has no LiveContainer, and Set up can install it: not
        /// a free Apple ID.
        case install
        /// A newer release than a copy on the device is out
        /// (`LCStatusRecord.updateAvailable`, the CLI's answer), and Set up
        /// can install it: not a free Apple ID.
        case update
        /// Neither, or a free Apple ID: the setup's other steps, such as
        /// the certificate, or on a free Apple ID SideStore's steps.
        case setUp

        var label: String {
            switch self {
            case .install: return "Install LiveContainer…"
            case .update: return "Update LiveContainer…"
            case .setUp: return "Set up LiveContainer…"
            }
        }

        /// The button's verb, which the sheet it opens uses in its title
        /// and on its own button (`SetUpLiveContainerSheet.verb`).
        var verb: String {
            switch self {
            case .install: return "Install"
            case .update: return "Update"
            case .setUp: return "Set up"
            }
        }

        /// Filled (`filledStyle`) only for an update, the one thing on the
        /// device's page waiting to be done; the others are bordered. The
        /// page has no other filled button.
        var filled: Bool { self == .update }
    }

    /// Which name the button has: the one rule for this card's button and
    /// the app page's build bar's, beside "LiveContainer isn't on …"
    /// (`BuildTargetBar`), so the two always agree. `installed`: the device
    /// has a LiveContainer; `updateAvailable`: a newer release than a copy on
    /// it is out. A free Apple ID's sheet installs nothing: SideStore or
    /// iloader installs and updates LiveContainer there, as the line under
    /// the button says (`freeAccountNotes`). So on a free Apple ID the
    /// button is Set up LiveContainer… in every state. An account not known
    /// yet (nil) is named as a paid one is.
    nonisolated static func setUpButton(installed: Bool, updateAvailable: Bool, account: AccountMode?) -> SetUpButton {
        if account.isFree { return .setUp }
        if !installed { return .install }
        if updateAvailable { return .update }
        return .setUp
    }

    /// `setUpButton(installed:updateAvailable:account:)` for what
    /// `--lc-status` says of the device.
    nonisolated static func setUpButton(for status: LCStatusRecord, account: AccountMode?) -> SetUpButton {
        setUpButton(installed: !status.instances.isEmpty, updateAvailable: status.updateAvailable, account: account)
    }

    /// Update LiveContainer…'s style: filled (`FilledButtonStyle`), as Get
    /// latest from App Store is on an app's page without an IPA. A value,
    /// so a test can say which.
    static let filledStyle = FilledButtonStyle()
    /// What LiveContainer is for, on the not-installed line's tooltip. It
    /// signs each app as you import it, which is how a guest app runs (the
    /// README's LiveContainer section).
    static let whatItDoes = "Runs apps delivered by Graft, signing each one on import."

    /// A copy's tooltip, once a build can go in: where builds go.
    nonisolated static func readyLine(name: String) -> String {
        "Ready: builds are delivered to LiveContainer on \(name)."
    }

    /// One copy, in one line: "LiveContainer 3.4.0 · up to date", or
    /// "· 3.5.0 available". With the latest release unknown (the lookup
    /// failed), the copy and its version alone. A legacy copy, which the CLI
    /// never counts as having an update, gets no status.
    nonisolated static func instanceLine(_ instance: LCInstanceRecord, latest: LCStatusRecord.Latest?) -> String {
        versionLine(name: instance.displayName, version: instance.version,
                    legacy: instance.role == "legacy", latest: latest)
    }

    nonisolated private static func versionLine(name: String, version: String, legacy: Bool,
                                                latest: LCStatusRecord.Latest?) -> String {
        let copy = "\(name) \(version)"
        guard let latest, !legacy else { return copy }
        let behind = version.compare(latest.version, options: .numeric) == .orderedAscending
        return behind ? "\(copy) · \(latest.version) available" : "\(copy) · up to date"
    }

    /// One line of the copies' list. `instance` is the copy the line is
    /// about, so the view can warn under a wildcard-signed one; nil for a
    /// line that speaks for several.
    struct InstanceListLine: Equatable {
        let text: String
        let dim: Bool
        let instance: LCInstanceRecord?
    }

    /// The copies' lines. Two or more copies on one version, none wildcard
    /// signed or legacy, say it once, as "LiveContainer 3.7.2 · 3.8.15
    /// available", with a dim line naming them. Any other set gets one line
    /// per copy (`instanceLine`), so a version that differs, a warning or a
    /// legacy copy is never folded away.
    nonisolated static func instanceLines(_ instances: [LCInstanceRecord],
                                          latest: LCStatusRecord.Latest?) -> [InstanceListLine] {
        if instances.count >= 2, let version = instances.first?.version,
           instances.allSatisfy({ $0.version == version && !$0.wildcardSigned && $0.role != "legacy" }) {
            return [
                InstanceListLine(text: versionLine(name: "LiveContainer", version: version, legacy: false, latest: latest),
                                 dim: false, instance: nil),
                InstanceListLine(text: "\(instances.count) copies on this device: "
                                    + instances.map(\.displayName).joined(separator: ", "),
                                 dim: true, instance: nil),
            ]
        }
        return instances.map {
            InstanceListLine(text: instanceLine($0, latest: latest), dim: false, instance: $0)
        }
    }

    /// The line under a copy signed with a wildcard profile, naming the
    /// card's button in that state by its word (`button`).
    nonisolated static func wildcardLine(button: SetUpButton) -> String {
        "Apps in this copy can't stay signed in: it has a wildcard signature. Delete it on the "
            + "device, which erases its data, then use \(button.verb) to install a copy that keeps sign-ins."
    }
    /// The SideStore or AltStore source's Copy, said in full for VoiceOver
    /// and its tooltip.
    static let copySourceLabel = "Copy the LiveContainer source URL"

    /// The reminder, before its Remove certificate button (spec §5c): the
    /// fact, and why it matters.
    nonisolated static func reminder(name: String) -> String {
        "Certificate still on \(name). Apps in LiveContainer can read it."
    }
    static let removeCertificateLabel = "Remove certificate"

    /// While another device's LiveContainer task runs: this one's wait.
    nonisolated static func busyLine(elsewhere name: String) -> String {
        "LiveContainer task running on \(name). This device's actions wait until it finishes."
    }

    /// ⋯'s accessibility label and tooltip: a glyph says nothing.
    static let moreLabel = "LiveContainer actions"

    /// What ⋯ holds.
    enum MoreItem: Hashable {
        /// `--lc-clean`: the certificate and the IPAs Graft delivered, from
        /// every LiveContainer on the device. Asks first.
        case removeCertificateAndIPAs

        var label: String {
            switch self {
            case .removeCertificateAndIPAs: return "Remove certificate and IPAs…"
            }
        }
    }

    /// Remove certificate and IPAs…'s question (D§6.2).
    nonisolated static func removeTitle(name: String) -> String {
        "Remove the certificate and IPAs from \(name)?"
    }
    static let removeMessage = "Removes the signing certificate and the IPAs Graft delivered from "
        + "LiveContainer's Documents folder. Nothing else changes."

    private var status: LCStatusRecord? { store.status[device.udid] }
    private var run: LiveContainerStore.Run? { store.run(for: device.udid) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content
            if let run {
                LiveContainerRunReport(
                    run: run, instances: status?.instances ?? [], onStop: { store.stop() }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Metrics.cardPadding)
        .cardStyle()
        .task(id: device.udid) {
            store.remember(device)
            await store.load(udid: device.udid)
        }
        .alert(Self.removeTitle(name: device.name), isPresented: $confirmingRemove) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { store.startClean(udid: device.udid) }
        } message: {
            Text(Self.removeMessage)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let elsewhere = store.busyElsewhere(than: device.udid) {
            dim(Self.busyLine(elsewhere: store.name(of: elsewhere)))
        }
        // Shown whenever the last check failed, stale status or not: the
        // reading below may be from before the device went away, and saying
        // nothing about a failed Refresh reads as a successful one.
        if let error = store.loadErrors[device.udid] {
            ErrorBanner(message: error, fit: .inset,
                        onDismiss: { store.loadErrors[device.udid] = nil })
        }
        if !store.hasLoaded.contains(device.udid) {
            dim("Checking the device…")
        } else if let status {
            if !status.reachable {
                dim("Couldn't read the device: \(status.error ?? "no answer")")
            } else {
                let blocks = Self.blocks(for: status, account: account)
                HStack(alignment: .firstTextBaseline, spacing: Metrics.controlGap) {
                    instanceList(status)
                    Spacer(minLength: Metrics.controlGap)
                    if blocks.contains(.setUp) { setUpControl(Self.setUpButton(for: status, account: account)) }
                    if blocks.contains(.more) { moreMenu(status) }
                }
                ForEach(blocks, id: \.self) { block in
                    switch block {
                    case .certificateReminder: certificateReminder
                    case .altStoreNotice: altStoreNotice(status)
                    case .freeNotes:
                        ForEach(Self.freeAccountNotes(for: status), id: \.self) { dim($0) }
                    case .setUp, .more: EmptyView()
                    }
                }
            }
        }
    }

    /// The parts of the section, in order. `setUp` and `more` sit on the
    /// line with the copies; the rest under it.
    enum Block: Hashable {
        /// A certificate Graft copied to the device is still there (spec §5c).
        case certificateReminder
        case altStoreNotice
        case freeNotes
        /// Set up LiveContainer…, which opens the sheet with every install
        /// and certificate control.
        case setUp
        /// ⋯, with Remove certificate and IPAs….
        case more
    }

    /// Which parts a reachable device's section shows.
    ///
    /// **The reminder comes first**, on either account, whenever the CLI says
    /// a certificate Graft copied there is still there (`certificatePushed`):
    /// the guest apps can read it, and Remove certificate works on either
    /// account.
    ///
    /// **⋯ is offered wherever there is a LiveContainer to clean**, on either
    /// account, because `--lc-clean` works on either and on every instance: a
    /// free Apple ID on a SideStore phone, the usual free setup, has it, and
    /// so does a phone with only LiveContainer2 or the bare upstream id.
    ///
    /// **Set up is offered everywhere but a paid account's AltStore phone**,
    /// where `--lc-install` refuses to install, LiveContainer or not. A free
    /// Apple ID's sheet installs nothing: it is SideStore's steps.
    nonisolated static func blocks(for status: LCStatusRecord, account: AccountMode?) -> [Block] {
        var blocks: [Block] = status.certificatePushed ? [.certificateReminder] : []
        if status.managedBy == .altstore {
            blocks.append(.altStoreNotice)
            if account.isFree { blocks.append(.setUp) }
        } else {
            if account.isFree { blocks.append(.freeNotes) }
            blocks.append(.setUp)
        }
        if !moreItems(for: status).isEmpty { blocks.append(.more) }
        return blocks
    }

    /// ⋯'s items: Remove certificate and IPAs… wherever there is a
    /// LiveContainer to clean.
    nonisolated static func moreItems(for status: LCStatusRecord) -> [MoreItem] {
        status.instances.isEmpty ? [] : [.removeCertificateAndIPAs]
    }

    @ViewBuilder
    private func instanceList(_ status: LCStatusRecord) -> some View {
        let wildcardSaid = Self.wildcardLine(button: Self.setUpButton(for: status, account: account))
        if status.instances.isEmpty {
            dim(Self.notInstalledLine)
                .help(Self.whatItDoes)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(Self.instanceLines(status.instances, latest: status.latest).enumerated()), id: \.offset) { _, line in
                    VStack(alignment: .leading, spacing: 1) {
                        if line.dim {
                            dim(line.text)
                        } else {
                            let wildcard = line.instance?.wildcardSigned ?? false
                            Text(line.text)
                                .font(AppFont.monoSmall)
                                .foregroundStyle(wildcard ? Palette.warn : Palette.text)
                                .lineLimit(1)
                                // Where builds go, once one can: a copy
                                // that isn't signed for any app.
                                .help(wildcard ? wildcardSaid : Self.readyLine(name: device.name))
                            if wildcard {
                                Text(wildcardSaid)
                                    .font(AppFont.monoSmall)
                                    .foregroundStyle(Palette.warn)
                                    .lineLimit(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
    }

    private func altStoreNotice(_ status: LCStatusRecord) -> some View {
        let source = status.sources[status.latest?.channel ?? "nightly"]
            ?? status.sources["nightly"] ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Symbols.advisory.image(size: 11).foregroundStyle(Palette.accent)
                // `managed_by: altstore` is AltStore *or* SideStore on the
                // device (`lc_manage.altstore_present`), so both are named,
                // and it says so with LiveContainer installed or not: the
                // Set Up sheet's meaning (`SetUpLiveContainerSheet.altStoreNote`).
                Text("SideStore or AltStore is on this device: install or update LiveContainer with it.")
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.text)
            }
            Text("Add this source there, then install or update LiveContainer from it:")
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.textDim)
            HStack(spacing: Metrics.controlGap) {
                Text(source)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.text)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(source, forType: .string)
                }
                .controlSize(.small)
                .fixedSize()
                // "Copy" alone doesn't say what it copies.
                .help(Self.copySourceLabel)
                .accessibilityLabel(Self.copySourceLabel)
            }
        }
    }

    /// While a certificate Graft copied to the device is still there: the
    /// sheet was closed before "Certificate imported", or it came from
    /// Terminal. Remove certificate is the tick's path,
    /// `--lc-clean --cert-only`.
    private var certificateReminder: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Symbols.attention.image(size: 11)
                .foregroundStyle(Palette.warn)
                .accessibilityHidden(true)
            Text(Self.reminder(name: device.name))
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.warn)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Button(Self.removeCertificateLabel) { store.startRemoveCert(udid: device.udid) }
                .controlSize(.small)
                .fixedSize()
                .disabled(store.isBusy)
                .help("Remove the certificate from \(device.name)")
            Spacer(minLength: 0)
        }
    }

    /// Regular size: the way to install, update or set up LiveContainer is
    /// the card's main action.
    @ViewBuilder
    private func setUpControl(_ kind: SetUpButton) -> some View {
        let button = Button(kind.label) { onSetUp(kind) }
            .fixedSize()
            .help(Self.setUpHelp(account: account, name: device.name, kind: kind,
                                 wildcard: status.map(Self.wildcardNames) ?? []))
        if kind.filled {
            button.buttonStyle(Self.filledStyle)
        } else {
            button
        }
    }

    /// The LiveContainer button's tooltip, by account and by `kind`: a free
    /// Apple ID's sheet installs nothing, and Update's has its own sentence
    /// (`updateHelp`). Update over a wildcard-signed copy, which can't be
    /// updated in place, says what the install notes say of it
    /// (`wildcardNote`): `wildcard` names such copies.
    nonisolated static func setUpHelp(account: AccountMode?, name: String, kind: SetUpButton = .setUp,
                                      wildcard: [String] = []) -> String {
        if account.isFree { return "SideStore or iloader, and the steps on \(name)" }
        if kind == .update, !wildcard.isEmpty { return wildcardNote(wildcard) }
        if kind == .update { return updateHelp(name: name) }
        return "Install LiveContainer on \(name) and copy its certificate there, then the steps on the device"
    }

    /// Update LiveContainer…'s tooltip: what its sheet's run does on a
    /// device with a copy (`--lc-install`, then `--lc-push-cert`). It
    /// downloads the latest release and installs it over that copy, an
    /// update that keeps the copy's Documents, and so its apps, then copies
    /// the certificate there.
    nonisolated static func updateHelp(name: String) -> String {
        "Install the latest LiveContainer over the copy on \(name), which keeps its apps, and copy its "
            + "certificate there, then the steps on the device"
    }

    private func moreMenu(_ status: LCStatusRecord) -> some View {
        Menu {
            ForEach(Self.moreItems(for: status), id: \.self) { item in
                switch item {
                case .removeCertificateAndIPAs:
                    Button(item.label) { confirmingRemove = true }
                        .disabled(store.isBusy)
                }
            }
        } label: {
            // A Label, not the glyph with `.accessibilityLabel`: a Menu's
            // name comes from its label (`BuildsView`).
            Label { Text(Self.moreLabel) } icon: { Symbols.rowMenu.image }
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Self.moreLabel)
    }

    /// What installing will and will not do to the copies already there —
    /// said before the button is pressed, because neither caveat is
    /// recoverable afterward. The Set Up sheet shows these.
    ///
    /// An in-place upgrade keeps LiveContainer's data, guest apps included.
    /// But a copy installed elsewhere (by hand, by a script) signed its guest
    /// apps under that installer's certificate, and they need re-signing
    /// under Graft's afterward. And a wildcard-signed copy — the zsign one —
    /// cannot be upgraded in place at all (iOS refuses a changed
    /// application-identifier), so it has to be deleted first, and its data
    /// goes with it. That line names only the instances it applies to.
    nonisolated static func installNotes(for status: LCStatusRecord) -> [String] {
        var notes: [String] = []
        if status.managedBy == .unknown, !status.instances.isEmpty {
            notes.append(
                "Installed outside Graft. Installing upgrades it in place and "
                + "keeps its data, but apps signed under another certificate need "
                + "re-signing afterward (in LiveContainer: the app › Force Sign, or "
                + "renew the certificate)."
            )
        }
        let wildcard = wildcardNames(status)
        if !wildcard.isEmpty { notes.append(wildcardNote(wildcard)) }
        return notes
    }

    /// The copies on the device signed with a wildcard profile, by name.
    nonisolated static func wildcardNames(_ status: LCStatusRecord) -> [String] {
        status.instances.filter(\.wildcardSigned).map(\.displayName)
    }

    /// What can't be updated in place, and what to do first: the install
    /// notes' line for wildcard-signed copies, and Update's tooltip there.
    nonisolated static func wildcardNote(_ names: [String]) -> String {
        "\(names.joined(separator: ", ")) can't be updated in place because of how it was "
            + "signed. Delete it on the device first (this erases its data), then install."
    }

    /// Who manages LiveContainer on this device and where to update it, on a
    /// free Apple ID. AltStore-managed devices are not asked: they get
    /// `altStoreNotice`, on either account.
    nonisolated static func freeAccountNotes(for status: LCStatusRecord) -> [String] {
        guard !status.instances.isEmpty else {
            return ["Install LiveContainer with SideStore or iloader, using your free "
                    + "Apple ID, then click Refresh."]
        }
        switch status.managedBy {
        case .graft:
            return ["Installed with a paid account, which Graft needs to update it. "
                    + "Alternatively, reinstall it with SideStore or iloader."]
        case .unknown, .altstore:
            return ["Installed by another tool. Update it with that tool."]
        }
    }

    /// What a clean did, one line per LiveContainer instance it reported on.
    ///
    /// A single record — the primary alone, which is every `--cert-only` run
    /// and every device with one instance — keeps one sentence. With more
    /// than one, each line leads with the instance (its own name from the
    /// status when listed, its bundle ID otherwise), because "Removed
    /// example.ipa" twice says nothing about where.
    static func cleanedLines(
        _ records: [LCCleanedRecord], instances: [LCInstanceRecord]
    ) -> [String] {
        if records.count == 1, let only = records.first {
            return [only.removed.isEmpty
                    ? "✓ Nothing to remove"
                    : "✓ Removed \(only.removed.joined(separator: ", "))"]
        }
        return records.map { record in
            let name = instances.first { $0.bundleId == record.bundleId }?.displayName
                ?? record.bundleId
            return record.removed.isEmpty
                ? "✓ \(name): nothing to remove"
                : "✓ \(name): removed \(record.removed.joined(separator: ", "))"
        }
    }

    private func dim(_ text: String) -> some View {
        Text(text)
            .font(AppFont.monoSmall)
            .foregroundStyle(Palette.textDim)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
    }
}
