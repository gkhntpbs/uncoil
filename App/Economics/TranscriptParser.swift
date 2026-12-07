import Foundation

/// What reading a piece of a transcript produced.
struct TranscriptOutput: Equatable {
    var activity: [ImportedActivity] = []
    var usage: [TokenUsageRecord] = []

    var isEmpty: Bool { activity.isEmpty && usage.isEmpty }

    /// Marks every usage record with the account it was read for.
    mutating func stamp(account: String?) {
        guard let account else { return }
        for index in usage.indices { usage[index].account = account }
    }
}

/// Where a transcript was left off, so the next read starts there.
///
/// Transcripts only grow, so a byte offset is enough. The stretch of agent
/// work still in progress at the end of the last read is kept here too: it is
/// written once it is over, and not before.
struct TranscriptState: Codable, Equatable {
    var offset: UInt64 = 0
    /// The file size at the last read; smaller now means it was replaced.
    var size: UInt64 = 0
    var cwd: String?
    var model: String?
    var burstStart: Date?
    var burstLast: Date?
    var burstModel: String?
    /// Codex: the file has per-response usage records, so its running
    /// `token_count` events are not counted a second time.
    var hasUsageRecords = false
    var lastTotalTokens: Int?
}

/// Turns timestamps into stretches of agent work.
///
/// A transcript says when the agent produced something, not when it was busy.
/// Events closer together than `gap` are taken as one stretch of work; a
/// longer silence ends it. Ten minutes covers a long build or test run
/// between two tool results without counting an afternoon away as work.
enum TranscriptBursts {
    static let gap: TimeInterval = 600

    /// Adds an agent event; returns a finished stretch if this one started a new one.
    static func agent(_ at: Date, model: String?, state: inout TranscriptState) -> DateInterval? {
        let finished = closeIfStale(before: at, state: &state)
        if state.burstStart == nil {
            state.burstStart = at
            state.burstLast = at
        } else if let last = state.burstLast, at > last {
            state.burstLast = at
        }
        if let model { state.burstModel = model }
        return finished
    }

    /// A prompt starts the agent's work if it was not already working.
    static func prompt(_ at: Date, state: inout TranscriptState) -> DateInterval? {
        let finished = closeIfStale(before: at, state: &state)
        if state.burstStart == nil {
            state.burstStart = at
            state.burstLast = at
        }
        return finished
    }

    /// Ends the open stretch if nothing has happened for `gap` by `now`.
    static func flush(now: Date, state: inout TranscriptState) -> DateInterval? {
        closeIfStale(before: now, state: &state)
    }

    private static func closeIfStale(before at: Date, state: inout TranscriptState) -> DateInterval? {
        guard let start = state.burstStart, let last = state.burstLast,
              at.timeIntervalSince(last) > gap else { return nil }
        state.burstStart = nil
        state.burstLast = nil
        return last > start ? DateInterval(start: start, end: last) : nil
    }
}

/// Reads transcript lines into activity and token usage. One parser per
/// format; both are pure, so the tests feed them lines directly.
protocol TranscriptFormat {
    static var provider: AgentProvider { get }
    /// `key` names the transcript; every id derived from it is stable.
    /// `countsTime` is false for sub-agent transcripts: their tokens are real
    /// cost, but their time already shows as the parent waiting on them.
    static func consume(_ line: Substring, key: String, countsTime: Bool, state: inout TranscriptState, into output: inout TranscriptOutput)
}

extension TranscriptFormat {
    static func emit(_ interval: DateInterval?, key: String, state: TranscriptState, into output: inout TranscriptOutput) {
        guard let interval, let cwd = state.cwd else { return }
        output.activity.append(ImportedActivity(
            id: .stable("\(provider.rawValue)|\(cwd)|agent|\(EconomicsDatabase.ms(interval.start))"),
            kind: .agent, provider: provider, model: state.burstModel ?? state.model, cwd: cwd,
            start: interval.start, end: interval.end
        ))
    }

    static func emitPrompt(_ at: Date, key: String, state: TranscriptState, into output: inout TranscriptOutput) {
        guard let cwd = state.cwd else { return }
        output.activity.append(ImportedActivity(
            id: .stable("\(provider.rawValue)|\(cwd)|prompt|\(EconomicsDatabase.ms(at))"),
            kind: .prompt, provider: provider, cwd: cwd, start: at, end: at
        ))
    }

    /// Closes the stretch in progress if it has been quiet long enough.
    static func finish(key: String, now: Date, state: inout TranscriptState, into output: inout TranscriptOutput) {
        emit(TranscriptBursts.flush(now: now, state: &state), key: key, state: state, into: &output)
    }
}

enum TranscriptTime {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    static func parse(_ text: String?) -> Date? {
        guard let text else { return nil }
        return fractional.date(from: text) ?? plain.date(from: text)
    }
}

private func object(_ line: Substring) -> [String: Any]? {
    guard let data = line.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

private func int(_ value: Any?) -> Int {
    (value as? NSNumber)?.intValue ?? 0
}

// MARK: - Claude Code

/// `~/.claude/projects/<folder>/<session>.jsonl`: one JSON object per line.
/// Assistant lines carry the model and the response's `usage`; a response
/// split over several lines repeats the same message id and the same usage,
/// so the id makes it count once.
enum ClaudeTranscript: TranscriptFormat {
    static let provider: AgentProvider = .claude

    static func consume(_ line: Substring, key: String, countsTime: Bool, state: inout TranscriptState, into output: inout TranscriptOutput) {
        // Most lines are bookkeeping; only these two kinds matter.
        let isAssistant = line.contains("\"type\":\"assistant\"")
        guard isAssistant || line.contains("\"type\":\"user\"") else { return }
        guard let entry = object(line), let type = entry["type"] as? String,
              let at = TranscriptTime.parse(entry["timestamp"] as? String) else { return }
        if let cwd = entry["cwd"] as? String, !cwd.isEmpty { state.cwd = cwd }
        let message = entry["message"] as? [String: Any] ?? [:]

        switch type {
        case "assistant":
            let model = message["model"] as? String
            if let model, model != "<synthetic>" { state.model = model }
            if countsTime {
                emit(TranscriptBursts.agent(at, model: state.model, state: &state), key: key, state: state, into: &output)
            }
            guard let usage = message["usage"] as? [String: Any], let model, model != "<synthetic>",
                  let messageID = message["id"] as? String, let cwd = state.cwd else { return }
            let creation = usage["cache_creation"] as? [String: Any]
            let written = int(usage["cache_creation_input_tokens"])
            let written1h = int(creation?["ephemeral_1h_input_tokens"])
            let written5m = creation == nil ? written : int(creation?["ephemeral_5m_input_tokens"])
            let server = usage["server_tool_use"] as? [String: Any]
            output.usage.append(TokenUsageRecord(
                id: .stable("claude|\(messageID)|\(entry["requestId"] as? String ?? "")"),
                at: at, provider: .claude, model: model, cwd: cwd,
                inputTokens: int(usage["input_tokens"]),
                outputTokens: int(usage["output_tokens"]),
                cacheReadTokens: int(usage["cache_read_input_tokens"]),
                cacheWrite5mTokens: written5m,
                cacheWrite1hTokens: written1h,
                webSearches: int(server?["web_search_requests"]),
                isFast: (usage["speed"] as? String) == "fast",
                isUSOnly: (usage["inference_geo"] as? String) == "us"
            ))

        case "user":
            guard countsTime else { return }
            if isPrompt(entry, message: message) {
                emit(TranscriptBursts.prompt(at, state: &state), key: key, state: state, into: &output)
                emitPrompt(at, key: key, state: state, into: &output)
            } else {
                // A tool result: the agent's tool finished, which is work.
                emit(TranscriptBursts.agent(at, model: nil, state: &state), key: key, state: state, into: &output)
            }

        default:
            return
        }
    }

    /// Something the user wrote — not a tool result, not text Claude Code
    /// injected on its own (command echoes, notifications, reminders).
    static func isPrompt(_ entry: [String: Any], message: [String: Any]) -> Bool {
        if entry["isMeta"] as? Bool == true || entry["isSidechain"] as? Bool == true { return false }
        if entry["isCompactSummary"] as? Bool == true { return false }
        let text: String
        if let content = message["content"] as? String {
            text = content
        } else if let blocks = message["content"] as? [[String: Any]] {
            if blocks.contains(where: { $0["type"] as? String == "tool_result" }) { return false }
            guard let first = blocks.first(where: { $0["type"] as? String == "text" }),
                  let value = first["text"] as? String else { return false }
            text = value
        } else {
            return false
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        for injected in ["<local-command", "<command-", "<task-notification", "<system-reminder", "[Request interrupted"] where trimmed.hasPrefix(injected) {
            return false
        }
        return true
    }
}

// MARK: - Codex

/// `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`. Every line starts with
/// its timestamp; the bulky ones (`response_item`) are only activity, so they
/// are read without being decoded.
enum CodexTranscript: TranscriptFormat {
    static let provider: AgentProvider = .codex

    static func consume(_ line: Substring, key: String, countsTime: Bool, state: inout TranscriptState, into output: inout TranscriptOutput) {
        let head = line.prefix(120)
        if head.contains("\"type\":\"response_item\"") {
            guard countsTime, let at = leadingTimestamp(line) else { return }
            emit(TranscriptBursts.agent(at, model: state.model, state: &state), key: key, state: state, into: &output)
            return
        }
        guard let entry = object(line), let type = entry["type"] as? String,
              let at = TranscriptTime.parse(entry["timestamp"] as? String) else { return }
        let payload = entry["payload"] as? [String: Any] ?? [:]

        switch type {
        case "session_meta", "turn_context":
            if let cwd = payload["cwd"] as? String, !cwd.isEmpty { state.cwd = cwd }
            if let model = payload["model"] as? String, !model.isEmpty { state.model = model }

        case "token_usage_record":
            state.hasUsageRecords = true
            if countsTime {
                emit(TranscriptBursts.agent(at, model: state.model, state: &state), key: key, state: state, into: &output)
            }
            guard let usage = payload["usage"] as? [String: Any] else { return }
            // A response id is unique on its own; a resumed session that
            // copies old lines then adds nothing.
            let id: UUID = (payload["response_id"] as? String).map { .stable("codex|\($0)") }
                ?? .stable("codex|\(key)|\(EconomicsDatabase.ms(at))")
            record(usage, id: id, at: at, state: state, into: &output)

        case "event_msg":
            switch payload["type"] as? String {
            case "thread_settings_applied":
                if let settings = payload["thread_settings"] as? [String: Any],
                   let model = settings["model"] as? String, !model.isEmpty {
                    state.model = model
                }
            case "token_count":
                if countsTime {
                    emit(TranscriptBursts.agent(at, model: state.model, state: &state), key: key, state: state, into: &output)
                }
                guard !state.hasUsageRecords,
                      let info = payload["info"] as? [String: Any],
                      let last = info["last_token_usage"] as? [String: Any] else { return }
                let total = int((info["total_token_usage"] as? [String: Any])?["total_tokens"])
                // The same count is announced more than once.
                guard total != state.lastTotalTokens else { return }
                state.lastTotalTokens = total
                record(last, id: .stable("codex|\(key)|total|\(total)"), at: at, state: state, into: &output)
            case "user_message":
                prompt(at, key: key, countsTime: countsTime, state: &state, into: &output)
            case "item_completed":
                let item = payload["item"] as? [String: Any]
                if item?["type"] as? String == "UserMessage" {
                    prompt(at, key: key, countsTime: countsTime, state: &state, into: &output)
                } else if countsTime {
                    emit(TranscriptBursts.agent(at, model: state.model, state: &state), key: key, state: state, into: &output)
                }
            case "task_started", "task_complete":
                if countsTime {
                    emit(TranscriptBursts.agent(at, model: state.model, state: &state), key: key, state: state, into: &output)
                }
            default:
                return
            }

        default:
            return
        }
    }

    private static func prompt(_ at: Date, key: String, countsTime: Bool, state: inout TranscriptState, into output: inout TranscriptOutput) {
        guard countsTime else { return }
        emit(TranscriptBursts.prompt(at, state: &state), key: key, state: state, into: &output)
        emitPrompt(at, key: key, state: state, into: &output)
    }

    /// OpenAI counts cached tokens inside `input_tokens`; split them out.
    private static func record(_ usage: [String: Any], id: UUID, at: Date, state: TranscriptState, into output: inout TranscriptOutput) {
        guard let model = state.model, let cwd = state.cwd else { return }
        let input = int(usage["input_tokens"])
        let cached = int(usage["cached_input_tokens"])
        let written = int(usage["cache_write_input_tokens"])
        output.usage.append(TokenUsageRecord(
            id: id, at: at, provider: .codex, model: model, cwd: cwd,
            inputTokens: max(0, input - cached - written),
            outputTokens: int(usage["output_tokens"]),
            cacheReadTokens: cached,
            cacheWrite5mTokens: written
        ))
    }

    /// `{"timestamp":"…",` — read without decoding the rest of the line.
    static func leadingTimestamp(_ line: Substring) -> Date? {
        let marker = "{\"timestamp\":\""
        guard line.hasPrefix(marker) else { return nil }
        let rest = line.dropFirst(marker.count)
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return TranscriptTime.parse(String(rest[..<end]))
    }
}
