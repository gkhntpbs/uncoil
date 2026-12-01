import Foundation

// The wire contract between Uncoil on the Mac and the Watch & iPhone companion.
//
// This file is compiled into the macOS app (and, because the helpers compile the
// whole `Shared/` directory, into them too — it is Foundation-only and inert
// there), and into the iPhone and Apple Watch targets of `Companion/project.yml`.
// One definition, so the two ends cannot drift apart.
//
// v1 is deliberately narrow: the companion can pair, read a snapshot of the
// sessions that want attention, and listen to an event stream. It has no route
// that changes anything on the Mac. Answering a permission request from the
// wrist is a later stage; it will arrive as a new route and a new entry in
// `CompanionStatus.capabilities`, so a client can tell whether the Mac it talks
// to offers it.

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

    /// The pairing code is six decimal digits.
    static let pairingCodeLength = 6

    /// What `CompanionStatus.capabilities` lists in v1.
    static let capabilityEvents = "events"
    static let capabilityStatus = "status"
    /// The Mac accepts `POST /v1/presence`.
    static let capabilityPresence = "presence"
    /// The Mac accepts `POST /v1/devices/watch-token`.
    static let capabilityWatchToken = "watchToken"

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
