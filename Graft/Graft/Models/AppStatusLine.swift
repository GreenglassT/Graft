import Foundation

/// The one line that says where an app stands: delivered, building, built or
/// failed. Pure text, so every page words it the same way.
enum AppStatusLine {
    enum Moment: Equatable {
        case idle(DeliveryKind?, deliveredAt: Date?)
        /// Up to date with the last delivery, which something has overtaken
        /// since: an update is available, or the device the page builds for
        /// hasn't the LiveContainer a delivery goes into. Never "Up to
        /// date": the line says when it was delivered, and the update line
        /// or the device line says the rest.
        case overtaken(deliveredAt: Date?)
        case building(stage: String)
        case builtLiveContainer(app: String, device: String)
        case builtSideload(device: String)
        case failed(at: Date?)
    }

    static func text(_ moment: Moment, now: Date) -> String {
        switch moment {
        case let .idle(kind, deliveredAt):
            // No state at all is no answer: Status unknown, as the device
            // page says it (`DeviceAppsSection.statusLine`), never "Not delivered".
            let label = (kind ?? .unknown).statusLabel
            guard let deliveredAt, kind == .current || kind == .stale else { return label }
            return "\(label) · delivered \(DateHelpers.relativeToNow(deliveredAt, now: now))"
        case let .overtaken(deliveredAt):
            return delivered(at: deliveredAt, now: now)
        case let .building(stage):
            return "\(stage)…"
        case let .builtLiveContainer(app, device):
            return "Delivered to LiveContainer on \(device). Import \(app) in LiveContainer to finish."
        case let .builtSideload(device):
            return "Delivered to \(device)"
        case let .failed(at):
            guard let at else { return "Build failed" }
            return "Build failed \(DateHelpers.relativeToNow(at, now: now))"
        }
    }

    /// A delivery an update has overtaken, said without "Up to date":
    /// "Delivered 3d ago", or "Delivered" when the record has no date. The
    /// app page's line (`overtaken`) and the device page's row
    /// (`DeviceAppsSection.statusLine`) say it alike.
    static func delivered(at date: Date?, now: Date) -> String {
        guard let date else { return "Delivered" }
        return "Delivered \(DateHelpers.relativeToNow(date, now: now))"
    }

    /// Why Build & Install waits, which the line says in place of the
    /// status while it does (D§6.1's table): the button's tooltip, shorter.
    /// The tooltip keeps its whole sentence.
    ///
    /// Only the waits nothing else beside the button says. The device line
    /// on the button's row already says its own (no device, a chosen device
    /// that isn't connected, no LiveContainer, a Sideload app on a free
    /// Apple ID), and for those the line keeps the status.
    enum Wait: Equatable {
        /// This app is open with JIT (`JITStore.buildWait`), named as the
        /// sidebar names it.
        case openWithJIT(app: String)
        /// Another app builds (`ConfigStore.Busy.building`).
        case building(app: String)
        /// An update of other apps runs (`ConfigStore.Busy.updating`).
        case updating
        /// An Apple TV app's re-sign runs (`ConfigStore.Busy.resigning`), named
        /// as the sidebar names it.
        case resigning(app: String)
        /// An Apple TV app's Reinstall… runs (`ConfigStore.Busy.reinstalling`),
        /// named as the sidebar names it.
        case reinstalling(app: String)
        /// A get, a claim or a drop is writing this app's IPA
        /// (`AppStoreStore.isBusy`).
        case addingIPA
        /// The cache has said there's no IPA (`AppDetailView.missingIPA`).
        /// `use`: the App Store row's button the line names, by its label
        /// (Get latest from App Store, Get (free)), or nil for none.
        case noIPA(use: String?)
    }

    static func text(_ wait: Wait) -> String {
        switch wait {
        case let .openWithJIT(app):
            return "Open with JIT is running: stop it first; an install would close \(app)."
        case let .building(app):
            return "\(app) is building: wait for it to finish."
        case .updating:
            return "An update is running: wait for it to finish."
        case let .resigning(app):
            return "Re-signing \(app): wait for it to finish."
        case let .reinstalling(app):
            return "Reinstalling \(app): wait for it to finish."
        case .addingIPA:
            return "An IPA is being added: wait for it to finish."
        case let .noIPA(use):
            guard let use else { return "Needs an IPA: drop one below." }
            return "Needs an IPA: drop one below or use \(use)."
        }
    }

    /// The wait the line says for `app`, or nil, from what disables Build &
    /// Install. In its tooltip's order (`AppDetailView.buildButtonHelp`):
    /// Open with JIT, then another app's build, then an update, then a
    /// re-sign, then a Reinstall… (`ConfigStore.busy`'s order). Then an IPA being added before a missing one, since the IPA
    /// on its way answers
    /// the missing one.
    ///
    /// Nil while `app` itself builds or updates: the line already says so.
    /// `building` is the app that builds and its shown name; `updating` the
    /// apps an update covers, `resigning` the shown name of the app a re-sign
    /// holds the slot for, `reinstalling` the same for a Reinstall….
    static func wait(
        app: String, appName: String,
        building: (app: String, name: String)?, updating: [String]?,
        resigning: String? = nil, reinstalling: String? = nil,
        openWithJIT: Bool, addingIPA: Bool, missingIPA: Bool, use: String?
    ) -> Wait? {
        if building?.app == app || updating?.contains(app) == true { return nil }
        if openWithJIT { return .openWithJIT(app: appName) }
        if let building { return .building(app: building.name) }
        if updating != nil { return .updating }
        if let resigning { return .resigning(app: resigning) }
        if let reinstalling { return .reinstalling(app: reinstalling) }
        if addingIPA { return .addingIPA }
        if missingIPA { return .noIPA(use: use) }
        return nil
    }
}
