import Foundation

/// One structured event delivered by an agent's hook.
///
/// Claude Code writes a JSON object to the hook's stdin and names the event
/// inside it; the uncoil-hook helper forwards it verbatim as one line over the
/// Unix socket. Hermes writes a differently-shaped object and names the event
/// only by which config key the command sits under, so the helper stamps the
/// name (and the working directory, which Hermes does not send) before
/// forwarding. Both arrive here as the same seven kinds — the mapping from
/// Hermes' own event names lives in `HermesHookInstaller.managedEvents`.
struct HookEvent {
    enum Kind: String {
        case sessionStart = "SessionStart"
        case userPromptSubmit = "UserPromptSubmit"
        case preToolUse = "PreToolUse"
        case postToolUse = "PostToolUse"
        case notification = "Notification"
        case stop = "Stop"
        case subagentStart = "SubagentStart"
        case subagentStop = "SubagentStop"
        case sessionEnd = "SessionEnd"
        /// Antigravity CLI: a model invocation is about to start / has ended.
        case preInvocation = "PreInvocation"
        case postInvocation = "PostInvocation"
    }

    /// The provider that sent it, when the helper was told. nil is Claude
    /// Code's (or Hermes') path, which predates the argument.
    let provider: AgentProvider?
    /// Antigravity's `Stop` says whether the agent is fully idle, or still
    /// has background work running.
    let fullyIdle: Bool?
    let transcriptPath: String?

    let kind: Kind
    let sessionID: String?
    let cwd: String?
    let toolName: String?
    let message: String?
    /// Claude Code's `notification_type` on a `Notification` event
    /// (`permission_prompt`, `idle_prompt`, …), when the build sends one.
    let notificationType: String?
    let prompt: String?
    /// Reported by the agent when its payload carries it. Claude Code does not
    /// send these on every event and older builds send neither, so both stay
    /// optional and the UI falls back to what the session was launched with.
    let model: String?
    let permissionMode: String?
    /// Which sub-agent a `SubagentStart` / `SubagentStop` is about.
    let agentID: String?

    init?(jsonLine: Data) {
        guard
            let object = try? JSONSerialization.jsonObject(with: jsonLine) as? [String: Any],
            let name = object["hook_event_name"] as? String,
            let kind = Kind(rawValue: name)
        else { return nil }
        let provider = (object["uncoil_provider"] as? String).flatMap(AgentProvider.init(rawValue:))
        if provider == .antigravity {
            self.init(antigravity: object, kind: kind)
            return
        }
        // The invocation events are Antigravity's alone; a payload that names
        // one without saying where it came from is not one Uncoil can place.
        if kind == .preInvocation || kind == .postInvocation { return nil }
        self.init(standard: object, kind: kind, provider: provider)
    }

    /// Claude Code's payload (and Hermes', stamped by the helper): snake_case.
    private init(standard object: [String: Any], kind: Kind, provider: AgentProvider?) {
        self.provider = provider
        fullyIdle = nil
        transcriptPath = object["transcript_path"] as? String
        self.kind = kind
        sessionID = object["session_id"] as? String
        cwd = object["cwd"] as? String
        toolName = object["tool_name"] as? String
        message = object["message"] as? String
        notificationType = object["notification_type"] as? String
        // `prompt` is Claude Code's name for it, `user_message` is Hermes'.
        // This is what names a session after the first thing asked of it, so a
        // provider whose key was not read here would keep "new session" forever.
        prompt = object["prompt"] as? String ?? object["user_message"] as? String
        model = object["model"] as? String
        permissionMode = object["permission_mode"] as? String
        agentID = object["agent_id"] as? String
    }

    /// Antigravity CLI's payload: camelCase, with the conversation id where
    /// Claude Code puts its session id. Mapped field by field onto the same
    /// event, so the reducer reads one shape — and Claude Code's path above
    /// is not touched.
    ///
    /// `workspacePaths` names the folder the conversation works in; the helper
    /// also stamps its own working directory as `cwd`, which is the session's,
    /// and that wins because it is what Uncoil launched.
    private init(antigravity object: [String: Any], kind: Kind) {
        self.kind = kind
        provider = .antigravity
        sessionID = object["conversationId"] as? String
        let workspace = (object["workspacePaths"] as? [String])?.first
        cwd = (object["cwd"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? workspace
        toolName = object["toolName"] as? String
            ?? (object["tool"] as? [String: Any])?["name"] as? String
            ?? object["matcher"] as? String
        message = object["message"] as? String
        notificationType = nil
        prompt = kind == .preInvocation ? object["lastUserInput"] as? String : nil
        model = object["modelName"] as? String
        permissionMode = nil
        agentID = nil
        fullyIdle = object["fullyIdle"] as? Bool
        transcriptPath = object["transcriptPath"] as? String
    }
}

/// Whether a Claude Code `Notification` is positive evidence that the agent
/// sits at its plain input prompt — the only state a reply from a device may
/// be typed into.
///
/// The sidebar classifies notifications by the words in them ("permission",
/// "waiting"), which is fine for showing attention and not enough for typing:
/// any notification that happens to say "waiting" would pass. Here only the
/// notification Claude Code sends when it is idle at its prompt counts — its
/// `idle_prompt` type, or, from a build that sends no type, its exact
/// message. Anything else is ambiguous, and ambiguous is no.
enum ClaudeInputPromptEvidence {
    static let idlePromptType = "idle_prompt"
    static let idlePromptMessage = "claude is waiting for your input"

    static func isPlainInputPrompt(message: String?, type: String?) -> Bool {
        if let type { return type == idlePromptType }
        guard let message else { return false }
        return message.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == idlePromptMessage
    }
}
