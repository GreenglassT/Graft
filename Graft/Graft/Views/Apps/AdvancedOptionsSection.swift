import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Edit App's Modifications and Export options groups (D§6.4): the changes
/// Graft makes to the app on every build, App Store updates included, and
/// what Export IPA… adds. Nothing is folded away. A control the delivery in
/// the picker doesn't use, or an Apple TV app can't, is locked with a short
/// tag beside it and the reason as its tooltip; the value stays in
/// config.yaml.
struct AdvancedOptionsSection: View {
    @Binding var draft: AppOptionsDraft
    let app: AppRecord
    /// Where Edit App shows `FixBeforeLine`: the key row or key list whose
    /// problem Save waits on, or nil.
    var blockedAt: AppOptionsDraft.ProblemPlace? = nil

    private var delivery: DeliveryMode { draft.edited.delivery }

    /// Why Minimum iOS can't be changed, or nil: LiveContainer doesn't check it.
    static func minimumIOSLock(_ delivery: DeliveryMode) -> String? {
        AdvancedOptions.applies(.minimumIOS, to: delivery) ? nil : AdvancedOptions.minimumIOSLock
    }

    /// Why Show its Documents in Files can't be changed, or nil.
    static func documentsLock(_ delivery: DeliveryMode) -> String? {
        AdvancedOptions.applies(.enableDocuments, to: delivery) ? nil : AdvancedOptions.documentsLock
    }

    /// Why Remove the Apple Watch app is locked on, or nil: a new bundle ID
    /// always removes it.
    static func watchLock(keepBundleId: Bool) -> String? {
        keepBundleId ? nil : AdvancedOptions.removeWatchLock
    }

    /// Why a field an Apple TV app can't use is locked (2.6), or nil for an
    /// iPhone and iPad app: the icon, the Apple Watch app, Files and
    /// supported devices. The CLI refuses them too (`app_options.TVOS_LOCKED`,
    /// `--describe`'s `tvos_locked_fields`).
    static func tvosLock(_ platform: AppPlatform) -> String? {
        platform == .tvos ? tvosReason : nil
    }

    static let tvosReason = "Not for Apple TV apps"

    /// Why Fakesign (for TrollStore) is locked off for an Apple TV app, or
    /// nil (2.6 hands-on P2): TrollStore installs iPhone and iPad apps only.
    /// The CLI leaves it out of an Apple TV app's export and refuses it
    /// (`app_options.TVOS_LOCKED`).
    static func fakesignLock(_ platform: AppPlatform) -> String? {
        platform == .tvos ? fakesignTVOSReason : nil
    }

    static let fakesignTVOSReason = "TrollStore is for iPhone and iPad; it doesn't install Apple TV apps."

    /// Each control's lock for an app of `platform`: what the view reads, so
    /// a test can ask each one (2.6).
    static func iconLock(_ platform: AppPlatform) -> String? { tvosLock(platform) }
    static func documentsLock(_ delivery: DeliveryMode, platform: AppPlatform) -> String? {
        tvosLock(platform) ?? documentsLock(delivery)
    }
    static func watchLock(keepBundleId: Bool, platform: AppPlatform) -> String? {
        tvosLock(platform) ?? watchLock(keepBundleId: keepBundleId)
    }
    /// Strip supported devices' lock: UISupportedDevices is an iOS key (2.6).
    static func stripSupportedDevicesLock(_ platform: AppPlatform) -> String? { tvosLock(platform) }

    /// The tag beside a locked control (D§6.4): each lock's short form. The
    /// lock itself is the control's tooltip.
    static func tag(forLock lock: String?) -> String? {
        lock.flatMap { tags[$0] }
    }

    private static let tags: [String: String] = [
        AdvancedOptions.minimumIOSLock: AdvancedOptions.noEffectInLiveContainer,
        AdvancedOptions.documentsLock: AdvancedOptions.documentsTag,
        AdvancedOptions.removeWatchLock: AdvancedOptions.removeWatchTag,
        tvosReason: tvosReason,
    ]

    private var tvosLock: String? { Self.tvosLock(app.platform) }
    private var fakesignLock: String? { Self.fakesignLock(app.platform) }
    private var documentsLock: String? { Self.documentsLock(delivery, platform: app.platform) }
    private var watchLock: String? {
        Self.watchLock(keepBundleId: draft.edited.keepBundleId, platform: app.platform)
    }
    private var stripSupportedDevicesLock: String? { Self.stripSupportedDevicesLock(app.platform) }

    var body: some View {
        Section(AdvancedOptions.modificationsHeader) {
            // Only for a CLI that reports the advanced options: an older one
            // has no flags to send for them (`reportsLCPin`'s rule).
            if app.reportsAdvancedOptions {
                // Locked on while Keep bundle ID is off: a new bundle ID
                // always removes it. Locked off for an Apple TV app. The
                // value stays in config.yaml.
                Toggle(isOn: watchLock == nil ? $draft.edited.removeWatchApp : .constant(tvosLock == nil)) {
                    optionLabel(AdvancedOptions.removeWatchLabel, lock: watchLock)
                }
                .controlFill()
                .accessibilityLabel(AdvancedOptions.removeWatchLabel)
                .paidOnly(watchLock)
                // Off for an Apple TV app, as Remove the Apple Watch app
                // is: it never applies there (an app adopted as tvOS keeps
                // its iPhone options). LiveContainer's lock shows the saved
                // value, which applies again on Sideload.
                Toggle(isOn: tvosLock == nil ? $draft.edited.enableDocuments : .constant(false)) {
                    optionLabel(AdvancedOptions.documentsLabel, lock: documentsLock)
                }
                .controlFill()
                .accessibilityLabel(AdvancedOptions.documentsLabel)
                .help(documentsLock ?? AdvancedOptions.documentsHelp)
                .disabled(documentsLock != nil)
                Toggle(AdvancedOptions.thinLabel, isOn: $draft.edited.thin)
                    .controlFill()
                    .accessibilityLabel(AdvancedOptions.thinLabel)
                    .help(AdvancedOptions.thinHelp)
            }
            Toggle(AdvancedOptions.stripExtensionsLabel, isOn: $draft.edited.stripExtensions)
                .controlFill()
                .accessibilityLabel(AdvancedOptions.stripExtensionsLabel)
                .help(AdvancedOptions.stripExtensionsHelp)
            // UISupportedDevices is an iOS key (2.6), so an Apple TV app's
            // is locked off with its tag, whatever config.yaml says (2.6
            // hands-on F4). The value stays in config.yaml.
            Toggle(isOn: stripSupportedDevicesLock == nil
                   ? $draft.edited.stripSupportedDevices : .constant(false)) {
                optionLabel(AdvancedOptions.stripSupportedDevicesLabel, lock: stripSupportedDevicesLock)
            }
            .controlFill()
            .accessibilityLabel(AdvancedOptions.stripSupportedDevicesLabel)
            .help(stripSupportedDevicesLock ?? AdvancedOptions.stripSupportedDevicesHelp)
            .disabled(stripSupportedDevicesLock != nil)
            Stepper(AdvancedOptions.compressionLabel(draft.edited.compressionLevel),
                    value: $draft.edited.compressionLevel, in: 0...9)
                .controlFill()
                .help(AdvancedOptions.compressionHelp)
            if app.reportsAdvancedOptions {
                PlistKeyListEditor(title: AdvancedOptions.infoPlistLabel, help: AdvancedOptions.infoPlistHelp,
                                   note: AdvancedOptions.infoPlistWarning, list: $draft.edited.infoPlist,
                                   refusing: true, delivery: delivery, addLabel: AdvancedOptions.addKey,
                                   keyList: .infoPlist, blockedAt: blockedAt)
            }
        }
        if app.reportsAdvancedOptions {
            Section {
                // Locked off for an Apple TV app, with its reason; the value
                // stays in config.yaml, and the CLI leaves it out of the
                // export (2.6 hands-on P2).
                Toggle(isOn: fakesignLock == nil ? $draft.edited.exportFakesign : .constant(false)) {
                    Text(AdvancedOptions.fakesignLabel)
                    if let fakesignLock { noteText(fakesignLock) }
                }
                .controlFill()
                .accessibilityLabel(AdvancedOptions.fakesignLabel)
                .paidOnly(fakesignLock)
                PlistKeyListEditor(title: AdvancedOptions.entitlementsLabel, help: nil,
                                   list: $draft.edited.exportEntitlements, refusing: false, delivery: delivery,
                                   addLabel: AdvancedOptions.addEntitlement,
                                   keyList: .exportEntitlements, blockedAt: blockedAt)
                if delivery == .sideload { noteText(AdvancedOptions.sideloadEntitlements) }
            } header: {
                Text(AdvancedOptions.exportHeader)
                    .help(AdvancedOptions.exportHelp)
            }
        }
    }

    /// A row's label, with its lock's tag under it when it has one.
    private func optionLabel(_ title: String, lock: String?) -> some View {
        OptionLabel(title: title, tag: Self.tag(forLock: lock))
    }

    private func noteText(_ text: String) -> some View {
        Text(text)
            .font(AppFont.monoSmall)
            .foregroundStyle(Palette.textDim)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A row's label in Edit App, with a short tag under it when the row has
/// one (D§6.4). Under rather than beside: the sheet is 460 points wide, and
/// beside a text field the label and its tag had no room.
struct OptionLabel: View {
    let title: String
    let tag: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            // On one line: a chip that wraps reads as two words.
            if let tag { TagChip(label: tag).fixedSize() }
        }
    }
}

/// Edit App's General group's option rows (D§6.4): Icon, Version number and
/// Minimum iOS, below Name. For a CLI that reports the advanced options.
struct GeneralOptionRows: View {
    @Binding var draft: AppOptionsDraft
    let app: AppRecord
    /// The staged IPA's version, for Version number's placeholder; nil when
    /// none is staged.
    let stagedVersion: String?
    /// The app's own icon (`ArtworkStore`), shown while none is chosen.
    let appIcon: NSImage?
    /// Where Edit App shows `FixBeforeLine`: Version number or Minimum iOS,
    /// when its problem is the one Save waits on, or nil.
    var blockedAt: AppOptionsDraft.ProblemPlace? = nil
    @State private var choosingIcon = false
    @State private var preview = IconPreviewCache()

    private var delivery: DeliveryMode { draft.edited.delivery }
    private var iconLock: String? { AdvancedOptionsSection.iconLock(app.platform) }
    private var minimumIOSLock: String? { AdvancedOptionsSection.minimumIOSLock(delivery) }

    var body: some View {
        iconRow
            .fileImporter(isPresented: $choosingIcon, allowedContentTypes: [.png, .jpeg],
                          allowsMultipleSelection: false) { result in
                guard case let .success(urls) = result, let url = urls.first else { return }
                draft.edited.icon = .file(url)
            }
        let badVersion = !draft.edited.appVersion.isEmpty && !AdvancedOptions.isVersion(draft.edited.appVersion)
        TextField(text: $draft.edited.appVersion,
                  prompt: Text(AdvancedOptions.versionPlaceholder(staged: stagedVersion))) {
            Text(AdvancedOptions.versionLabel)
        }
        .accessibilityLabel(AdvancedOptions.versionLabel)
        .help(AdvancedOptions.versionHelp)
        // The version's rule on a row of its own under the field, across
        // the form's width: the label column beside a field is too narrow
        // for it.
        if badVersion {
            VStack(alignment: .leading, spacing: 4) {
                warningText(AdvancedOptions.versionProblem)
                if blockedAt == .version { FixBeforeLine() }
            }
        }
        minimumRow
    }

    /// Minimum iOS: tagged and locked in LiveContainer, which doesn't check
    /// it; on Sideload, the crash warning (D§11), or the problem Save waits on.
    private var minimumRow: some View {
        let label = AdvancedOptions.minimumOSLabel(app.platform)
        let bad = !draft.edited.minimumIOS.isEmpty && !AdvancedOptions.isMinimumIOS(draft.edited.minimumIOS)
        return TextField(text: $draft.edited.minimumIOS, prompt: Text(AdvancedOptions.minimumOSPlaceholder)) {
            OptionLabel(title: label, tag: AdvancedOptionsSection.tag(forLock: minimumIOSLock))
            if minimumIOSLock == nil {
                warningText(bad ? AdvancedOptions.minimumIOSProblem : AdvancedOptions.minimumOSWarning(app.platform))
                if bad, blockedAt == .minimumIOS { FixBeforeLine() }
            }
        }
        .accessibilityLabel(label)
        .help(minimumIOSLock ?? AdvancedOptions.minimumOSHelp(app.platform))
        .disabled(minimumIOSLock != nil)
    }

    /// Whether the icon row offers Remove: a chosen image, or Graft's copy
    /// in config that isn't being removed.
    static func offersRemoveIcon(_ choice: AppOptionsDraft.IconChoice, saved: String?) -> Bool {
        switch choice {
        case .file: return true
        case .remove: return false
        case .keep: return saved != nil
        }
    }

    private var iconImage: NSImage? {
        switch draft.edited.icon {
        case let .file(url): return preview.image(at: url)
        case .remove: return appIcon
        case .keep: return app.icon.flatMap { preview.image(at: URL(fileURLWithPath: $0)) } ?? appIcon
        }
    }

    /// An Apple TV icon is a layered image stack, which Edit App doesn't
    /// make (2.6): Choose… is locked, with the tag.
    private var iconRow: some View {
        LabeledContent {
            HStack(spacing: 10) {
                AppIcon(displayName: app.shownName, size: 32, image: iconImage)
                    .accessibilityHidden(true)
                Button(AdvancedOptions.chooseIcon) { choosingIcon = true }
                    .paidOnly(iconLock)
                if Self.offersRemoveIcon(draft.edited.icon, saved: app.icon) {
                    // Back to config's own when there was none, so nothing is sent.
                    Button(AdvancedOptions.removeIcon) { draft.edited.icon = app.icon == nil ? .keep : .remove }
                }
            }
        } label: {
            OptionLabel(title: AdvancedOptions.iconLabel, tag: AdvancedOptionsSection.tag(forLock: iconLock))
                .help(iconLock ?? AdvancedOptions.iconHelp)
        }
    }

    /// A warning or a problem under a row's label.
    private func warningText(_ text: String) -> some View {
        Text(text)
            .font(AppFont.monoSmall)
            .foregroundStyle(Palette.warn)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The icon preview's image, read once per file (the release review's
/// finding 10): the rows' body runs on every keystroke in the sheet, and a
/// chosen file can be 20 MB and 4096 px.
final class IconPreviewCache {
    private let load: (URL) -> NSImage?
    private var url: URL?
    private var image: NSImage?

    init(load: @escaping (URL) -> NSImage? = { NSImage(contentsOf: $0) }) {
        self.load = load
    }

    func image(at url: URL) -> NSImage? {
        if url != self.url {
            self.url = url
            image = load(url)
        }
        return image
    }
}
