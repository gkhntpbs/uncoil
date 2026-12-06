import Foundation

// The wire contract between Uncoil on the Mac and the Watch & iPhone companion.
//
// This file is compiled into the macOS app (and, because the helpers compile the
// whole `Shared/` directory, into them too — it is Foundation-only and inert
// there), and into the iPhone and Apple Watch targets of `Companion/project.yml`.
// One definition, so the two ends cannot drift apart.
//
// v1 started read-only: the companion can pair, read a snapshot of the sessions
// that want attention, and listen to an event stream. The few routes that act
// on the Mac — refresh usage, answer a permission request, send a preset reply —
// each arrive with their own entry in `CompanionStatus.capabilities`, so a
// client only offers what the Mac it talks to offers it. The two that reach a
// session are off on the Mac until the user turns them on, globally and per
// device, and the capability is listed only to a device that may use it.

/// Constants both ends agree on.
enum CompanionWire {
    /// Bonjour service type the Mac advertises while the bridge runs.
    static let serviceType = "_uncoil-watch._tcp"
    /// The protocol version, also published in the Bonjour TXT record.
    static let version = 1
    /// Ports the Mac tries, in order. A small fixed range keeps the manual
    /// host:port fallback guessable without being a single well-known port.
    static let portRange: ClosedRange<UInt16> = 7860...7869

    static let pairPath = "/v1/pair"
    static let eventsPath = "/v1/events"
    static let statusPath = "/v1/status"
    /// `POST` — the phone reports its watch and its own app state. Added after
    /// v1 shipped; a phone only sends it to a Mac whose `/v1/status` lists
    /// `capabilityPresence`, and a Mac never requires it.
    static let presencePath = "/v1/presence"
    /// `POST`, authenticated by a paired iPhone: issues a token for that
    /// iPhone's Apple Watch, so the watch can connect to the Mac itself without
    /// typing a pairing code. Only offered by a Mac whose `/v1/status` lists
    /// `capabilityWatchToken`.
    static let watchTokenPath = "/v1/devices/watch-token"
    /// `GET`, authenticated: how much of each account's limits is left
    /// (`CompanionUsageReport`). Only offered by a Mac whose `/v1/status`
    /// lists `capabilityUsage`; the same report is pushed on the event
    /// stream as a `usage` event whenever it changes.
    static let usagePath = "/v1/usage"
    /// `POST`, authenticated: refresh every account's usage now, within the
    /// Mac's own refresh policy. Answers `202` at once; the figures arrive as
    /// the next `usage` event. Only offered with `capabilityUsageRefresh`.
    static let usageRefreshPath = "/v1/usage/refresh"
    /// `POST /v1/permissions/{requestID}`, authenticated: allow or deny one
    /// pending permission request. Only offered with `capabilityPermissions`.
    static let permissionsPrefix = "/v1/permissions/"
    /// `POST /v1/sessions/{sessionID}/reply`, authenticated: send one of the
    /// Mac's preset replies to a session waiting for input. Only offered with
    /// `capabilityQuickReplies`.
    static let sessionsPrefix = "/v1/sessions/"
    static let replySuffix = "/reply"
    /// `GET`, authenticated: one request that does what a stream open does —
    /// the events after `Last-Event-ID`, the attention snapshot, and the
    /// usage report when it changed (`CompanionPollResponse`). What a watch
    /// uses while its screen is off. Only offered with `capabilityPoll`.
    static let pollPath = "/v1/poll"
    /// `POST`, authenticated: the device uploads its own connection log,
    /// because the user asked it to. Text only, bounded, appended to a log
    /// file on the Mac. Only offered with `capabilityDiagnostics`.
    static let diagnosticsPath = "/v1/diagnostics"

    /// The pairing code is six decimal digits.
    static let pairingCodeLength = 6

    /// What `CompanionStatus.capabilities` lists in v1.
    static let capabilityEvents = "events"
    static let capabilityStatus = "status"
    /// The Mac accepts `POST /v1/presence`.
    static let capabilityPresence = "presence"
    /// The Mac accepts `POST /v1/devices/watch-token`.
    static let capabilityWatchToken = "watchToken"
    /// The Mac answers `GET /v1/usage` and pushes `usage` events.
    static let capabilityUsage = "usage"
    /// The Mac accepts `POST /v1/usage/refresh`.
    static let capabilityUsageRefresh = "usageRefresh"
    /// This device may answer permission requests (`POST /v1/permissions/…`):
    /// the Mac's switch is on and this device was granted it.
    static let capabilityPermissions = "permissions"
    /// This device may send preset replies (`POST /v1/sessions/…/reply`).
    static let capabilityQuickReplies = "quickReplies"
    /// The Mac answers `GET /v1/poll`.
    static let capabilityPoll = "poll"
    /// The Mac writes `status` (and `usage`) frames at the start of a stream
    /// and a `status` frame whenever the attention snapshot changes, so a
    /// client need not read `/v1/status` around the stream.
    static let capabilityStatusFrames = "statusFrames"
    /// The Mac accepts `POST /v1/diagnostics`.
    static let capabilityDiagnostics = "diagnostics"

    /// Response header carrying the Mac's stable id (`CompanionStatus.macID`)
    /// on every bridge response, `401` included — so a phone can tell its Mac
    /// from another before it sends a token. Not a secret: Bonjour advertises it.
    static let macIDHeader = "X-Uncoil-Mac-ID"
    /// The Bonjour TXT key with the same id.
    static let txtMacIDKey = "id"
    /// Request header naming which client on the phone opens an event stream.
    /// The Mac keeps one stream per device and client, replacing the older one,
    /// so a stream left half-open by a network change never locks a phone out.
    static let clientHeader = "X-Uncoil-Client"
    /// The iPhone app itself.
    static let clientApp = "app"
    /// The iPhone's Local Push extension (background delivery on listed Wi-Fi).
    static let clientPushProvider = "pushProvider"
    /// The Apple Watch app, connected to the Mac directly.
    static let clientWatch = "watch"
    /// `GET /v1/poll`: the tag of the usage report the device already has;
    /// the answer leaves the report out while it still matches.
    static let usageTagHeader = "X-Uncoil-Usage-Tag"
    /// `GET /v1/poll`: the device's app state (`CompanionAppState` raw value),
    /// recorded as its presence.
    static let appStateHeader = "X-Uncoil-App-State"

    /// How often a connected phone repeats its presence report, in seconds.
    /// It also sends one on connect and whenever the watch's state changes.
    static let presenceInterval: TimeInterval = 60

    /// ISO-8601 with fractional seconds, both directions.
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(isoFormatter().string(from: date))
        }
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = isoFormatter().date(from: text) { return date }
            let plain = ISO8601DateFormatter()
            if let date = plain.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "not an ISO-8601 date: \(text)"
            )
        }
        return decoder
    }

    private static func isoFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }
}

/// What a companion event is about. Mirrors the attention events a session
/// can raise on the Mac, trimmed to the ones worth a tap on the wrist.
enum CompanionEventKind: String, Codable, CaseIterable, Sendable {
    case permission
    case input
    case turnDone
    case backgroundWait
    case problem
    /// "Send test notification" in the Mac's settings.
    case test
    /// A kind this build does not know — sent by a newer Mac. Never sent.
    case unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = CompanionEventKind(rawValue: raw) ?? .unknown
    }

    /// Plain-English headline, used by the companion apps.
    var headline: String {
        switch self {
        case .permission: "Waiting for permission"
        case .input: "Waiting for input"
        case .turnDone: "Turn done"
        case .backgroundWait: "Waiting on a background command"
        case .problem: "Something went wrong"
        case .test: "Test notification"
        case .unknown: "Uncoil"
        }
    }

    /// SF Symbol for lists on the phone and the watch.
    var symbolName: String {
        switch self {
        case .permission: "hand.raised.fill"
        case .input: "bubble.left.fill"
        case .turnDone: "checkmark.circle.fill"
        case .backgroundWait: "hourglass"
        case .problem: "exclamationmark.triangle.fill"
        case .test: "bell.fill"
        case .unknown: "circle"
        }
    }
}

/// One event on the stream. `projectName` and `sessionTitle` are absent when
/// the Mac's "Redact details" setting is on; nothing else about a session —
/// no command text, no transcript — ever leaves the Mac over this channel.
struct CompanionEvent: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var ts: Date
    var kind: CompanionEventKind
    var projectName: String?
    var sessionTitle: String?
    /// The Uncoil session the event is about. Absent only on a test event.
    var sessionID: String?

    init(
        id: String = UUID().uuidString,
        ts: Date,
        kind: CompanionEventKind,
        projectName: String? = nil,
        sessionTitle: String? = nil,
        sessionID: String?
    ) {
        self.id = id
        self.ts = ts
        self.kind = kind
        self.projectName = projectName
        self.sessionTitle = sessionTitle
        self.sessionID = sessionID
    }

    /// The second line of a notification: "project · session", or a generic
    /// line when the details were redacted.
    var detailLine: String {
        let parts = [projectName, sessionTitle].compactMap { $0 }.filter { !$0.isEmpty }
        if !parts.isEmpty { return parts.joined(separator: " · ") }
        return kind == .test ? "The bridge on your Mac can reach this device." : "A session in Uncoil wants you."
    }
}

/// What kind of device a pairing belongs to.
///
/// Absent from a pairing request sent by an older iPhone app, and from a
/// device saved by an older Mac — both mean an iPhone. A value this build
/// does not know also reads as an iPhone, the kind every older peer is.
enum CompanionDeviceKind: String, Codable, CaseIterable, Sendable {
    case iphone
    /// An Apple Watch that connects to the Mac itself.
    case watch

    init(from decoder: Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = raw.flatMap(CompanionDeviceKind.init(rawValue:)) ?? .iphone
    }
}

/// `POST /v1/pair` body.
struct CompanionPairRequest: Codable, Equatable, Sendable {
    var code: String
    var deviceName: String
    /// Which device is pairing. Absent (an older iPhone app) means an iPhone.
    var deviceKind: CompanionDeviceKind? = nil
}

/// `POST /v1/devices/watch-token` body. Both fields are optional; an empty
/// body asks for a watch named after the iPhone.
struct CompanionWatchTokenRequest: Codable, Equatable, Sendable {
    var deviceName: String? = nil
}

/// `POST /v1/pair` success. The token is shown exactly once; the Mac keeps only
/// its hash.
struct CompanionPairResponse: Codable, Equatable, Sendable {
    var token: String
    var deviceID: String
    var macName: String
    /// The Mac's stable id — what the phone recognises it by from now on,
    /// whatever its address. Absent from a Mac that predates it.
    var macID: String? = nil
    /// The Mac's Bonjour host name, e.g. `Studio.local`.
    var localHostName: String? = nil
}

/// One session that wants attention right now, in `GET /v1/status`.
struct CompanionAttentionItem: Codable, Equatable, Sendable {
    var sessionID: String
    var kind: CompanionEventKind
    var projectName: String?
    var sessionTitle: String?
    /// A permission request this device may answer: the id to post to
    /// `/v1/permissions/{requestID}`. Absent when the request can only be
    /// answered on the Mac (a terminal session asks in its own interface),
    /// or when this device may not answer requests at all. A random handle of
    /// the Mac's own, never the agent's id; it stops working once the request
    /// is answered or withdrawn.
    var requestID: String? = nil
    /// A session waiting for input that this device may send a preset reply
    /// to. Absent (or false) otherwise.
    var canReply: Bool? = nil
    /// With `requestID` only: what the agent asks to do, as the Mac's
    /// approval panel has it (the tool and its command), one sanitized line
    /// of at most 80 characters. Absent when the Mac has no such text or
    /// hides names.
    var requestSummary: String? = nil
}

/// `GET /v1/status` body.
struct CompanionStatus: Codable, Equatable, Sendable {
    var macName: String
    var serverTime: Date
    var attention: [CompanionAttentionItem]
    /// What this Mac offers. v1: `events`, `status`. A client gates any later
    /// feature (answering a request, say) on its name being present here.
    var capabilities: [String]
    /// The Mac's stable id. Absent from a Mac that predates it.
    var macID: String? = nil
    /// The Mac's Bonjour host name, e.g. `Studio.local`.
    var localHostName: String? = nil
    /// Sessions whose finished turn nobody has looked at yet on the Mac.
    /// Such a session is usually also in `attention` as waiting for input;
    /// a client that counts "done" apart from "input" subtracts these ids.
    /// Absent from a Mac that predates it.
    var doneSessionIDs: [String]? = nil
    /// The replies this device may send, defined on the Mac. Absent unless
    /// `capabilities` lists `quickReplies`.
    var quickReplies: [CompanionQuickReplyPreset]? = nil
    /// The Mac's current IPv4 addresses on Wi-Fi and Ethernet. A device keeps
    /// them as hints, so a Mac with two interfaces on one network is found on
    /// either. Absent from a Mac that predates it.
    var addresses: [String]? = nil
    /// Whether anything is happening on the Mac. Absent from a Mac that
    /// predates it.
    var activity: CompanionActivity? = nil
}

/// How busy the Mac is: what a watch sizes its polling and its background
/// time by.
struct CompanionActivity: Codable, Equatable, Sendable {
    /// Agent sessions working right now (thinking, running a tool, waiting
    /// on sub-agents or a background command).
    var runningSessions: Int
    /// When a session was last working or a permission request was waiting.
    /// Nil when nothing has happened since Uncoil started.
    var lastActiveAt: Date?
}

/// One event in a poll answer, with the id it would have had on the stream.
struct CompanionPollEvent: Codable, Equatable, Sendable {
    var id: String
    var event: CompanionEvent
}

/// `GET /v1/poll` body.
struct CompanionPollResponse: Codable, Equatable, Sendable {
    /// Events after the `Last-Event-ID` the device sent, oldest first.
    var events: [CompanionPollEvent]
    /// The id to send next time. Present even when `events` is empty, so a
    /// device without one starts from now instead of replaying the ring.
    var lastEventID: String?
    var status: CompanionStatus
    /// Absent while the device's `usageTag` still matches.
    var usage: CompanionUsageReport?
    var usageTag: String?
    /// When the Mac suggests asking again, in seconds. The device clamps it.
    var nextPollSeconds: Int
}

/// `POST /v1/diagnostics` body.
struct CompanionDiagnosticsUpload: Codable, Equatable, Sendable {
    /// Log lines, newline separated. Never a token or a signature: the
    /// device's log never holds one.
    var text: String
}

// MARK: - Actions

/// One reply a device may send, as the Mac defines it. The device sends the
/// id; the text it stands for is the Mac's and is never taken from the wire.
struct CompanionQuickReplyPreset: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var text: String
}

/// What a device answers a permission request with.
enum CompanionPermissionDecision: String, Codable, CaseIterable, Sendable {
    case allow
    case deny
}

/// `POST /v1/permissions/{requestID}` body.
struct CompanionPermissionAnswer: Codable, Equatable, Sendable {
    var decision: CompanionPermissionDecision
    /// Fresh per request (`CompanionNonce.make()`); the Mac refuses one it has
    /// seen before, so a repeated request cannot act twice.
    var nonce: String
}

/// `POST /v1/sessions/{sessionID}/reply` body.
struct CompanionQuickReplyRequest: Codable, Equatable, Sendable {
    var presetID: String
    var nonce: String
}

/// The answer to an accepted action.
struct CompanionActionResponse: Codable, Equatable, Sendable {
    /// `answered` (a permission request), `sent` (a reply), `refreshing`
    /// (usage).
    var state: String
    var decision: CompanionPermissionDecision? = nil
    /// For `refreshing`: how many accounts are being read. Zero when every
    /// account was refreshed moments ago, is backing off after failures, or
    /// waits for the user to sign in again on the Mac.
    var accounts: Int? = nil
}

/// The single-use value an action request carries.
enum CompanionNonce {
    /// 24 random bytes, base64url without padding.
    static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<24).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// base64url, 22 to 128 characters: at least 128 bits, and bounded.
    static func isValid(_ value: String) -> Bool {
        (22...128).contains(value.count) && value.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
        }
    }
}

/// The phone's own app, as iOS reports it, in a presence report.
enum CompanionAppState: String, Codable, CaseIterable, Sendable {
    case active
    case inactive
    case background
    /// Sent by the iPhone's Local Push extension, not the app: background
    /// delivery on a listed Wi-Fi network is running. It knows nothing about
    /// the watch, so its watch fields are always absent.
    case pushProvider
    /// Sent by the Apple Watch app, which is connected to the Mac itself and
    /// open on the wrist. Its watch fields are absent: it is the watch.
    case watchDirect
    /// A value this build does not know — sent by a newer phone.
    case unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = CompanionAppState(rawValue: raw) ?? .unknown
    }
}

/// `POST /v1/presence` body: what the iPhone knows about its Apple Watch.
///
/// Every watch field is optional, and `nil` means "the phone does not know"
/// (its WatchConnectivity session is not activated yet, say) — which the Mac
/// shows as unknown rather than as a missing watch. The decoder is lenient for
/// the same reason a newer phone may add fields: a missing or mistyped field is
/// unknown, not a failed request.
struct CompanionPresence: Codable, Equatable, Sendable {
    /// An Apple Watch is paired with this iPhone.
    var watchPaired: Bool?
    /// The Uncoil watch app is installed on that watch.
    var watchAppInstalled: Bool?
    /// The watch app is reachable right now (in practice: open on the wrist).
    var watchReachable: Bool?
    var appState: CompanionAppState

    init(
        watchPaired: Bool?,
        watchAppInstalled: Bool?,
        watchReachable: Bool?,
        appState: CompanionAppState
    ) {
        self.watchPaired = watchPaired
        self.watchAppInstalled = watchAppInstalled
        self.watchReachable = watchReachable
        self.appState = appState
    }

    private enum CodingKeys: String, CodingKey {
        case watchPaired, watchAppInstalled, watchReachable, appState
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        watchPaired = (try? c.decodeIfPresent(Bool.self, forKey: .watchPaired)) ?? nil
        watchAppInstalled = (try? c.decodeIfPresent(Bool.self, forKey: .watchAppInstalled)) ?? nil
        watchReachable = (try? c.decodeIfPresent(Bool.self, forKey: .watchReachable)) ?? nil
        appState = (try? c.decodeIfPresent(CompanionAppState.self, forKey: .appState)) ?? .unknown
    }
}

/// What the iPhone hands to its watch over WatchConnectivity: where the Mac
/// is, and — when the iPhone asked the Mac for one — the watch's own token.
///
/// Without a token the watch only learns the address and asks for the
/// pairing code. WatchConnectivity is end-to-end encrypted between a phone and
/// its paired watch; the token is never put in the application context, which
/// persists, only in a message or a user-info transfer.
struct CompanionWatchHandoff: Codable, Equatable, Sendable {
    var macID: String?
    var macName: String
    var host: String
    var port: UInt16
    var localHostName: String?
    /// The watch's own token and device id, from `POST /v1/devices/watch-token`.
    var token: String? = nil
    var deviceID: String? = nil

    /// WatchConnectivity payload keys.
    static let endpointKey = "macEndpoint"
    static let pairingKey = "watchPairing"
}

/// Body of every error response.
struct CompanionErrorBody: Codable, Equatable, Sendable {
    var error: String
}

// MARK: - Server-Sent Events

/// Formatting and parsing of the `text/event-stream` framing, shared so the
/// Mac's writer and the phone's reader are tested against each other.
enum CompanionSSE {
    /// The event name used for companion events.
    static let eventName = "attention"
    /// The event name of a usage report (`CompanionUsageReport`). Sent
    /// without an id: it is state, not an event, so it never moves a
    /// client's `Last-Event-ID` and is never replayed. A client that does not
    /// know the name skips the frame.
    static let usageEventName = "usage"
    /// The event name of an attention snapshot (`CompanionStatus`), sent by
    /// a Mac that lists `capabilityStatusFrames`. State, like `usage`: no id,
    /// never replayed.
    static let statusEventName = "status"

    /// One SSE frame. Every line of `data` becomes its own `data:` line, so a
    /// payload with a newline cannot end the frame early or inject a field.
    static func frame(id: String? = nil, event: String? = nil, data: String) -> String {
        var out = ""
        if let id { out += "id: \(sanitizedField(id))\n" }
        if let event { out += "event: \(sanitizedField(event))\n" }
        let lines = data.split(separator: "\n", omittingEmptySubsequences: false)
        for line in lines {
            out += "data: \(line.replacingOccurrences(of: "\r", with: ""))\n"
        }
        return out + "\n"
    }

    /// A comment line — what the heartbeat sends. Ignored by every reader.
    static func comment(_ text: String) -> String {
        ": \(sanitizedField(text))\n\n"
    }

    /// The reconnection delay the client should use, in milliseconds.
    static func retry(milliseconds: Int) -> String {
        "retry: \(milliseconds)\n\n"
    }

    private static func sanitizedField(_ value: String) -> String {
        value.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
    }

    /// A parsed frame.
    struct Message: Equatable, Sendable {
        var id: String?
        var event: String?
        var data: String
    }

    /// Incremental line-based parser, fed one line at a time (without the
    /// line terminator). Returns a message when a blank line ends one.
    struct Parser: Sendable {
        private var id: String?
        private var event: String?
        private var data: [String] = []
        /// The last id seen, carried across messages as the spec requires.
        private(set) var lastEventID: String?

        init() {}

        mutating func feed(line rawLine: String) -> Message? {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.isEmpty {
                defer { id = nil; event = nil; data = [] }
                guard !data.isEmpty else { return nil }
                if let id { lastEventID = id }
                return Message(id: id, event: event, data: data.joined(separator: "\n"))
            }
            if line.hasPrefix(":") { return nil }
            let field: Substring
            var value: Substring
            if let colon = line.firstIndex(of: ":") {
                field = line[..<colon]
                value = line[line.index(after: colon)...]
                if value.hasPrefix(" ") { value = value.dropFirst() }
            } else {
                field = Substring(line)
                value = ""
            }
            switch field {
            case "id": id = String(value)
            case "event": event = String(value)
            case "data": data.append(String(value))
            default: break
            }
            return nil
        }
    }
}

// MARK: - Usage

/// Which of an account's limits a window is.
enum CompanionUsageWindowKind: String, Codable, CaseIterable, Sendable {
    /// The short window: a five-hour session block.
    case session
    /// The long window: a week.
    case weekly
    /// Anything else: a model-scoped weekly limit, a per-model quota.
    case other

    init(from decoder: Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = raw.flatMap(CompanionUsageWindowKind.init(rawValue:)) ?? .other
    }
}

/// One limit of one account, in `GET /v1/usage`.
struct CompanionUsageWindow: Codable, Equatable, Sendable {
    var kind: CompanionUsageWindowKind
    /// The provider's own name for it, e.g. "Weekly limit · Opus".
    var title: String
    /// 0–100. The remainder is derived, never sent twice.
    var usedPercent: Double
    var resetsAt: Date?
    /// The provider's words when it gave no instant ("Resets 3:00pm").
    var resetNote: String?

    init(kind: CompanionUsageWindowKind, title: String, usedPercent: Double, resetsAt: Date? = nil, resetNote: String? = nil) {
        self.kind = kind
        self.title = title
        self.usedPercent = min(100, max(0, usedPercent.isNaN ? 100 : usedPercent))
        self.resetsAt = resetsAt
        self.resetNote = resetNote
    }

    var remainingPercent: Double { 100 - usedPercent }
}

/// Why an account has no figures. Codes, so each end words them itself;
/// one this build does not know reads as `.unreadable`.
enum CompanionUsageUnavailable: String, Codable, CaseIterable, Sendable {
    case notSignedIn
    case signInAgain
    case noLimits
    case notReported
    case unreadable
    case needsApproval

    init(from decoder: Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = raw.flatMap(CompanionUsageUnavailable.init(rawValue:)) ?? .unreadable
    }

    /// A few words, for the watch.
    var shortText: String {
        switch self {
        case .notSignedIn: "Not signed in"
        case .signInAgain: "Sign in again"
        case .noLimits: "No limits on this plan"
        case .notReported: "Not reported"
        case .unreadable: "Could not be read"
        case .needsApproval: "Needs approval on the Mac"
        }
    }
}

/// One account of one provider, in `GET /v1/usage`.
///
/// No email, no organisation, no token, no path: an account is named by the
/// name it has in Uncoil's own account list, and not even that when the Mac's
/// "Redact details" setting is on.
struct CompanionUsageAccount: Codable, Equatable, Identifiable, Sendable {
    /// Opaque and stable across reports, so a list can follow a row.
    var id: String
    /// `claude`, `codex`, `antigravity`, `gemini`, … — an unknown one is
    /// shown by `providerName`.
    var provider: String
    /// "Claude", "Codex".
    var providerName: String
    /// The account's name in Uncoil. Absent for the provider's only account,
    /// and whenever names are redacted.
    var accountName: String?
    /// The plan, e.g. "Max". Absent when redacted or not reported.
    var plan: String?
    /// Session first, then weekly, then the rest.
    var windows: [CompanionUsageWindow]
    /// The provider refuses the account whatever the windows say.
    var limitReached: Bool
    /// The last refresh failed; these are the previous figures.
    var stale: Bool
    /// When the figures were read.
    var updatedAt: Date
    var unavailable: CompanionUsageUnavailable?
    /// Read off a CLI's screen rather than from an API.
    var bestEffort: Bool

    init(
        id: String,
        provider: String,
        providerName: String,
        accountName: String? = nil,
        plan: String? = nil,
        windows: [CompanionUsageWindow],
        limitReached: Bool = false,
        stale: Bool = false,
        updatedAt: Date,
        unavailable: CompanionUsageUnavailable? = nil,
        bestEffort: Bool = false
    ) {
        self.id = id
        self.provider = provider
        self.providerName = providerName
        self.accountName = accountName
        self.plan = plan
        self.windows = windows
        self.limitReached = limitReached
        self.stale = stale
        self.updatedAt = updatedAt
        self.unavailable = unavailable
        self.bestEffort = bestEffort
    }

    private enum CodingKeys: String, CodingKey {
        case id, provider, providerName, accountName, plan, windows, limitReached, stale, updatedAt, unavailable, bestEffort
    }

    /// Lenient where a newer Mac might differ: a missing flag is false, an
    /// unreadable window list is empty.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        provider = try c.decode(String.self, forKey: .provider)
        providerName = (try? c.decodeIfPresent(String.self, forKey: .providerName)) ?? provider
        accountName = (try? c.decodeIfPresent(String.self, forKey: .accountName)) ?? nil
        plan = (try? c.decodeIfPresent(String.self, forKey: .plan)) ?? nil
        windows = (try? c.decodeIfPresent([CompanionUsageWindow].self, forKey: .windows)) ?? []
        limitReached = (try? c.decodeIfPresent(Bool.self, forKey: .limitReached)) ?? false
        stale = (try? c.decodeIfPresent(Bool.self, forKey: .stale)) ?? false
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        unavailable = (try? c.decodeIfPresent(CompanionUsageUnavailable.self, forKey: .unavailable)) ?? nil
        bestEffort = (try? c.decodeIfPresent(Bool.self, forKey: .bestEffort)) ?? false
    }

    /// The window that binds first — what a single gauge shows.
    var tightestWindow: CompanionUsageWindow? {
        windows.min { $0.remainingPercent < $1.remainingPercent }
    }

    func window(_ kind: CompanionUsageWindowKind) -> CompanionUsageWindow? {
        windows.first { $0.kind == kind }
    }

    /// "Claude", or "Claude · Work" when there is an account name.
    var displayName: String {
        guard let accountName, !accountName.isEmpty else { return providerName }
        return "\(providerName) · \(accountName)"
    }
}

/// `GET /v1/usage` body, and the data of a `usage` event.
struct CompanionUsageReport: Codable, Equatable, Sendable {
    var generatedAt: Date
    var accounts: [CompanionUsageAccount]
}
