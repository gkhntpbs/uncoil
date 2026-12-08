import Foundation

/// `uncoil_projects list_notes` / `get_note`: the caller's own project notes,
/// read-only.
///
/// Agents never write notes. A note is text the user pastes into prompts; an
/// agent that could write one could leave instructions behind for the next
/// session the user starts — the same reason blueprints are opt-in to write.
/// Notes and blocks the user marked hidden are left out as if they did not
/// exist.
extension CapabilityRouter {
    static let notesGrant = "notes.read"

    /// The notes store for a project: the app's live one, or a store on the
    /// router's own directory when the router runs on another (tests).
    func notesStore(for projectID: UUID) -> ProjectNotesStore {
        if dataDirectory.standardizedFileURL == ProjectStore.defaultDirectory().standardizedFileURL {
            return ProjectNotesStore.shared(for: projectID)
        }
        return ProjectNotesStore(projectID: projectID, dataDirectory: dataDirectory)
    }

    func handleNotes(_ request: ControlRequest) -> ControlEnvelope {
        guard grants(for: request).contains(Self.notesGrant) else {
            return .failure(request, code: .capabilityDisabled, message: "\(Self.notesGrant) is not granted")
        }
        guard let caller = caller(of: request) else {
            return .failure(request, code: .unknownSession, message: "caller session not found")
        }
        // Another project's notes are never readable, whatever the grants.
        if let named = request.args["project_id"]?.stringValue,
           UUID(uuidString: named) != caller.projectID {
            return .failure(request, code: .permissionDenied,
                            message: "notes are readable only for the caller's own project")
        }
        let store = notesStore(for: caller.projectID)
        let visible = store.notes.filter(\.agentVisible)
        let projectID = caller.projectID.uuidString

        switch request.action {
        case "list_notes":
            var notes = visible
            if let tag = request.args["tag"]?.stringValue?.lowercased(), !tag.isEmpty {
                notes = notes.filter { $0.tags.contains { $0.lowercased() == tag } }
            }
            if let query = request.args["query"]?.stringValue, !query.isEmpty {
                let matching = Set(ProjectNotesStore.search(query, in: notes.map(Self.agentView)).map(\.noteID))
                notes = notes.filter { matching.contains($0.id) }
            }
            return .success(request, data: .object([
                "notes": .array(notes.map(Self.noteSummaryJSON)),
            ]), project_id: projectID)

        case "get_note":
            guard let raw = request.args["note_id"]?.stringValue else {
                return .failure(request, code: .invalidArgument, message: "'note_id' is required")
            }
            // A hidden note answers exactly like a missing one.
            guard let id = UUID(uuidString: raw), let note = visible.first(where: { $0.id == id }) else {
                return .failure(request, code: .invalidArgument, message: "unknown note '\(raw)'")
            }
            let view = Self.agentView(note)
            return .success(request, data: .object([
                "id": .string(note.id.uuidString),
                "title": .string(note.title),
                "tags": .array(note.tags.map { .string($0) }),
                "updated_at": .string(ISO8601DateFormatter().string(from: note.updatedAt)),
                "external_content": TrustBoundary.wrap(.object([
                    "source": .string("project_note"),
                    "blocks": .array(view.blocks.map(Self.blockJSON)),
                ])),
            ]), project_id: projectID)

        default:
            return .failure(request, code: .invalidAction, message: "unknown action '\(request.action)'")
        }
    }

    /// The note as an agent may see it: hidden blocks removed.
    static func agentView(_ note: ProjectNote) -> ProjectNote {
        var copy = note
        copy.blocks = note.blocks.filter(\.agentVisible)
        return copy
    }

    static func noteSummaryJSON(_ note: ProjectNote) -> JSONValue {
        .object([
            "id": .string(note.id.uuidString),
            "title": .string(note.title),
            "tags": .array(note.tags.map { .string($0) }),
            "pinned": .bool(note.isPinned),
            "updated_at": .string(ISO8601DateFormatter().string(from: note.updatedAt)),
            "block_count": .int(note.blocks.filter(\.agentVisible).count),
        ])
    }

    static func blockJSON(_ block: NoteBlock) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(block.id.uuidString),
            "type": .string(block.kind.typeName),
        ]
        switch block.kind {
        case .text(let text):
            fields["text"] = .string(text)
        case .field(let label, let value, _):
            fields["label"] = .string(label)
            fields["value"] = .string(value)
        case .link(let title, let url):
            fields["title"] = .string(title)
            fields["url"] = .string(url)
        case .snippet(let label, let body):
            fields["label"] = .string(label)
            fields["body"] = .string(body)
        case .checklist(let items):
            fields["items"] = .array(items.map {
                .object(["text": .string($0.text), "done": .bool($0.done)])
            })
        }
        return .object(fields)
    }
}
