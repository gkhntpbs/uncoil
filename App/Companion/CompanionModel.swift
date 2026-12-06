import Foundation

/// The companion settings kept in `settings.json`. The paired devices are not
/// here — they live in `CompanionDeviceStore`'s own file.
struct CompanionSettings: Codable, Equatable, Sendable {
    /// Whether the bridge runs at all. Off until the user turns it on.
    var enabled = false
    /// Leave project and session names out of everything sent to a device.
    var redactDetails = false
    /// Whether a paired device may answer permission requests. Off by
    /// default; each device also needs its own grant in the device list.
    var allowPermissionAnswers = false
    /// Whether a paired device may send one of `quickReplies` to a session
    /// waiting for input. Off by default; each device also needs its grant.
    var allowQuickReplies = false
    /// The replies a device may send. Only these: a device names one by id
    /// and never sends text of its own.
    var quickReplies: [CompanionQuickReply] = CompanionQuickReply.defaults
    /// Usage accounts never sent to a device, by the report's account id
    /// (`CompanionUsageMapper.accountID`). Kept as what is *hidden*, so an
    /// account added later is sent until it is hidden here. Sorted, so the
    /// settings file does not churn.
    var hiddenUsageAccounts: [String] = []

    init(
        enabled: Bool = false,
        redactDetails: Bool = false,
        allowPermissionAnswers: Bool = false,
        allowQuickReplies: Bool = false,
        quickReplies: [CompanionQuickReply] = CompanionQuickReply.defaults,
        hiddenUsageAccounts: [String] = []
    ) {
        self.enabled = enabled
        self.redactDetails = redactDetails
        self.allowPermissionAnswers = allowPermissionAnswers
        self.allowQuickReplies = allowQuickReplies
        self.quickReplies = quickReplies
        self.hiddenUsageAccounts = Self.normalized(hiddenUsageAccounts)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, redactDetails, allowPermissionAnswers, allowQuickReplies, quickReplies, hiddenUsageAccounts
    }

    /// Lenient: a missing or mistyped field takes its default rather than
    /// failing the whole settings file. A reply that is not a valid preset is
    /// dropped on the way in, so a hand-edited file cannot smuggle one past
    /// the editor's rules.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        redactDetails = (try? c.decodeIfPresent(Bool.self, forKey: .redactDetails)) ?? false
        allowPermissionAnswers = (try? c.decodeIfPresent(Bool.self, forKey: .allowPermissionAnswers)) ?? false
        allowQuickReplies = (try? c.decodeIfPresent(Bool.self, forKey: .allowQuickReplies)) ?? false
        if let saved = try? c.decodeIfPresent([CompanionQuickReply].self, forKey: .quickReplies) {
            quickReplies = CompanionQuickReply.validated(saved)
        } else {
            quickReplies = CompanionQuickReply.defaults
        }
        hiddenUsageAccounts = Self.normalized(
            (try? c.decodeIfPresent([String].self, forKey: .hiddenUsageAccounts)) ?? [])
    }

    /// Whether an account's usage is sent to paired devices.
    func sendsUsage(of accountID: String) -> Bool {
        !hiddenUsageAccounts.contains(accountID)
    }

    mutating func setSendsUsage(of accountID: String, _ sends: Bool) {
        var hidden = Set(hiddenUsageAccounts)
        if sends { hidden.remove(accountID) } else { hidden.insert(accountID) }
        hiddenUsageAccounts = Self.normalized(Array(hidden))
    }

    /// Unique, non-empty, sorted.
    private static func normalized(_ ids: [String]) -> [String] {
        Set(ids.filter { !$0.isEmpty }).sorted()
    }

    /// The presets as a device sees them, only the valid ones.
    var quickReplyPresets: [CompanionQuickReplyPreset] {
        CompanionQuickReply.validated(quickReplies).map { CompanionQuickReplyPreset(id: $0.id, text: $0.text) }
    }
}

/// One preset reply, edited in Settings › Watch & iPhone.
struct CompanionQuickReply: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var text: String

    /// The longest reply: a word or a short phrase, never a prompt.
    static let maxLength = 40
    /// How many presets a device is offered.
    static let maxCount = 8

    static let defaults: [CompanionQuickReply] = [
        CompanionQuickReply(id: "continue", text: "continue"),
        CompanionQuickReply(id: "yes", text: "yes"),
        CompanionQuickReply(id: "no", text: "no"),
        CompanionQuickReply(id: "stop", text: "stop"),
    ]

    /// At most this many Unicode scalars: `maxLength` counts what a person
    /// sees, and one visible character can carry any number of scalars.
    static let maxScalars = 80
    /// At most this many combining marks on one character. Real scripts
    /// stack two or three; a pile of them is a rendering attack, not a reply.
    static let maxMarksPerCharacter = 4

    /// The text as it may be sent, or nil: trimmed, one line, no control or
    /// format characters, at most `maxLength` characters and `maxScalars`
    /// scalars, no character buried under combining marks, not empty.
    static func sanitize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= maxLength, trimmed.unicodeScalars.count <= maxScalars else { return nil }
        let marks: Set<Unicode.GeneralCategory> = [.nonspacingMark, .spacingMark, .enclosingMark]
        guard !trimmed.contains(where: { character in
            character.unicodeScalars.filter { marks.contains($0.properties.generalCategory) }.count > maxMarksPerCharacter
        }) else { return nil }
        let refused: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator,
                                                     .surrogate, .privateUse, .unassigned]
        guard !trimmed.unicodeScalars.contains(where: { refused.contains($0.properties.generalCategory) }) else {
            return nil
        }
        return trimmed
    }

    /// Ids are what a device sends: short, URL-safe.
    static func isValidID(_ id: String) -> Bool {
        (1...40).contains(id.count) && id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_"
        }
    }

    /// Valid presets only, ids unique, at most `maxCount`.
    static func validated(_ list: [CompanionQuickReply]) -> [CompanionQuickReply] {
        var seen = Set<String>()
        var result: [CompanionQuickReply] = []
        for reply in list {
            guard isValidID(reply.id), !seen.contains(reply.id), let text = sanitize(reply.text) else { continue }
            seen.insert(reply.id)
            result.append(CompanionQuickReply(id: reply.id, text: text))
            if result.count == maxCount { break }
        }
        return result
    }

    /// A new preset with a fresh id.
    static func make(_ text: String) -> CompanionQuickReply? {
        guard let clean = sanitize(text) else { return nil }
        return CompanionQuickReply(id: String(UUID().uuidString.prefix(8)).lowercased(), text: clean)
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
    /// A session doing work right now, for the Mac's activity.
    static func isWorking(_ status: AgentSessionStatus) -> Bool {
        switch status {
        case .thinking, .running, .waitingForSubagents, .waitingForBackground: true
        default: false
        }
    }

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
