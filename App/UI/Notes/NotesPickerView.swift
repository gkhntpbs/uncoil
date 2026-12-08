import AppKit
import SwiftUI

extension Notification.Name {
    /// Opens the notes picker on the session whose id is the object.
    static let openNotesPicker = Notification.Name("com.gokhantopbas.uncoil.openNotesPicker")
}

/// How picked text reaches the session.
enum NotesInsertion {
    enum Mode: Equatable {
        /// Typed into the prompt; the user still sends it.
        case draft
        /// Typed and sent.
        case submit
    }

    /// Delivers `text` through the session's own prompt path — the same one
    /// a blueprint or a handoff uses — so a PTY and a structured session are
    /// treated alike and nothing here touches a terminal directly.
    ///
    /// `journalAs` is what a UI-test journal records instead of the text: the
    /// vault inserts secrets, and a secret is never written to a log.
    @MainActor
    static func deliver(
        _ text: String,
        mode: Mode,
        to record: SessionRecord,
        project: Project,
        settings: SettingsStore,
        sessionStore: SessionStore,
        projectStore: ProjectStore,
        journalAs: String? = nil
    ) {
        guard !text.isEmpty else { return }
        if LaunchConfig.shared.isUITesting {
            UITestJournal.append(
                mode == .draft ? "DRAFT" : "INSERT_SEND",
                "\(record.id.uuidString)\t\(journalAs ?? text)"
            )
        }
        SessionPromptDelivery.deliver(
            text, to: record, project: project, settings: settings,
            sessionStore: sessionStore, projectStore: projectStore,
            autoStart: mode == .submit, namesTheSession: false
        )
    }
}

/// The session header's notes popover: search the project's notes and put a
/// field, a snippet or a whole note into the prompt.
///
/// ⏎ inserts the value, ⌥⏎ inserts it labelled ("API base: https://…"),
/// ⌘⏎ inserts and sends, esc closes.
struct NotesPickerView: View {
    let record: SessionRecord
    let project: Project
    let onClose: () -> Void

    @ObservedObject private var store: ProjectNotesStore
    @ObservedObject private var vault: VaultStore
    /// Set once the user has read what inserting a secret means.
    @AppStorage("vault.insertAcknowledged") private var insertAcknowledged = false
    /// A secret row waiting for the one-time confirmation.
    @State private var pendingSecret: NotesPickerModel.Row?
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var sessionStore: SessionStore
    @EnvironmentObject private var projectStore: ProjectStore
    @State private var model: NotesPickerModel

    private static let padding: CGFloat = 8

    init(record: SessionRecord, project: Project, onClose: @escaping () -> Void) {
        self.record = record
        self.project = project
        self.onClose = onClose
        let store = ProjectNotesStore.shared(for: project.id)
        let vault = VaultStore.shared(for: project.id)
        _store = ObservedObject(wrappedValue: store)
        _vault = ObservedObject(wrappedValue: vault)
        _model = State(initialValue: NotesPickerModel(notes: store.notes, vaultItems: vault.items))
    }

    private var rowRadius: CGFloat {
        Theme.Radius.concentric(Theme.Radius.sheet, inset: Self.padding)
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider().overlay(Theme.border)
            if store.notes.isEmpty && vault.items.isEmpty {
                emptyState
            } else {
                list
                Divider().overlay(Theme.border)
                if let pendingSecret {
                    secretConfirmation(pendingSecret)
                } else {
                    preview
                }
            }
            Divider().overlay(Theme.border)
            footer
        }
        .frame(width: 440, height: store.notes.isEmpty && vault.items.isEmpty ? 200 : 440)
        .background(Theme.panel)
        .onChange(of: store.notes) { _, notes in model.notes = notes }
        .onChange(of: vault.items) { _, items in model.vaultItems = items }
        .onChange(of: model.selection) { _, _ in pendingSecret = nil }
        .accessibilityIdentifier("notesPicker")
    }

    // MARK: - Parts

    private var searchBar: some View {
        HStack(spacing: 8) {
            TablerIcon(name: "search", size: 13, color: Theme.textFaint)
            PickerSearchField(
                text: Binding(get: { model.query }, set: { model.query = $0 }),
                placeholder: String(localized: "Search notes, fields, snippets…"),
                onMove: { model.move(by: $0) },
                onInsert: { labelled in insert(mode: .draft, labelled: labelled) },
                onCancel: onClose
            )
            .accessibilityIdentifier("notesPicker.search")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    let rows = model.rows
                    if rows.isEmpty {
                        Text("No matches")
                            .font(Theme.ui(.small))
                            .foregroundStyle(Theme.textFaint)
                            .padding(12)
                    }
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if row.vault != nil {
                            if index == 0 || rows[index - 1].vault == nil {
                                sectionTitle(String(localized: "Vault"), icon: "shield-lock")
                            }
                            if index == 0 || rows[index - 1].noteID != row.noteID {
                                sectionTitle(row.noteTitle)
                            }
                        } else if model.query.isEmpty == false,
                           !row.isWholeNote,
                           index == 0 || rows[index - 1].noteID != row.noteID {
                            sectionTitle(row.noteTitle)
                        }
                        PickerRow(
                            row: row,
                            isSelected: index == model.selection,
                            radius: rowRadius
                        )
                        .id(row.id)
                        .onTapGesture(count: 2) {
                            model.select(row)
                            insert(mode: .draft, labelled: false)
                        }
                        .onTapGesture { model.select(row) }
                    }
                }
                .padding(Self.padding)
            }
            .onChange(of: model.selection) { _, _ in
                if let id = model.selectedRow?.id { proxy.scrollTo(id) }
            }
        }
    }

    private func sectionTitle(_ title: String, icon: String? = nil) -> some View {
        HStack(spacing: 5) {
            if let icon { TablerIcon(name: icon, size: 10, color: Theme.textFaint) }
            Text(title)
                .font(Theme.mono(.micro, .semibold))
                .foregroundStyle(Theme.textFaint)
                .textCase(.uppercase)
                .kerning(0.5)
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    /// Shown the first time a secret is inserted: where the value will end up.
    private func secretConfirmation(_ row: NotesPickerModel.Row) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The value will be typed into the prompt, visible in the terminal and stored in the agent's transcript. Uncoil cannot take it back from there.")
                .font(Theme.ui(.small))
                .foregroundStyle(Theme.warn)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(String(localized: "Cancel")) { pendingSecret = nil }
                    .buttonStyle(GhostButtonStyle())
                Button(String(localized: "Insert Secret")) {
                    insertAcknowledged = true
                    pendingSecret = nil
                    Task { await insertSecret(row) }
                }
                .buttonStyle(AccentButtonStyle())
                .accessibilityIdentifier("notesPicker.confirmSecret")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(height: 72 + 24)
    }

    private var preview: some View {
        ScrollView {
            Text(previewText)
                .font(Theme.mono(.small))
                .foregroundStyle(Theme.textDim)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        .frame(height: 72)
        .accessibilityIdentifier("notesPicker.preview")
    }

    private var previewText: String {
        guard let row = model.selectedRow else { return "" }
        if row.isSecret {
            return String(localized: "\(row.noteTitle) · \(row.label) — read from the Keychain when inserted. Inserting a secret types it, never sends it.")
        }
        return model.text(mode: .value) ?? ""
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text("This project has no notes yet.")
                .font(Theme.ui(.body, .medium))
                .foregroundStyle(Theme.textDim)
            Text("Add them on the project page; they show up here.")
                .font(Theme.ui(.small))
                .foregroundStyle(Theme.textFaint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            hint("⏎", String(localized: "Insert"))
            hint("⌥⏎", String(localized: "With label"))
            Button {
                insert(mode: .submit, labelled: false)
            } label: {
                hint("⌘⏎", String(localized: "Insert & send"))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: .command)
            // A secret is typed, never sent in the same keystroke.
            .disabled(model.selectedRow == nil || model.selectedRow?.isSecret == true)
            .accessibilityIdentifier("notesPicker.insertAndSend")
            Spacer()
            hint("esc", String(localized: "Close"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(Theme.mono(.micro, .semibold))
                .foregroundStyle(Theme.textDim)
            Text(label)
                .font(Theme.ui(.small))
                .foregroundStyle(Theme.textFaint)
        }
    }

    // MARK: - Insert

    private func insert(mode: NotesInsertion.Mode, labelled: Bool) {
        if let row = model.selectedRow, row.isSecret {
            guard mode == .draft else { return }
            if insertAcknowledged {
                Task { await insertSecret(row) }
            } else {
                pendingSecret = row
            }
            return
        }
        guard let text = model.text(mode: labelled ? .labelled : .value), !text.isEmpty else { return }
        NotesInsertion.deliver(
            text, mode: mode, to: record, project: project, settings: settings,
            sessionStore: sessionStore, projectStore: projectStore
        )
        onClose()
    }

    /// Reads one vault value after the owner confirms and types it — draft
    /// only. The UI-test journal records which field, never the value.
    private func insertSecret(_ row: NotesPickerModel.Row) async {
        guard let ref = row.vault, let fieldID = ref.fieldID,
              let field = vault.item(id: ref.itemID)?.field(id: fieldID) else { return }
        guard await VaultAuthentication.shared.authenticate(
            reason: String(localized: "insert a secret from the project vault into a session")
        ) else { return }
        let value: String? = field.kind == .totp
            ? vault.oneTimeCode(itemID: ref.itemID, fieldID: fieldID, interactive: true)?.code
            : vault.value(itemID: ref.itemID, fieldID: fieldID, interactive: true)
        guard let value, !value.isEmpty else { return }
        NotesInsertion.deliver(
            value, mode: .draft, to: record, project: project, settings: settings,
            sessionStore: sessionStore, projectStore: projectStore,
            journalAs: "vault:\(ref.itemID.uuidString)/\(fieldID.uuidString)"
        )
        onClose()
    }
}

private struct PickerRow: View {
    let row: NotesPickerModel.Row
    let isSelected: Bool
    let radius: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            TablerIcon(
                name: row.icon, size: 12,
                color: isSelected ? Theme.text : Theme.textFaint
            )
            .frame(width: 16)
            if row.isWholeNote {
                Text(row.label)
                    .font(Theme.ui(.body, .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("whole note")
                    .font(Theme.ui(.small))
                    .foregroundStyle(Theme.textFaint)
            } else {
                Text(row.label.isEmpty ? " " : row.label)
                    .font(Theme.ui(.body))
                    .foregroundStyle(Theme.textDim)
                    .lineLimit(1)
                    .frame(width: 110, alignment: .leading)
                Text(row.preview.replacingOccurrences(of: "\n", with: " ⏎ "))
                    .font(Theme.mono(.small))
                    .foregroundStyle(isSelected ? Theme.text : Theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .padding(.leading, row.isWholeNote ? 0 : 12)
        .contentShape(Rectangle())
        .background(
            isSelected ? Theme.highlightMuted : .clear,
            in: RoundedRectangle(cornerRadius: radius)
        )
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("notesPicker.row.\(row.id)")
    }
}

/// A search field that hands ↑/↓/⏎/⌥⏎/esc to the picker instead of the
/// field editor, so the list can be driven without leaving the keyboard.
/// AppKit's command selectors are the reliable way to see those keys while a
/// text field has focus.
private struct PickerSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onMove: (Int) -> Void
    /// `true` when the label should be inserted too (⌥⏎).
    let onInsert: (Bool) -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: Theme.TypeScale.large.rawValue)
        field.delegate = context.coordinator
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PickerSearchField
        init(parent: PickerSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                parent.onMove(-1); return true
            case #selector(NSResponder.moveDown(_:)):
                parent.onMove(1); return true
            case #selector(NSResponder.insertNewline(_:)):
                let labelled = NSApp.currentEvent?.modifierFlags.contains(.option) == true
                parent.onInsert(labelled); return true
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                parent.onInsert(true); return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel(); return true
            default:
                return false
            }
        }
    }
}
