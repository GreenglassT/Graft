import Foundation

/// Which kind of Apple account config.yaml is set up for: the CLI's
/// `Config.account`, carried by `--list`'s `account` event.
///
/// **Free** is a config with no `signing:` section. Graft then signs nothing:
/// it builds unsigned IPAs and pushes them into a LiveContainer that SideStore,
/// AltStore, iloader or Impactor installed with the user's free Apple ID, and
/// LiveContainer signs each one when it is imported. Everything that signs is
/// refused by the CLI (`PaidAccountRequiredError`), and this app disables it
/// with the reason in `PaidOnly` rather than offering a button that fails.
///
/// **Paid** is everything, as before.
///
/// Read as `AccountMode?` everywhere, and nil means *not known*: before the
/// first `--list` has landed, or a CLI too old to say. Nil disables nothing.
/// Guessing free would gray out a paid user's controls on a stale CLI, and
/// guessing paid costs at most a refusal the CLI words itself, which every
/// banner already shows.
enum AccountMode: String, Decodable, Hashable {
    case free
    case paid

    /// Settings › Account and signing's Account row (D§6.3).
    var summary: String {
        switch self {
        case .free: return "Free Apple ID"
        case .paid: return "Paid Apple Developer account"
        }
    }

    /// The line under it, on a free Apple ID: what signs the apps. The way to
    /// a paid account is the row's button (`changeLabel`).
    var detail: String? {
        switch self {
        case .free: return "iPhone and iPad apps run in LiveContainer, which signs each one as you import it. "
            + "Apple TV apps sign through your own Xcode."
        case .paid: return nil
        }
    }

    /// Settings › Account's button: the way to the other account.
    var changeLabel: String {
        switch self {
        case .free: return "Add a paid account…"
        case .paid: return "Switch to a free Apple ID…"
        }
    }

    /// Settings › Account on a paid account: the yearly renewal, in the app.
    static let replaceLabel = "Replace certificate and profile…"
    /// Why the account can't change now: a build signs with it, and a change
    /// halfway through its run would sign with half the old and half the new.
    static let waitForBuild = "Wait for the build to finish."

    static let switchToFreeTitle = "Switch to a free Apple ID?"
    static let switchToFreeMessage = "Graft removes the signing section from config.yaml and "
        + "keeps your apps, repos and settings. Your certificate and profile stay in the "
        + "config folder, and the certificate's password stays in your login keychain; "
        + "remove them yourself if you're done with them. Apps set to Sideload stay set, "
        + "and won't build until you switch them to LiveContainer."
}

/// The one-line reasons a paid-only control is disabled on a free Apple ID.
///
/// One place, so the same refusal reads the same on every surface, and so a
/// test can hold a view to the sentence it shows. Each one says what is needed
/// and, where there is one, what to do instead.
enum PaidOnly {
    /// The delivery pickers: Add App and Edit.
    static let sideload = "Sideload needs a paid Apple Developer account. With a free "
        + "Apple ID, apps run in LiveContainer."

    /// A `delivery: sideload` app left in a free config: every build of it
    /// is refused. The tooltip of the app page's build buttons, so it names
    /// the button on that page's device line that switches it.
    static let sideloadApp = "This app is set to Sideload, which needs a paid Apple "
        + "Developer account. Switch to LiveContainer on the device line changes its delivery."

    /// `sideloadApp` in Builds, where a re-install of an archive of the app
    /// is refused: the switch is on the app's page.
    static let sideloadAppInBuilds = "This app is set to Sideload, which needs a paid Apple "
        + "Developer account. Switch it to LiveContainer on the app's page."

    /// `sideloadApp` for an Apple TV app, which is Sideload only: there's
    /// no switch to offer, since LiveContainer runs on iPhone and iPad.
    static let sideloadTVApp = "This Apple TV app installs by Sideload only, which needs a paid "
        + "Apple Developer account."

    /// The app page's reason for an app of `platform` (`sideloadApp`,
    /// `sideloadTVApp`).
    static func sideloadRefusal(_ platform: AppPlatform) -> String {
        platform == .tvos ? sideloadTVApp : sideloadApp
    }

    /// Builds' reason for an app of `platform` (`sideloadAppInBuilds`,
    /// `sideloadTVApp`).
    static func sideloadRefusalInBuilds(_ platform: AppPlatform) -> String {
        platform == .tvos ? sideloadTVApp : sideloadAppInBuilds
    }

    /// Settings: the .p12 password.
    static let p12Password = "A .p12 password is only used with a paid Apple Developer "
        + "account."

    /// Settings, on a free Apple ID (D§6.3): the one line under the account
    /// row for every paid-only row, which stay shown, grayed — the
    /// certificate, profile, Team ID, App Store Connect key and Apple TV —
    /// and the tooltip of each control there.
    static let settings = "Needs a paid Apple Developer account."

    /// The Edit sheet's "Create the provisioning profile automatically".
    static let autoProfile = "Making a provisioning profile needs a paid Apple Developer "
        + "account. With a free Apple ID, LiveContainer signs the app."

    /// `autoProfile` for an Apple TV app, which LiveContainer can't run: on
    /// a free Apple ID, the person's own Xcode makes its profile.
    static let autoProfileTV = "With a free Apple ID, Xcode makes an Apple TV app's profile."

    /// The Edit sheet's reason for an app of `platform` (`autoProfile`,
    /// `autoProfileTV`).
    static func autoProfile(_ platform: AppPlatform) -> String {
        platform == .tvos ? autoProfileTV : autoProfile
    }

    /// An Apple TV control on a free Apple ID before Xcode's setup is ready
    /// (spec §5.1): the Default Apple TV, Add App's tvOS IPA, and Build and
    /// Re-install of an Apple TV app. Beside it where there's room, the
    /// button to Settings › Apple TV (`SettingsRow.appleTV`).
    static let xcodeTVSetup = "Finish setting up Free Apple ID through Xcode in Settings › Apple TV."

    /// `xcodeTVSetup` for a gate judged for an Apple TV other than the
    /// default one (the app's pick, the TV a build went to): that TV's own
    /// page has the checklist that explains it, while Settings › Apple TV's
    /// is the default TV's.
    static func xcodeTVSetup(for tv: String) -> String {
        xcodeTVSetupFor + tv + ", on its page."
    }

    /// How `xcodeTVSetup(for:)` starts.
    private static let xcodeTVSetupFor = "Finish setting up Free Apple ID through Xcode for "

    /// Whether `reason` is either setup reason (`xcodeTVSetup`,
    /// `xcodeTVSetup(for:)`).
    static func isXcodeTVSetup(_ reason: String?) -> Bool {
        guard let reason else { return false }
        return reason == xcodeTVSetup || reason.hasPrefix(xcodeTVSetupFor)
    }

    /// The same control while the first check of Xcode's setup runs: it
    /// waits, in a neutral word, with nothing to do yet.
    static let xcodeTVChecking = "Checking Xcode…"

    /// Why an Apple TV control is locked, or nil. A paid account's (or one
    /// not known yet) is open. A free account's opens once Xcode's setup is
    /// ready, says `xcodeTVChecking` while the first check runs, and
    /// `xcodeTVSetup` once one says it isn't. `xcodeTV` nil: a view with no
    /// Xcode route (a test hosting it for something else), which gives
    /// `reason`, the paid-only one. `tv`: the name of the Apple TV the gate
    /// was judged for when it isn't the default one, whose page has its
    /// checklist (`xcodeTVSetup(for:)`).
    static func appleTV(_ account: AccountMode?, xcodeTV: XcodeTVReadiness?, otherwise reason: String,
                        tv: String? = nil) -> String? {
        guard let xcodeTV else { return account.isFree ? reason : nil }
        return appleTV(account, xcodeTV: xcodeTV, tv: tv)
    }

    /// `appleTV(_:xcodeTV:otherwise:tv:)` where the Xcode route is known to
    /// be there, which needs no paid-only reason to fall back on.
    static func appleTV(_ account: AccountMode?, xcodeTV: XcodeTVReadiness, tv: String? = nil) -> String? {
        guard account.isFree else { return nil }
        switch xcodeTV {
        case .ready: return nil
        case .checking: return xcodeTVChecking
        case .needsSetup: return tv.map { xcodeTVSetup(for: $0) } ?? xcodeTVSetup
        }
    }
}

extension Optional where Wrapped == AccountMode {
    /// A free Apple ID, known to be one. Nil is not free: see `AccountMode`.
    var isFree: Bool { self == .free }
}
