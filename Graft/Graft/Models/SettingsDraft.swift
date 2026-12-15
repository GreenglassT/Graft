import Foundation

/// A pending edit to the typed settings: what the CLI reported, plus whatever
/// the user has typed over it.
///
/// The rule this type exists to enforce is the one `AppOptionsDraft` enforces
/// for the per-app editor — send *only* what actually differs. A save that
/// posted every field would rewrite `signing.cert` every time somebody fixed
/// the Team ID, and `--set-settings` is a PATCH precisely so it doesn't have
/// to. It also keeps the `changed` reconciliation meaningful: asking for four
/// fields and getting four back proves nothing if three of them were never
/// edited.
///
/// Only the typed fields are here, the ones Save and Revert act on. The
/// pickers and the stepper (Default device, Archived builds kept, Default
/// Apple TV) write the moment they change (`SettingsStore.AtOnce`), so they
/// have nothing pending to hold.
///
/// Modeled as baseline + edits rather than "current values plus a dirty flag"
/// because reverting has to be exact. A user who types into Team ID and then
/// deletes what they typed has changed nothing, and `hasChanges` says so.
struct SettingsDraft: Equatable {
    /// The editable fields, as one `Equatable` value — `AppOptionsDraft.Fields`,
    /// for the reason its own docstring gives.
    ///
    /// This started as loose properties and a `hasChanges` that spelled out a
    /// disjunction of `changed(_:) != nil`, which is exactly the
    /// hand-maintained list `AppOptionsDraft` exists to abolish: a field added
    /// to the view and forgotten there grays Save out forever on a real edit,
    /// and nothing catches it at compile time. Here the list exists once and
    /// `==` is synthesized.
    struct Fields: Equatable {
        var signingCert: String = ""
        var signingProfile: String = ""
        var signingTeamId: String = ""
        /// The tvOS App Development profile Apple TV apps sign with (2.6).
        var signingTvosProfile: String = ""
    }

    /// What the CLI last reported. nil before the first successful read, which
    /// is also when the pane refuses to offer editing at all.
    let baseline: SettingsRecord?

    /// The baseline as editable values — the write-back reference, fixed for
    /// the life of the edit.
    let original: Fields
    /// What the user has typed since. Bound directly by the form.
    var edited: Fields

    init(_ record: SettingsRecord? = nil) {
        baseline = record
        var fields = Fields()
        if let record {
            // The `?? ""` is what makes a half-filled `signing:` block
            // editable, not unreadable.
            fields.signingCert = record.signingCert ?? ""
            fields.signingProfile = record.signingProfile ?? ""
            fields.signingTeamId = record.signingTeamId ?? ""
            fields.signingTvosProfile = record.signingTvosProfile ?? ""
        }
        original = fields
        // Seeded from the same value, never re-derived, so no field looks
        // edited before anybody has typed.
        edited = fields
    }

    /// Whether anything would be sent. One comparison, so the Save button and
    /// the payload cannot disagree about whether there is an edit.
    ///
    /// The `baseline` test is the part `AppOptionsDraft` needs no equivalent of:
    /// that one is always built from a real `AppRecord`, while this one exists
    /// before the first read has landed. Without it, `Fields()`'s defaults
    /// become an accidental baseline, and typing into a pane that never
    /// successfully read anything would offer to write those defaults over the
    /// config.
    var hasChanges: Bool {
        guard baseline != nil else { return false }
        return edited != original
    }

    /// The groups of typed fields, each with its own Revert and Save under
    /// its fields (D§6.3), enabled once one of its own fields changes. Each
    /// pair acts on its own fields: one group's Save or Revert leaves another
    /// group's edits pending.
    enum Group: CaseIterable {
        /// Account and signing: the certificate, profile and Team ID.
        case signing
        /// Other › Apple TV: the tvOS profile.
        case appleTV
    }

    /// Whether `group` has an edit pending: its Revert and Save are enabled,
    /// and act on that group's fields alone (`revert(_:)`, `changed(_:in:)`).
    func hasChanges(in group: Group) -> Bool {
        guard hasChanges else { return false }
        return Self.members.contains { $0.group == group && $0.differs(edited, original) }
    }

    /// One field: its group, and how to compare and copy it without naming
    /// its type.
    private struct Member {
        let path: PartialKeyPath<Fields>
        let group: Group
        /// Whether the two `Fields` hold different values for it.
        let differs: (Fields, Fields) -> Bool
        /// Copy its value from the second `Fields` into the first.
        let copy: (inout Fields, Fields) -> Void
    }

    private static func member<Value: Equatable>(_ path: WritableKeyPath<Fields, Value>, _ group: Group) -> Member {
        Member(path: path, group: group,
               differs: { $0[keyPath: path] != $1[keyPath: path] },
               copy: { $0[keyPath: path] = $1[keyPath: path] })
    }

    /// Every field, with its group: the one list `hasChanges(in:)`,
    /// `revert(_:)`, `changed(_:in:)` and `reseeded(from:keepingAllBut:)`
    /// read. A field missing here would be in no group's Save.
    private static var members: [Member] {
        [
            member(\.signingCert, .signing),
            member(\.signingProfile, .signing),
            member(\.signingTeamId, .signing),
            member(\.signingTvosProfile, .appleTV),
        ]
    }

    /// Whether `a` and `b` hold the same values in `group`'s fields.
    static func same(_ a: Fields, _ b: Fields, in group: Group) -> Bool {
        !members.contains { $0.group == group && $0.differs(a, b) }
    }

    /// Put `group`'s fields back to the baseline: that group's Revert. Every
    /// other group's edits stay as they are.
    mutating func revert(_ group: Group) {
        for member in Self.members where member.group == group {
            member.copy(&edited, original)
        }
    }

    /// The value `group`'s Save sends for `field`: `changed(field)` when the
    /// field is that group's, else nil. A Save sends only its own group's
    /// edits.
    func changed<Value: Equatable>(_ field: WritableKeyPath<Fields, Value>, in group: Group) -> Value? {
        guard Self.members.contains(where: { $0.path == field && $0.group == group }) else { return nil }
        return changed(field)
    }

    /// The draft after `group`'s Save: seeded from `record`, the settings the
    /// save reported, with every other group's unsaved edits carried over. A
    /// field nobody edited takes the new read, and an edit that matches the
    /// new read drops out.
    func reseeded(from record: SettingsRecord?, keepingAllBut group: Group) -> SettingsDraft {
        var next = SettingsDraft(record)
        for member in Self.members where member.group != group && member.differs(edited, original) {
            member.copy(&next.edited, edited)
        }
        return next
    }

    /// The value to send for `field`, or nil when it matches the baseline.
    ///
    /// Generic over the key path so a new setting cannot be added to the view
    /// and forgotten here — the call site names the field once and gets the
    /// comparison for free.
    func changed<Value: Equatable>(_ field: KeyPath<Fields, Value>) -> Value? {
        guard baseline != nil else { return nil }
        let value = edited[keyPath: field]
        return value == original[keyPath: field] ? nil : value
    }
}
