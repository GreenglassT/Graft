import XCTest
@testable import Graft

/// The rule the settings editor turns on: send only what actually differs.
///
/// `--set-settings` is a PATCH, so posting every field would rewrite
/// `signing.cert` each time somebody fixed the Team ID — and it would hollow
/// out the `changed` reconciliation, since asking for four fields and getting
/// four back proves nothing if three were never edited.
///
/// The draft holds the typed fields only. The pickers and the stepper apply
/// at once (`SettingsAtOnceTests`).
final class SettingsDraftTests: XCTestCase {

    private func record(
        device: String? = "UDID-A",
        keep: Int? = 2,
        cert: String? = "/c.p12",
        profile: String? = "/p.mobileprovision",
        team: String? = "TEAM1",
        tvosProfile: String? = "/tv.mobileprovision"
    ) -> SettingsRecord {
        SettingsRecord(
            defaultDeviceUDID: device, archiveKeep: keep,
            signingCert: cert, signingProfile: profile, signingTeamId: team,
            signingTvosProfile: tvosProfile
        )
    }

    func test_an_untouched_draft_sends_nothing() {
        let draft = SettingsDraft(record())
        XCTAssertFalse(draft.hasChanges)
        XCTAssertNil(draft.changed(\.signingCert))
        XCTAssertNil(draft.changed(\.signingProfile))
        XCTAssertNil(draft.changed(\.signingTeamId))
        XCTAssertNil(draft.changed(\.signingTvosProfile))
    }

    func test_editing_one_field_sends_only_that_field() {
        var draft = SettingsDraft(record())
        draft.edited.signingProfile = "/new.mobileprovision"

        XCTAssertEqual(draft.changed(\.signingProfile), "/new.mobileprovision")
        XCTAssertNil(draft.changed(\.signingCert), "a profile edit rewrote the certificate path")
        XCTAssertNil(draft.changed(\.signingTeamId))
        XCTAssertTrue(draft.hasChanges)
    }

    /// Typing and then undoing is not an edit. This is why the draft holds a
    /// baseline rather than a dirty flag.
    func test_typing_and_reverting_leaves_nothing_to_send() {
        var draft = SettingsDraft(record(team: "TEAM1"))
        draft.edited.signingTeamId = "TEAM2"
        XCTAssertTrue(draft.hasChanges)

        draft.edited.signingTeamId = "TEAM1"
        XCTAssertFalse(draft.hasChanges)
        XCTAssertNil(draft.changed(\.signingTeamId))
    }

    /// Before the first successful read there is no baseline to diff against,
    /// so nothing may be sent — the pane refuses to offer editing in that
    /// state, and this is the belt underneath it.
    func test_a_draft_with_no_baseline_sends_nothing() {
        var draft = SettingsDraft()
        draft.edited.signingTeamId = "TYPED"

        XCTAssertNil(draft.changed(\.signingTeamId))
        XCTAssertFalse(draft.hasChanges)
    }

    /// Half a `signing:` block is the state this editor exists to repair, so it
    /// has to arrive as editable fields rather than as nothing.
    ///
    /// The CLI reports null for every key it can't find — that is the whole
    /// point of reading the YAML raw instead of through `load_config`. While
    /// `SettingsRecord`'s fields were non-optional the line failed to decode
    /// and the pane rendered "Couldn't read your settings." on exactly the
    /// config the feature was written for.
    func test_a_half_filled_signing_block_seeds_empty_and_clean() {
        let draft = SettingsDraft(SettingsRecord(
            defaultDeviceUDID: nil, archiveKeep: 2,
            signingCert: "/c.p12", signingProfile: nil, signingTeamId: nil
        ))

        XCTAssertEqual(draft.edited.signingCert, "/c.p12")
        XCTAssertEqual(draft.edited.signingProfile, "")
        XCTAssertEqual(draft.edited.signingTeamId, "")
        XCTAssertEqual(draft.edited.signingTvosProfile, "")
        XCTAssertFalse(draft.hasChanges, "reading a config with gaps looked like an edit")
    }

    /// An Archived builds kept the CLI can't read is the stepper's to
    /// replace, with a step (`SettingsAtOnceTests`): it is nothing the
    /// draft holds, so Revert and Save stay disabled over it.
    func test_an_unreadable_retention_is_nothing_pending() {
        let draft = SettingsDraft(record(keep: nil))
        XCTAssertFalse(draft.hasChanges)
        for group in SettingsDraft.Group.allCases {
            XCTAssertFalse(draft.hasChanges(in: group), "\(group)")
        }
    }

    /// K4 / C-SETTINGS: a config that doesn't parse reports every setting
    /// null, which seeds the fields empty and is no edit.
    func test_a_config_that_does_not_parse_has_nothing_pending() {
        var unparsed = record(keep: nil, cert: nil, profile: nil, team: nil, tvosProfile: nil)
        unparsed.parseError = "mapping values are not allowed here (line 3, column 9)"
        let draft = SettingsDraft(unparsed)
        XCTAssertFalse(draft.hasChanges)
    }

    /// Every field, set and read back through `changed`: that `init` seeds
    /// each field from the matching record key, which a compiler can't check.
    func test_every_editable_field_is_reachable() {
        let seeded = SettingsDraft(record())
        XCTAssertEqual(seeded.edited, SettingsDraft.Fields(
            signingCert: "/c.p12", signingProfile: "/p.mobileprovision", signingTeamId: "TEAM1",
            signingTvosProfile: "/tv.mobileprovision"
        ))
        var draft = seeded
        draft.edited.signingCert = "/new.p12"
        draft.edited.signingProfile = "/new.mobileprovision"
        draft.edited.signingTeamId = "TEAM9"
        draft.edited.signingTvosProfile = "/new-tv.mobileprovision"

        XCTAssertEqual(draft.changed(\.signingCert), "/new.p12")
        XCTAssertEqual(draft.changed(\.signingProfile), "/new.mobileprovision")
        XCTAssertEqual(draft.changed(\.signingTeamId), "TEAM9")
        XCTAssertEqual(draft.changed(\.signingTvosProfile), "/new-tv.mobileprovision")
    }

    /// Only the typed fields: the pickers and the stepper aren't the draft's.
    func test_the_draft_holds_only_the_typed_fields() {
        let names = Set(Mirror(reflecting: SettingsDraft.Fields()).children.compactMap(\.label))
        XCTAssertEqual(names, ["signingCert", "signingProfile", "signingTeamId", "signingTvosProfile"])
    }

    // MARK: - Revert and Save, under each group's fields (D§6.3)

    /// Nothing changed: no group's Revert and Save are enabled.
    func test_an_untouched_draft_enables_no_group() {
        let draft = SettingsDraft(record())
        for group in SettingsDraft.Group.allCases {
            XCTAssertFalse(draft.hasChanges(in: group), "\(group)")
        }
        XCTAssertFalse(SettingsDraft().hasChanges(in: .signing), "no baseline, nothing to save")
    }

    /// Each field enables the buttons in its own group and no other: the
    /// signing paths in Account and signing, the tvOS profile in Other's
    /// Apple TV row. Every field is in one group: a field added to `Fields`
    /// fails the count until it is given one.
    func test_each_field_enables_revert_and_save_in_its_own_group() {
        typealias F = SettingsDraft.Fields
        let edits: [(String, (inout F) -> Void, SettingsDraft.Group)] = [
            ("cert", { $0.signingCert = "/new.p12" }, .signing),
            ("profile", { $0.signingProfile = "/new.mobileprovision" }, .signing),
            ("team", { $0.signingTeamId = "TEAM9" }, .signing),
            ("tvos profile", { $0.signingTvosProfile = "/new-tv.mobileprovision" }, .appleTV),
        ]
        XCTAssertEqual(Mirror(reflecting: F()).children.count, edits.count, "a field with no group")
        for (name, edit, group) in edits {
            var draft = SettingsDraft(record())
            edit(&draft.edited)
            for other in SettingsDraft.Group.allCases {
                XCTAssertEqual(draft.hasChanges(in: other), other == group, "\(name) in \(other)")
            }
        }
    }

    // MARK: - Each group's Save and Revert act on that group alone (D§6.3)

    /// The fields of each group, by name, as `Fields` spells them.
    private static let fieldsByGroup: [SettingsDraft.Group: Set<String>] = [
        .signing: ["signingCert", "signingProfile", "signingTeamId"],
        .appleTV: ["signingTvosProfile"],
    ]

    /// Every field edited at once.
    private static func everyFieldEdited(_ draft: inout SettingsDraft) {
        draft.edited.signingCert = "/new.p12"
        draft.edited.signingProfile = "/new.mobileprovision"
        draft.edited.signingTeamId = "TEAM9"
        draft.edited.signingTvosProfile = "/new-tv.mobileprovision"
    }

    /// The fields whose edited value differs from the baseline, by name.
    private func editedFields(_ draft: SettingsDraft) -> Set<String> {
        let edited = Mirror(reflecting: draft.edited).children
        let original = Mirror(reflecting: draft.original).children
        return Set(zip(edited, original).compactMap { e, o in "\(e.value)" == "\(o.value)" ? nil : e.label })
    }

    /// A group's Revert puts back that group's fields and leaves every other
    /// group's edits as they are.
    func test_reverting_a_group_undoes_its_fields_and_keeps_every_other_groups() {
        let all = Set(Self.fieldsByGroup.values.joined())
        XCTAssertEqual(all.count, Mirror(reflecting: SettingsDraft.Fields()).children.count, "a field with no group")
        for group in SettingsDraft.Group.allCases {
            var draft = SettingsDraft(record())
            Self.everyFieldEdited(&draft)
            XCTAssertEqual(editedFields(draft), all, "premise: every field edited")

            draft.revert(group)

            XCTAssertEqual(editedFields(draft), all.subtracting(Self.fieldsByGroup[group] ?? []), "\(group)")
            for other in SettingsDraft.Group.allCases {
                XCTAssertEqual(draft.hasChanges(in: other), other != group, "\(other) after \(group)'s Revert")
            }
        }
    }

    /// A group's Save sends its own changed fields and none of another
    /// group's.
    func test_a_groups_save_sends_only_its_own_fields() {
        var draft = SettingsDraft(record())
        Self.everyFieldEdited(&draft)

        XCTAssertEqual(draft.changed(\.signingCert, in: .signing), "/new.p12")
        XCTAssertEqual(draft.changed(\.signingProfile, in: .signing), "/new.mobileprovision")
        XCTAssertEqual(draft.changed(\.signingTeamId, in: .signing), "TEAM9")
        XCTAssertNil(draft.changed(\.signingTvosProfile, in: .signing))

        XCTAssertEqual(draft.changed(\.signingTvosProfile, in: .appleTV), "/new-tv.mobileprovision")
        XCTAssertNil(draft.changed(\.signingCert, in: .appleTV))
        XCTAssertNil(draft.changed(\.signingTeamId, in: .appleTV))
    }

    /// After a group's Save the draft starts again from what the CLI
    /// reported: that group's fields show the saved values, another group's
    /// unsaved edit stays, and a field nobody edited shows the new read.
    func test_the_reseed_after_a_groups_save_keeps_every_other_groups_edits() {
        var draft = SettingsDraft(record())
        draft.edited.signingTeamId = "TEAM9"
        draft.edited.signingTvosProfile = "/new-tv.mobileprovision"

        let next = draft.reseeded(from: record(cert: "/z.p12", team: "TEAM9"), keepingAllBut: .signing)

        XCTAssertEqual(next.original.signingTeamId, "TEAM9")
        XCTAssertEqual(next.edited.signingTeamId, "TEAM9")
        XCTAssertFalse(next.hasChanges(in: .signing), "the saved group still shows Save")
        XCTAssertEqual(next.edited.signingTvosProfile, "/new-tv.mobileprovision", "Other's unsaved edit was lost")
        XCTAssertTrue(next.hasChanges(in: .appleTV))
        XCTAssertEqual(next.edited.signingCert, "/z.p12", "an unedited field kept the old read")
        XCTAssertNil(next.changed(\.signingCert))

        // An edit the saved group's Save didn't send, which the new read
        // already holds, isn't an edit.
        var same = SettingsDraft(record())
        same.edited.signingTeamId = "TEAM9"
        same.edited.signingTvosProfile = "/new-tv.mobileprovision"
        XCTAssertFalse(same.reseeded(from: record(team: "TEAM9", tvosProfile: "/new-tv.mobileprovision"),
                                     keepingAllBut: .signing).hasChanges)
    }
}
