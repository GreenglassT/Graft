import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Edit App's Advanced section (spec §6): the options Graft applies to the
/// app on every build, App Store updates included. A disclosure group below
/// Compression level, open when any is set, so a saved change is never out
/// of sight. A control the delivery in the picker doesn't use is locked,
/// with its reason under it; the value stays in config.yaml.
struct AdvancedOptionsSection: View {
    @Binding var draft: AppOptionsDraft
    let app: AppRecord
    /// The staged IPA's version, for Version's placeholder; nil when none is staged.
    let stagedVersion: String?
    /// The app's own icon (`ArtworkStore`), shown while none is chosen.
    let appIcon: NSImage?
    @Binding var expanded: Bool
    @State private var choosingIcon = false
    @State private var preview = IconPreviewCache()

    private var delivery: DeliveryMode { draft.edited.delivery }

    /// Why Minimum iOS can't be changed, or nil: LiveContainer doesn't check it.
    static func minimumIOSLock(_ delivery: DeliveryMode) -> String? {
        AdvancedOptions.applies(.minimumIOS, to: delivery) ? nil : AdvancedOptions.minimumIOSLock
    }

    /// Why Show its Documents in Files can't be changed, or nil.
    static func documentsLock(_ delivery: DeliveryMode) -> String? {
        AdvancedOptions.applies(.enableDocuments, to: delivery) ? nil : AdvancedOptions.documentsLock
    }

    /// Why Remove the Apple Watch app is locked on, or nil: a new bundle id
    /// always removes it.
    static func watchLock(keepBundleId: Bool) -> String? {
        keepBundleId ? nil : AdvancedOptions.removeWatchLock
    }

    /// Why a field an Apple TV app can't use is locked (2.6), or nil for an
    /// iPhone and iPad app: the icon, the Apple Watch app and Files. The CLI
    /// refuses them too (`app_options.TVOS_LOCKED`, `--describe`'s
    /// `tvos_locked_fields`).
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

    private var tvosLock: String? { Self.iconLock(app.platform) }
    private var fakesignLock: String? { Self.fakesignLock(app.platform) }
    private var minimumIOSLock: String? { Self.minimumIOSLock(delivery) }
    private var documentsLock: String? { Self.documentsLock(delivery, platform: app.platform) }
    private var watchLock: String? {
        Self.watchLock(keepBundleId: draft.edited.keepBundleId, platform: app.platform)
    }

    var body: some View {
        DisclosureGroup(AdvancedOptions.sectionTitle, isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                labeled {
                    TextField(AdvancedOptions.versionLabel, text: $draft.edited.appVersion,
                              prompt: Text(AdvancedOptions.versionPlaceholder(staged: stagedVersion)))
                        .accessibilityLabel(AdvancedOptions.versionLabel)
                } note: {
                    let bad = !draft.edited.appVersion.isEmpty && !AdvancedOptions.isVersion(draft.edited.appVersion)
                    noteText(bad ? AdvancedOptions.versionProblem : AdvancedOptions.versionHelp, warn: bad)
                }
                labeled {
                    TextField(AdvancedOptions.minimumOSLabel(app.platform), text: $draft.edited.minimumIOS)
                        .accessibilityLabel(AdvancedOptions.minimumOSLabel(app.platform))
                        .paidOnly(minimumIOSLock)
                } note: {
                    let bad = !draft.edited.minimumIOS.isEmpty
                        && !AdvancedOptions.isMinimumIOS(draft.edited.minimumIOS)
                    if let minimumIOSLock {
                        noteText(minimumIOSLock)
                    } else {
                        noteText(bad ? AdvancedOptions.minimumIOSProblem : AdvancedOptions.minimumOSHelp(app.platform),
                                 warn: bad)
                    }
                }
                iconRow
                labeled {
                    Toggle(AdvancedOptions.removeWatchLabel,
                           isOn: watchLock == nil ? $draft.edited.removeWatchApp
                                 : .constant(tvosLock == nil))
                        .accessibilityLabel(AdvancedOptions.removeWatchLabel)
                        .paidOnly(watchLock)
                } note: {
                    if let watchLock { noteText(watchLock) }
                }
                labeled {
                    // Off for an Apple TV app, as Remove the Apple Watch app
                    // is: it never applies there (an app adopted as tvOS
                    // keeps its iPhone options). LiveContainer's lock shows
                    // the saved value, which applies again on Sideload.
                    Toggle(AdvancedOptions.documentsLabel,
                           isOn: tvosLock == nil ? $draft.edited.enableDocuments : .constant(false))
                        .accessibilityLabel(AdvancedOptions.documentsLabel)
                        .paidOnly(documentsLock)
                } note: {
                    noteText(documentsLock ?? AdvancedOptions.documentsHelp)
                }
                labeled {
                    Toggle(AdvancedOptions.thinLabel, isOn: $draft.edited.thin)
                        .accessibilityLabel(AdvancedOptions.thinLabel)
                } note: {
                    noteText(AdvancedOptions.thinHelp)
                }
                PlistKeyListEditor(title: AdvancedOptions.infoPlistLabel, help: AdvancedOptions.infoPlistHelp,
                                   list: $draft.edited.infoPlist, refusing: true, delivery: delivery,
                                   addLabel: AdvancedOptions.addKey)
                exportGroup
                if delivery == .sideload { noteText(AdvancedOptions.sideloadEntitlements) }
            }
            .padding(.top, 6)
        }
        .fileImporter(isPresented: $choosingIcon, allowedContentTypes: [.png, .jpeg],
                      allowsMultipleSelection: false) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            draft.edited.icon = .file(url)
        }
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

    private var iconRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Text(AdvancedOptions.iconLabel)
                Spacer()
                AppIcon(name: app.shownName, size: 32, image: iconImage)
                    .accessibilityHidden(true)
                Button(AdvancedOptions.chooseIcon) { choosingIcon = true }
                    .disabled(tvosLock != nil)
                if Self.offersRemoveIcon(draft.edited.icon, saved: app.icon) {
                    // Back to config's own when there was none, so nothing is sent.
                    Button(AdvancedOptions.removeIcon) { draft.edited.icon = app.icon == nil ? .keep : .remove }
                }
            }
            // An Apple TV icon is a layered image stack, which Edit App doesn't make (2.6).
            noteText(tvosLock ?? AdvancedOptions.iconHelp)
        }
    }

    private var exportGroup: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AdvancedOptions.exportHeader).font(AppFont.bodyMedium)
            noteText(AdvancedOptions.exportNote)
            labeled {
                // Locked off for an Apple TV app, with its reason; the value
                // stays in config.yaml, and the CLI leaves it out of the
                // export (2.6 hands-on P2).
                Toggle(AdvancedOptions.fakesignLabel,
                       isOn: fakesignLock == nil ? $draft.edited.exportFakesign : .constant(false))
                    .accessibilityLabel(AdvancedOptions.fakesignLabel)
                    .paidOnly(fakesignLock)
            } note: {
                if let fakesignLock { noteText(fakesignLock) }
            }
            PlistKeyListEditor(title: AdvancedOptions.entitlementsLabel, help: nil,
                               list: $draft.edited.exportEntitlements, refusing: false, delivery: delivery,
                               addLabel: AdvancedOptions.addEntitlement)
        }
    }

    private func labeled<Control: View, Note: View>(
        @ViewBuilder _ control: () -> Control, @ViewBuilder note: () -> Note
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) { control(); note() }
    }

    private func noteText(_ text: String, warn: Bool = false) -> some View {
        Text(text)
            .font(AppFont.monoSmall)
            .foregroundStyle(warn ? Palette.warn : Palette.textDim)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The icon preview's image, read once per file (the release review's
/// finding 10): the section's body runs on every keystroke in the sheet, and a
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
