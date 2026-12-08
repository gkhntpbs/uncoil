import AppKit
import SwiftUI

/// The project's notes, pinned to its overview.
///
/// Always shown — empty or not — so there is one obvious place for the
/// project's own context: staging URLs, account names, prompt snippets,
/// checklists. A row opens the note in the editor; fields and links can be
/// copied straight from the row.
struct ProjectNotesPanel: View {
    let project: Project
    @ObservedObject private var store: ProjectNotesStore
    @State private var editing: EditTarget?
    @State private var showsAll = false
    @State private var error: String?

    /// How many notes the panel shows before "Show all".
    static let collapsedLimit = 5

    init(project: Project) {
        self.project = project
        _store = ObservedObject(wrappedValue: ProjectNotesStore.shared(for: project.id))
    }

    /// `sheet(item:)` wants identity; the note id is it.
    struct EditTarget: Identifiable { let id: UUID }

    private static let rowInset: CGFloat = 6

    var body: some View {
        let notes = store.notes
        let visible = showsAll ? notes : Array(notes.prefix(Self.collapsedLimit))
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                PanelHeading(title: String(localized: "Notes"), count: notes.count)
                ControlButton(
                    iconName: "plus",
                    help: String(localized: "New note"),
                    identifier: "dashboard.notes.add"
                ) { addNote() }
                .padding(.trailing, 8)
                .padding(.top, 4)
            }

            if notes.isEmpty {
                emptyState
            } else {
                VStack(spacing: 1) {
                    ForEach(visible) { note in
                        NoteRow(note: note, radius: rowRadius) {
                            editing = EditTarget(id: note.id)
                        } onTogglePin: {
                            store.togglePin(id: note.id)
                        }
                    }
                }
                .padding(Self.rowInset)
                if notes.count > Self.collapsedLimit {
                    Button(showsAll
                        ? String(localized: "Show fewer")
                        : String(localized: "Show all \(notes.count)")) {
                        withAnimation(Theme.Motion.quick) { showsAll.toggle() }
                    }
                    .buttonStyle(.plain)
                    .font(Theme.ui(.small, .medium))
                    .foregroundStyle(Theme.textDim)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                    .accessibilityIdentifier("dashboard.notes.showAll")
                }
            }
            if let error {
                Text(error)
                    .font(Theme.ui(.small))
                    .foregroundStyle(Theme.warn)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dashboard.notes")
        .sheet(item: $editing) { target in
            ProjectNoteEditorSheet(store: store, noteID: target.id) { editing = nil }
        }
    }

    private var rowRadius: CGFloat {
        Theme.Radius.concentric(Theme.Radius.panel, inset: Self.rowInset)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Keep this project's context here: URLs, accounts, prompt snippets, checklists. Insert any of it into a session from the notes button.")
                .font(Theme.ui(.small))
                .foregroundStyle(Theme.textFaint)
                .fixedSize(horizontal: false, vertical: true)
            Button(String(localized: "Add a note")) { addNote() }
                .buttonStyle(GhostButtonStyle())
                .accessibilityIdentifier("dashboard.notes.empty.add")
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
    }

    private func addNote() {
        do {
            let note = try store.create(
                title: "",
                blocks: [NoteBlock(kind: .field(label: "", value: "", monospaced: false))]
            )
            error = nil
            editing = EditTarget(id: note.id)
        } catch {
            self.error = String(localized: "This project already has the maximum number of notes.")
        }
    }
}

private struct NoteRow: View {
    let note: ProjectNote
    let radius: CGFloat
    let onOpen: () -> Void
    let onTogglePin: () -> Void
    @State private var hovering = false

    /// The first few blocks worth a one-line preview with a copy button.
    private var previewBlocks: [NoteBlock] {
        Array(note.blocks.filter {
            switch $0.kind {
            case .field(_, let value, _): !value.isEmpty
            case .link(_, let url): !url.isEmpty
            default: false
            }
        }.prefix(2))
    }

    private var summary: String? {
        let kinds = note.blocks.map(\.kind)
        if let checklist = kinds.first(where: { if case .checklist = $0 { true } else { false } }),
           case .checklist(let items) = checklist, !items.isEmpty {
            return "\(items.filter(\.done).count)/\(items.count)"
        }
        if kinds.contains(where: { if case .snippet = $0 { true } else { false } }) {
            return String(localized: "snippet")
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button(action: onTogglePin) {
                    TablerIcon(
                        name: note.isPinned ? "pinned" : (note.icon ?? "note"),
                        size: 12,
                        color: note.isPinned ? Theme.highlight : Theme.textFaint
                    )
                    .frame(width: 14)
                }
                .buttonStyle(.plain)
                .infoHelp(note.isPinned ? String(localized: "Unpin") : String(localized: "Pin to top"))

                Text(note.title.isEmpty ? String(localized: "Untitled") : note.title)
                    .font(Theme.ui(.body, .medium))
                    .foregroundStyle(note.title.isEmpty ? Theme.textFaint : Theme.text)
                    .lineLimit(1)
                if !note.agentVisible {
                    TablerIcon(name: "eye-off", size: 10, color: Theme.textFaint)
                        .infoHelp(String(localized: "Hidden from agents"))
                }
                ForEach(note.tags.prefix(3), id: \.self) { tag in
                    Text("#\(tag)")
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textDim)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Theme.panelActive, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
                }
                Spacer(minLength: 4)
                if let summary {
                    Text(summary)
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textFaint)
                }
            }
            ForEach(previewBlocks) { block in
                NotePreviewLine(block: block)
                    .padding(.leading, 22)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .background(hovering ? Theme.panelHover : .clear, in: RoundedRectangle(cornerRadius: radius))
        .onHover { value in withAnimation(Theme.Motion.quick) { hovering = value } }
        .onTapGesture(perform: onOpen)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("dashboard.notes.row.\(note.id.uuidString)")
    }
}

/// "API base   https://staging…   ⧉" — one field or link, copyable in place.
private struct NotePreviewLine: View {
    let block: NoteBlock
    @State private var copied = false

    var body: some View {
        HStack(spacing: 6) {
            Text(block.label)
                .font(Theme.ui(.small))
                .foregroundStyle(Theme.textFaint)
                .lineLimit(1)
                .frame(maxWidth: 90, alignment: .leading)
            Text(block.insertableText(mode: .value))
                .font(Theme.mono(.small))
                .foregroundStyle(Theme.textDim)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(block.insertableText(mode: .value), forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.2))
                    copied = false
                }
            } label: {
                TablerIcon(name: copied ? "check" : "copy", size: 11, color: copied ? Theme.ok : Theme.textFaint)
            }
            .buttonStyle(.plain)
            .infoHelp(String(localized: "Copy"))
        }
    }
}
