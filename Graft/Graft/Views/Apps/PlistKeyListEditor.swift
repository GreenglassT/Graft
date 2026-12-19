import AppKit
import SwiftUI

/// A key list (spec §7): Edit App's Info.plist keys, and Export IPA…'s
/// entitlements. Rows of the sheet's Form: a heading with the Add control,
/// then each key — its type, its tag (D§6.4) with the key's note as the
/// tag's tooltip, its value and a Remove button, and its problem, when it
/// has one, under it (Save waits on it: `AppOptionsDraft.problem`).
struct PlistKeyListEditor: View {
    let title: String
    /// The heading's tooltip.
    let help: String?
    /// A line under the heading, always shown: Info.plist's warning that
    /// Graft can't remove a key.
    var note: String? = nil
    @Binding var list: PlistList
    /// Info.plist's rules: refused keys, known keys' types, notes and tags,
    /// the Add key menu. Off for entitlements, which take any key.
    let refusing: Bool
    /// The delivery the sheet shows, for the notes, the tags and the menu.
    let delivery: DeliveryMode
    let addLabel: String
    /// Which of Edit App's lists this is, for `blockedAt`.
    var keyList: AppOptionsDraft.KeyList? = nil
    /// Where Edit App shows `FixBeforeLine`: under one of this list's rows,
    /// or under the list's own problem, when that's the problem Save waits
    /// on; nil for neither.
    var blockedAt: AppOptionsDraft.ProblemPlace? = nil

    /// The row with `id` in `rows`, found by id at every read and write. A
    /// write after the row is gone does nothing; a read gives an empty row.
    static func row(_ id: UUID, in rows: Binding<[PlistEntry]>) -> Binding<PlistEntry> {
        Binding(
            get: { rows.wrappedValue.first { $0.id == id } ?? PlistEntry(id: id) },
            set: { new in
                guard let i = rows.wrappedValue.firstIndex(where: { $0.id == id }) else { return }
                rows.wrappedValue[i] = new
            }
        )
    }

    var body: some View {
        LabeledContent {
            addControl
        } label: {
            Text(title)
                .help(ifAny: help)
            if let note {
                Text(note)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // By id, not `$list.rows`' index (the release review's finding 9):
        // a field's end-of-editing write can arrive after its row is
        // removed, and must not land in the row that took its place.
        ForEach(list.rows) { row in
            PlistRow(
                row: Self.row(row.id, in: $list.rows),
                refusing: refusing,
                problem: AdvancedOptions.problem(of: row, in: list, refusing: refusing),
                note: refusing ? AdvancedOptions.note(forKey: row.key, delivery: delivery) : nil,
                tag: refusing ? AdvancedOptions.tag(forKey: row.key, delivery: delivery) : nil,
                blocked: blockedAt == .row(row.id),
                onRemove: {
                    // The field being edited lets go first, so its last
                    // edit lands while its row is still there.
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    list.rows.removeAll { $0.id == row.id }
                }
            )
        }
        if let problem = AdvancedOptions.problem(of: list, refusing: refusing) {
            VStack(alignment: .leading, spacing: 3) {
                Text(problem)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.warn)
                    .fixedSize(horizontal: false, vertical: true)
                if let keyList, blockedAt == .list(keyList) { FixBeforeLine() }
            }
        }
    }

    @ViewBuilder private var addControl: some View {
        if refusing {
            Menu(addLabel) {
                ForEach(AdvancedOptions.menu(for: delivery), id: \.label) { item in
                    Button(item.title) { list.rows += AdvancedOptions.rows(adding: item.label, to: list) }
                        .disabled(!item.enabled)
                }
                Divider()
                Button(AdvancedOptions.otherKey) { list.rows.append(PlistEntry()) }
            }
            .fixedSize()
        } else {
            Button(addLabel) { list.rows.append(PlistEntry()) }
        }
    }
}

/// One row of a key list.
struct PlistRow: View {
    @Binding var row: PlistEntry
    /// Info.plist's rules: a key Edit App knows has its type fixed, and a
    /// list of choices shows as checkboxes, so it can't hold a wrong value.
    let refusing: Bool
    let problem: String?
    /// The key's note for the delivery the sheet shows: the tag's tooltip.
    let note: String?
    /// The note's short form, on the value's line (D§6.4), or nil.
    let tag: String?
    /// Its problem is the one Save waits on, and the Settings button or
    /// Done was pressed over it: `FixBeforeLine` goes under it.
    var blocked = false
    let onRemove: () -> Void

    private var known: AdvancedOptions.KnownKey? { refusing ? AdvancedOptions.knownKeys[row.key] : nil }

    /// The key as typed: a key Edit App knows takes its type (`setKey`).
    private var key: Binding<String> {
        Binding(get: { row.key }, set: { row.setKey($0, refusing: refusing) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                TextField(AdvancedOptions.keyLabel, text: key, prompt: Text(AdvancedOptions.keyLabel))
                    .font(AppFont.mono)
                    .labelsHidden()
                    .accessibilityLabel(AdvancedOptions.keyLabel)
                kindControl
                Button(action: onRemove) { Symbols.detach.image(size: 14) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(AdvancedOptions.removeLabel(row.key))
            }
            // The tag on the value's line, so the key keeps the room.
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                valueControl
                Spacer(minLength: 0)
                // The full note on the tag's hover: tag and note come and
                // go together (`AdvancedOptions.tag(forKey:delivery:)`).
                if let tag { TagChip(label: tag).fixedSize().help(note ?? tag) }
            }
            if let problem {
                Text(problem)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(Palette.warn)
                    .fixedSize(horizontal: false, vertical: true)
                if blocked { FixBeforeLine() }
            }
        }
        .accessibilityElement(children: .contain)
        // Read as key, value and note: the note is a tooltip, which
        // VoiceOver doesn't read with the row (spec §11).
        .accessibilityLabel(AdvancedOptions.spoken(row, status: problem ?? note))
    }

    @ViewBuilder private var kindControl: some View {
        if row.kind == .fixed || known != nil {
            Text(row.kind == .fixed ? AdvancedOptions.fixedLabel(row.fixed) : row.kind.label)
                .font(AppFont.monoSmall)
                .foregroundStyle(Palette.textDim)
                .fixedSize()
        } else {
            Picker(AdvancedOptions.typeLabel, selection: $row.kind) {
                ForEach(PlistKind.editable, id: \.self) { Text($0.label).tag($0) }
            }
            .controlText()
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel(AdvancedOptions.typeLabel)
        }
    }

    @ViewBuilder private var valueControl: some View {
        if let allowed = known?.allowed, row.kind != .fixed {
            // Two to a line: the four orientations don't fit one.
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                ForEach(Array(stride(from: 0, to: allowed.count, by: 2)), id: \.self) { start in
                    GridRow {
                        ForEach(allowed[start..<min(start + 2, allowed.count)], id: \.self) { choice in
                            Toggle(AdvancedOptions.choiceLabel(choice), isOn: chosen(choice, allowed: allowed))
                                .controlFill()
                                .toggleStyle(.checkbox)
                        }
                    }
                }
            }
        } else {
            switch row.kind {
            case .boolean:
                Toggle(AdvancedOptions.valueLabel, isOn: $row.bool)
                    .controlFill()
                    .labelsHidden()
                    .accessibilityLabel(AdvancedOptions.valueLabel)
            case .number, .text, .numberList, .textList:
                TextField(AdvancedOptions.valueLabel, text: $row.text, prompt: Text(row.kind.label))
                    .labelsHidden()
                    .accessibilityLabel(AdvancedOptions.valueLabel)
            case .fixed:
                Text(row.fixed?.shown ?? "")
                    .font(AppFont.monoSmall)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
            }
        }
    }

    private func chosen(_ choice: PlistValue, allowed: [PlistValue]) -> Binding<Bool> {
        Binding(
            get: { PlistEntry.items(row.text).contains(choice.shown) },
            set: { row.text = AdvancedOptions.toggling(choice, on: $0, in: row.text, allowed: allowed) }
        )
    }
}

private extension View {
    /// `.help(text)`, or nothing for nil: an empty `.help("")` still draws
    /// an empty bubble on hover.
    @ViewBuilder
    func help(ifAny text: String?) -> some View {
        if let text { help(text) } else { self }
    }
}
