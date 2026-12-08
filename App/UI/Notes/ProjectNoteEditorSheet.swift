import AppKit
import SwiftUI

/// Edits one note. Every change is written back as it is made — the store
/// debounces the save — so there is no Save button to forget.
struct ProjectNoteEditorSheet: View {
    @ObservedObject var store: ProjectNotesStore
    let noteID: UUID
    let onDone: () -> Void

    @State private var draft: ProjectNote?
    @State private var tagText = ""
    @State private var error: String?
    @State private var confirmsDelete = false

    private static let padding: CGFloat = 18
    /// Fixed, so wide content can never grow the view past its sheet.
    static let width: CGFloat = 640
    private static let blockPadding: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if draft != nil {
                header
                Divider().overlay(Theme.border)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        blocks
                        addBar
                    }
                    .padding(Self.padding)
                    .frame(width: Self.width, alignment: .leading)
                }
                Divider().overlay(Theme.border)
                footer
            } else {
                Text("This note no longer exists.")
                    .foregroundStyle(Theme.textDim)
                    .padding(Self.padding)
            }
        }
        .frame(width: Self.width)
        .frame(minHeight: 440, idealHeight: 560)
        .background(Theme.bg)
        .onAppear(perform: load)
        .onChange(of: draft) { _, newValue in
            guard let newValue else { return }
            do {
                try store.update(newValue)
                error = nil
            } catch {
                self.error = String(localized: "This note is too long to save. Shorten it or split it into two notes.")
            }
        }
        .onDisappear {
            discardIfEmpty()
            store.flush()
        }
    }

    private func load() {
        draft = store.note(id: noteID)
        tagText = draft?.tags.joined(separator: ", ") ?? ""
    }

    private var noteBinding: Binding<ProjectNote> {
        Binding(get: { draft ?? ProjectNote(title: "") }, set: { draft = $0 })
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TablerIcon(name: draft?.icon ?? "note", size: 16, color: Theme.textDim)
                TextField(String(localized: "Title"), text: noteBinding.title)
                    .textFieldStyle(.plain)
                    .font(Theme.ui(.title, .semibold))
                    .foregroundStyle(Theme.text)
                    .accessibilityIdentifier("notes.editor.title")
                Spacer()
                Toggle(String(localized: "Pinned"), isOn: noteBinding.isPinned)
                    .toggleStyle(.checkbox)
                    .font(Theme.ui(.small))
                Toggle(String(localized: "Visible to agents"), isOn: noteBinding.agentVisible)
                    .toggleStyle(.checkbox)
                    .font(Theme.ui(.small))
                    .infoHelp(String(localized: "Agents in this project can read visible notes over MCP. You always see every note."))
                    .accessibilityIdentifier("notes.editor.agentVisible")
            }
            HStack(spacing: 8) {
                TablerIcon(name: "tag", size: 12, color: Theme.textFaint)
                TextField(String(localized: "Tags, separated by commas"), text: $tagText)
                    .textFieldStyle(.plain)
                    .font(Theme.mono(.small))
                    .onChange(of: tagText) { _, value in
                        draft?.tags = Self.parseTags(value)
                    }
            }
        }
        .padding(Self.padding)
    }

    static func parseTags(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#")) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    // MARK: - Blocks

    @ViewBuilder
    private var blocks: some View {
        let count = draft?.blocks.count ?? 0
        ForEach(Array((draft?.blocks ?? []).enumerated()), id: \.element.id) { index, block in
            NoteBlockEditor(
                block: Binding(
                    get: { draft?.blocks.first { $0.id == block.id } ?? block },
                    set: { updated in
                        if let i = draft?.blocks.firstIndex(where: { $0.id == block.id }) {
                            draft?.blocks[i] = updated
                        }
                    }
                ),
                padding: Self.blockPadding,
                canMoveUp: index > 0,
                canMoveDown: index < count - 1,
                onMove: { offset in move(block.id, by: offset) },
                onDuplicate: { duplicate(block.id) },
                onDelete: { draft?.blocks.removeAll { $0.id == block.id } }
            )
        }
    }

    private var addBar: some View {
        HStack(spacing: 6) {
            addButton(String(localized: "Field"), icon: "forms", .field(label: "", value: "", monospaced: false))
            addButton(String(localized: "Text"), icon: "text-caption", .text(""))
            addButton(String(localized: "Link"), icon: "link", .link(title: "", url: ""))
            addButton(String(localized: "Snippet"), icon: "code", .snippet(label: "", body: ""))
            addButton(String(localized: "Checklist"), icon: "list-check", .checklist([ChecklistItem(text: "")]))
        }
    }

    private func addButton(_ title: String, icon: String, _ kind: NoteBlock.Kind) -> some View {
        Button {
            draft?.blocks.append(NoteBlock(kind: kind))
        } label: {
            HStack(spacing: 5) {
                TablerIcon(name: "plus", size: 10)
                TablerIcon(name: icon, size: 11)
                Text(title)
            }
        }
        .buttonStyle(GhostButtonStyle())
        .accessibilityIdentifier("notes.editor.add.\(kind.typeName)")
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let blocks = draft?.blocks, let from = blocks.firstIndex(where: { $0.id == id }) else { return }
        let to = from + offset
        guard blocks.indices.contains(to) else { return }
        draft?.blocks.swapAt(from, to)
    }

    private func duplicate(_ id: UUID) {
        guard let index = draft?.blocks.firstIndex(where: { $0.id == id }),
              let block = draft?.blocks[index] else { return }
        draft?.blocks.insert(NoteBlock(kind: block.kind, agentVisible: block.agentVisible), at: index + 1)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Button(role: .destructive) {
                confirmsDelete = true
            } label: {
                HStack(spacing: 5) {
                    TablerIcon(name: "trash", size: 11, color: Theme.danger)
                    Text("Delete Note")
                }
            }
            .buttonStyle(GhostButtonStyle())
            .accessibilityIdentifier("notes.editor.delete")
            .confirmationDialog(
                String(localized: "Delete this note?"),
                isPresented: $confirmsDelete
            ) {
                Button(String(localized: "Delete"), role: .destructive) {
                    store.delete(id: noteID)
                    draft = nil
                    onDone()
                }
            } message: {
                Text("The note is removed from this project. This cannot be undone.")
            }
            if let error {
                Text(error)
                    .font(Theme.ui(.small))
                    .foregroundStyle(Theme.warn)
                    .lineLimit(2)
            }
            Spacer()
            Button(String(localized: "Done"), action: onDone)
                .buttonStyle(AccentButtonStyle())
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("notes.editor.done")
        }
        .padding(.horizontal, Self.padding)
        .padding(.vertical, 12)
    }

    /// A note created with "+" and closed without anything typed is not kept.
    private func discardIfEmpty() {
        guard let note = store.note(id: noteID) else { return }
        let isEmpty = note.title.trimmingCharacters(in: .whitespaces).isEmpty
            && note.blocks.allSatisfy { $0.searchableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if isEmpty { store.delete(id: noteID) }
    }
}

// MARK: - One block

private struct NoteBlockEditor: View {
    @Binding var block: NoteBlock
    let padding: CGFloat
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onMove: (Int) -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    private var inputRadius: CGFloat {
        Theme.Radius.concentric(Theme.Radius.panel, inset: padding)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            TablerIcon(name: icon, size: 12, color: Theme.textFaint)
                .frame(width: 16)
                .padding(.top, 6)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
            menu
        }
        .padding(padding)
        .panel()
    }

    private var icon: String {
        switch block.kind {
        case .text: "text-caption"
        case .field: "forms"
        case .link: "link"
        case .snippet: "code"
        case .checklist: "list-check"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch block.kind {
        case .text:
            textArea(String(localized: "Text"), text: binding(.text), minHeight: 54)
        case .field(_, _, let monospaced):
            HStack(spacing: 6) {
                input(String(localized: "Label"), text: binding(.label))
                    .frame(width: 140)
                input(String(localized: "Value"), text: binding(.value), monospaced: monospaced)
            }
        case .link(_, let url):
            HStack(spacing: 6) {
                input(String(localized: "Title"), text: binding(.title))
                    .frame(width: 140)
                input("https://…", text: binding(.url), monospaced: true)
                if let target = NoteLinks.openableURL(url) {
                    Button { NSWorkspace.shared.open(target) } label: {
                        TablerIcon(name: "external-link", size: 12)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 5)
                    .infoHelp(String(localized: "Open link"))
                }
            }
        case .snippet:
            VStack(alignment: .leading, spacing: 6) {
                input(String(localized: "Label"), text: binding(.label))
                textArea(String(localized: "Prompt text"), text: binding(.body), minHeight: 72, monospaced: true)
            }
        case .checklist(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items) { item in
                    ChecklistRow(
                        item: Binding(
                            get: { currentItems.first { $0.id == item.id } ?? item },
                            set: { updated in updateItems { list in
                                if let i = list.firstIndex(where: { $0.id == item.id }) { list[i] = updated }
                            } }
                        ),
                        radius: inputRadius,
                        onDelete: { updateItems { $0.removeAll { $0.id == item.id } } }
                    )
                }
                Button {
                    updateItems { $0.append(ChecklistItem(text: "")) }
                } label: {
                    HStack(spacing: 4) {
                        TablerIcon(name: "plus", size: 10)
                        Text("Add item")
                    }
                    .font(Theme.ui(.small))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textDim)
            }
        }
    }

    private var menu: some View {
        Menu {
            if case .field(let label, let value, let monospaced) = block.kind {
                Toggle(String(localized: "Monospaced value"), isOn: Binding(
                    get: { monospaced },
                    set: { block.kind = .field(label: label, value: value, monospaced: $0) }
                ))
            }
            Toggle(String(localized: "Visible to agents"), isOn: $block.agentVisible)
            Divider()
            Button(String(localized: "Move Up")) { onMove(-1) }.disabled(!canMoveUp)
            Button(String(localized: "Move Down")) { onMove(1) }.disabled(!canMoveDown)
            Button(String(localized: "Duplicate"), action: onDuplicate)
            Divider()
            Button(String(localized: "Delete Block"), role: .destructive, action: onDelete)
        } label: {
            TablerIcon(name: block.agentVisible ? "dots" : "eye-off", size: 13)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.top, 4)
        .infoHelp(String(localized: "Block options"))
    }

    // MARK: Inputs

    private func input(_ prompt: String, text: Binding<String>, monospaced: Bool = false) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain)
            .font(monospaced ? Theme.mono(.body) : Theme.ui(.body))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Theme.bg, in: RoundedRectangle(cornerRadius: inputRadius))
    }

    private func textArea(_ prompt: String, text: Binding<String>, minHeight: CGFloat, monospaced: Bool = false) -> some View {
        ZStack(alignment: .topLeading) {
            if text.wrappedValue.isEmpty {
                Text(prompt)
                    .font(monospaced ? Theme.mono(.body) : Theme.ui(.body))
                    .foregroundStyle(Theme.textFaint)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .allowsHitTesting(false)
            }
            TextEditor(text: text)
                .font(monospaced ? Theme.mono(.body) : Theme.ui(.body))
                .foregroundStyle(Theme.text)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
        }
        .frame(minHeight: minHeight)
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: inputRadius))
    }

    // MARK: Bindings into the enum

    private enum Part { case text, label, value, title, url, body }

    private func binding(_ part: Part) -> Binding<String> {
        Binding(get: { read(part) }, set: { write(part, $0) })
    }

    private func read(_ part: Part) -> String {
        switch (block.kind, part) {
        case (.text(let text), .text): text
        case (.field(let label, _, _), .label): label
        case (.field(_, let value, _), .value): value
        case (.link(let title, _), .title): title
        case (.link(_, let url), .url): url
        case (.snippet(let label, _), .label): label
        case (.snippet(_, let body), .body): body
        default: ""
        }
    }

    private func write(_ part: Part, _ value: String) {
        switch (block.kind, part) {
        case (.text, .text): block.kind = .text(value)
        case (.field(_, let v, let m), .label): block.kind = .field(label: value, value: v, monospaced: m)
        case (.field(let l, _, let m), .value): block.kind = .field(label: l, value: value, monospaced: m)
        case (.link(_, let u), .title): block.kind = .link(title: value, url: u)
        case (.link(let t, _), .url): block.kind = .link(title: t, url: value)
        case (.snippet(_, let b), .label): block.kind = .snippet(label: value, body: b)
        case (.snippet(let l, _), .body): block.kind = .snippet(label: l, body: value)
        default: break
        }
    }

    private var currentItems: [ChecklistItem] {
        if case .checklist(let items) = block.kind { return items }
        return []
    }

    private func updateItems(_ change: (inout [ChecklistItem]) -> Void) {
        var items = currentItems
        change(&items)
        block.kind = .checklist(items)
    }
}

private struct ChecklistRow: View {
    @Binding var item: ChecklistItem
    let radius: CGFloat
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Toggle("", isOn: $item.done)
                .toggleStyle(.checkbox)
                .labelsHidden()
            TextField(String(localized: "Item"), text: $item.text)
                .textFieldStyle(.plain)
                .font(Theme.ui(.body))
                .strikethrough(item.done, color: Theme.textFaint)
                .foregroundStyle(item.done ? Theme.textDim : Theme.text)
            Button(action: onDelete) {
                TablerIcon(name: "x", size: 10, color: Theme.textFaint)
            }
            .buttonStyle(.plain)
            .infoHelp(String(localized: "Remove item"))
        }
        .padding(.vertical, 2)
    }
}

/// Which links a note may open: web links only, never `file:` or a custom
/// scheme someone pasted.
enum NoteLinks {
    static func openableURL(_ string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }
}
