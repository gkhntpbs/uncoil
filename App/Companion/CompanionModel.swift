import Foundation

/// The companion settings kept in `settings.json`. The paired devices are not
/// here — they live in `CompanionDeviceStore`'s own file.
struct CompanionSettings: Codable, Equatable, Sendable {
    /// Whether the bridge runs at all. Off until the user turns it on.
    var enabled = false
    /// Leave project and session names out of everything sent to a device.
    var redactDetails = false

    init(enabled: Bool = false, redactDetails: Bool = false) {
        self.enabled = enabled
        self.redactDetails = redactDetails
    }

    private enum CodingKeys: String, CodingKey { case enabled, redactDetails }

    /// Lenient: a missing or mistyped field takes its default rather than
    /// failing the whole settings file.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        redactDetails = (try? c.decodeIfPresent(Bool.self, forKey: .redactDetails)) ?? false
    }
}

/// Turning what happens on the Mac into what a companion device is told.
enum CompanionEventMapper {
    /// The companion kind for a notification event; nil for the events v1
    /// does not forward (task, merge, login, quota).
    static func kind(for event: NotificationEvent) -> CompanionEventKind? {
        switch event {
        case .permission: .permission
        case .input: .input
        case .turnCompleted: .turnDone
        case .backgroundWait: .backgroundWait
        case .problem: .problem
        case .taskCompleted, .mergeReady, .loginRequired, .unusedQuota: nil
        }
    }

    /// The companion kind a live session status stands for, for the snapshot.
    static func kind(for status: AgentSessionStatus) -> CompanionEventKind? {
        switch status {
        case .waitingForPermission: .permission
        case .waitingForInput: .input
        case .waitingForBackground: .backgroundWait
        default: nil
        }
    }

    static func event(
        _ outbound: OutboundAttentionEvent,
        projectName: String?,
        sessionTitle: String?,
        redact: Bool,
        now: Date = Date()
    ) -> CompanionEvent? {
        guard let kind = kind(for: outbound.event) else { return nil }
        return CompanionEvent(
            ts: now,
            kind: kind,
            projectName: redact ? nil : clean(projectName),
            sessionTitle: redact ? nil : clean(sessionTitle),
            sessionID: outbound.sessionID?.uuidString
        )
    }

    /// The snapshot `GET /v1/status` returns: sessions waiting on the user,
    /// permission requests first.
    static func attention(
        statuses: [UUID: AgentSessionStatus],
        describe: (UUID) -> (project: String?, title: String?),
        redact: Bool
    ) -> [CompanionAttentionItem] {
        let order: [CompanionEventKind] = [.permission, .input, .backgroundWait]
        return statuses.compactMap { id, status -> CompanionAttentionItem? in
            guard let kind = kind(for: status) else { return nil }
            let names = redact ? (project: nil, title: nil) : describe(id)
            return CompanionAttentionItem(
                sessionID: id.uuidString,
                kind: kind,
                projectName: redact ? nil : clean(names.project),
                sessionTitle: redact ? nil : clean(names.title)
            )
        }
        .sorted {
            let lhs = order.firstIndex(of: $0.kind) ?? order.count
            let rhs = order.firstIndex(of: $1.kind) ?? order.count
            return lhs == rhs ? $0.sessionID < $1.sessionID : lhs < rhs
        }
    }

    /// Names are display text and nothing more: trimmed and bounded, so a
    /// session titled with a whole prompt does not ship that prompt.
    static func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let line = value.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.count > 80 ? String(trimmed.prefix(79)) + "…" : trimmed
    }
}
