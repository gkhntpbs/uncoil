import Foundation

// The watch's own preferences and bookkeeping — what the home screen shows,
// the alerts waiting on screen, the connection log, and when to ask watchOS
// for background time — kept pure and Foundation-only so the Mac's unit suite
// runs the same code the watch does.

// MARK: - Home layout

/// What the watch's home screen shows: which accounts' usage, and whether the
/// attention tiles and the latest event are on the overview.
///
/// Accounts are remembered by what is *hidden*, keyed by the report's stable
/// account id: an account the Mac starts reporting later is shown until the
/// user hides it.
struct CompanionWatchHomeLayout: Codable, Equatable, Sendable {
    var hiddenAccountIDs: Set<String> = []
    var showAttention = true
    var showLatestEvent = true

    init(hiddenAccountIDs: Set<String> = [], showAttention: Bool = true, showLatestEvent: Bool = true) {
        self.hiddenAccountIDs = hiddenAccountIDs
        self.showAttention = showAttention
        self.showLatestEvent = showLatestEvent
    }

    // Every key optional: a layout written by an older build still decodes.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hiddenAccountIDs = (try? c.decodeIfPresent(Set<String>.self, forKey: .hiddenAccountIDs)) ?? []
        showAttention = (try? c.decodeIfPresent(Bool.self, forKey: .showAttention)) ?? true
        showLatestEvent = (try? c.decodeIfPresent(Bool.self, forKey: .showLatestEvent)) ?? true
    }

    func isVisible(_ accountID: String) -> Bool {
        !hiddenAccountIDs.contains(accountID)
    }

    mutating func setVisible(_ accountID: String, _ visible: Bool) {
        if visible { hiddenAccountIDs.remove(accountID) } else { hiddenAccountIDs.insert(accountID) }
    }

    /// The accounts to show, in the Mac's order.
    func visibleAccounts(_ accounts: [CompanionUsageAccount]) -> [CompanionUsageAccount] {
        accounts.filter { isVisible($0.id) }
    }

    /// What the usage sections should say, given the report.
    func usageContent(_ report: CompanionUsageReport?) -> CompanionWatchUsageContent {
        guard let report, !report.accounts.isEmpty else { return .noFigures }
        let visible = visibleAccounts(report.accounts)
        return visible.isEmpty ? .allHidden(count: report.accounts.count) : .accounts(visible)
    }

    /// Ids of accounts no longer reported are dropped, so the stored set does
    /// not grow forever. Only called with a non-empty report: an empty one is
    /// a Mac that has not read anything yet, not one that lost every account.
    mutating func prune(keeping accounts: [CompanionUsageAccount]) {
        guard !accounts.isEmpty else { return }
        hiddenAccountIDs.formIntersection(accounts.map(\.id))
    }
}

enum CompanionWatchUsageContent: Equatable {
    /// Nothing read yet.
    case noFigures
    /// Every account is hidden in Settings.
    case allHidden(count: Int)
    case accounts([CompanionUsageAccount])
}

/// Where the layout lives: the watch's defaults.
struct CompanionWatchHomeLayoutStore {
    let key: String
    let defaults: UserDefaults

    init(key: String = "watch.homeLayout", defaults: UserDefaults = .standard) {
        self.key = key
        self.defaults = defaults
    }

    func load() -> CompanionWatchHomeLayout {
        guard let data = defaults.data(forKey: key),
              let layout = try? JSONDecoder().decode(CompanionWatchHomeLayout.self, from: data)
        else { return CompanionWatchHomeLayout() }
        return layout
    }

    func save(_ layout: CompanionWatchHomeLayout) {
        defaults.set(try? JSONEncoder().encode(layout), forKey: key)
    }
}

// MARK: - Alerts on screen

/// Events waiting to be shown full screen while the app is open.
///
/// The newest is on top; the rest are counted under it ("2 more") and come up
/// one by one as the top one is dismissed. A replay of an event already queued
/// is ignored, and the queue is bounded so a reconnect that replays a long
/// backlog does not leave the user dismissing cards for a minute.
struct CompanionAlertQueue: Equatable {
    static let capacity = 10

    /// Oldest first; the last one is on screen.
    private(set) var events: [CompanionEvent] = []

    var current: CompanionEvent? { events.last }
    /// How many more are waiting under the one on screen.
    var moreCount: Int { max(0, events.count - 1) }
    var isEmpty: Bool { events.isEmpty }

    mutating func push(_ event: CompanionEvent) {
        guard !events.contains(where: { $0.id == event.id }) else { return }
        events.append(event)
        events.sort { $0.ts < $1.ts }
        if events.count > Self.capacity { events.removeFirst(events.count - Self.capacity) }
    }

    /// Dismisses the one on screen; the next newest comes up.
    mutating func dismissCurrent() {
        guard !events.isEmpty else { return }
        events.removeLast()
    }

    mutating func remove(id: String) {
        events.removeAll { $0.id == id }
    }

    mutating func removeAll() {
        events.removeAll()
    }
}

// MARK: - Connection log

/// A small, bounded log of what the watch's connection did — connects,
/// disconnects and why, retries, the app going to and from the background —
/// kept on the watch and shown in its Settings.
///
/// Only what the caller writes goes in: the link writes addresses, states and
/// error descriptions, never a token or a signature. As a second guard a line
/// is cut to `maxLineLength`, and anything that looks like a signing header's
/// value is dropped.
struct CompanionConnectionLog: Codable, Equatable {
    struct Entry: Codable, Equatable, Identifiable {
        var id: UUID = UUID()
        var at: Date
        var text: String
    }

    static let capacity = 200
    static let maxLineLength = 240

    private(set) var entries: [Entry] = []

    mutating func append(_ text: String, at now: Date = Date()) {
        entries.append(Entry(at: now, text: Self.clean(text)))
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }

    mutating func removeAll() {
        entries.removeAll()
    }

    /// Newest first, for a list.
    var newestFirst: [Entry] { entries.reversed() }

    static func clean(_ text: String) -> String {
        var line = text.replacingOccurrences(of: "\n", with: " ")
        // Belt and braces: a header line or a bearer token is never logged on
        // purpose, so if one slipped into an error description it goes.
        for marker in ["Authorization", "Bearer ", CompanionSigning.signatureHeader] {
            if let range = line.range(of: marker, options: .caseInsensitive) {
                line = String(line[..<range.lowerBound]) + "[redacted]"
            }
        }
        if line.count > maxLineLength { line = String(line.prefix(maxLineLength - 1)) + "…" }
        return line
    }
}

// MARK: - Background time

/// Settings › In Background.
enum CompanionBackgroundMode: String, Codable, CaseIterable, Sendable {
    case smart
    case always
    case off

    /// The mode for a watch that stored only the old on/off switch: on (or
    /// never set) is Smart, off stays off.
    static func migrated(fromStayConnected stored: Bool?) -> CompanionBackgroundMode {
        stored == false ? .off : .smart
    }

    var title: String {
        switch self {
        case .smart: "Smart"
        case .always: "Always"
        case .off: "Off"
        }
    }
}

/// When to ask watchOS for background time (`WKExtendedRuntimeSession`, the
/// physical-therapy type: up to an hour, kept when the app leaves the screen).
///
/// A session can only be started while the app is active, and only one runs
/// at a time. So each time the app comes to the front it starts one if none
/// runs, and swaps a running one for a fresh hour once less than
/// `renewBelow` of it is left — raising the wrist regularly keeps the app
/// alive indefinitely, and an hour after the last look it stops.
enum CompanionBackgroundRuntimePlanner {
    enum Action: Equatable {
        /// Leave things as they are.
        case keep
        /// Start a session.
        case start
        /// End the running session and start a fresh one.
        case renew
        /// End the running session: switched off, or nothing to stay connected to.
        case stop
    }

    static let renewBelow: TimeInterval = 40 * 60
    /// Smart: the Mac counts as busy this long after it last was.
    static let busyWindow: TimeInterval = 10 * 60
    /// Smart: unreachable this long means away from the Mac.
    static let awayAfter: TimeInterval = 5 * 60
    /// Smart: under this battery level, no background time.
    static let lowBattery = 0.2

    /// Settings › In Background, with what the watch knows now. Returns the
    /// action and, for a stop, why — for the connection log.
    ///
    /// - Smart (default): background time only while it earns its keep —
    ///   started or renewed only while the Mac was busy in the last ten
    ///   minutes; ended when the Mac has been idle that long, unreachable
    ///   for five minutes, in Low Power Mode, or under 20 % battery. Raising
    ///   the wrist alone never renews it.
    /// - Always: the earlier behaviour, renewed on every look.
    /// - Off: never.
    static func decide(
        mode: CompanionBackgroundMode,
        paired: Bool,
        active: Bool,
        running: Bool,
        expiresAt: Date?,
        now: Date,
        macBusyAt: Date?,
        unreachableSince: Date?,
        lowPower: Bool,
        batteryLevel: Double?,
        renewBelow: TimeInterval = renewBelow
    ) -> (action: Action, reason: String?) {
        switch mode {
        case .off:
            return running ? (.stop, "switched off") : (.keep, nil)
        case .always:
            let action = decide(enabled: true, paired: paired, active: active, running: running,
                                expiresAt: expiresAt, now: now, renewBelow: renewBelow)
            return (action, action == .stop ? "not paired" : nil)
        case .smart:
            func stop(_ why: String) -> (Action, String?) { running ? (.stop, why) : (.keep, nil) }
            guard paired else { return stop("not paired") }
            if lowPower { return stop("Low Power Mode") }
            if let batteryLevel, batteryLevel >= 0, batteryLevel < lowBattery { return stop("battery under 20%") }
            if let unreachableSince, now.timeIntervalSince(unreachableSince) >= awayAfter {
                return stop("the Mac has been unreachable for 5 minutes")
            }
            guard let macBusyAt, now.timeIntervalSince(macBusyAt) < busyWindow else { return stop("the Mac is idle") }
            guard active else { return (.keep, nil) }
            guard running else { return (.start, nil) }
            if let expiresAt, expiresAt.timeIntervalSince(now) < renewBelow { return (.renew, nil) }
            return (.keep, nil)
        }
    }

    static func decide(
        enabled: Bool,
        paired: Bool,
        active: Bool,
        running: Bool,
        expiresAt: Date?,
        now: Date,
        renewBelow: TimeInterval = renewBelow
    ) -> Action {
        guard enabled, paired else { return running ? .stop : .keep }
        // Starting needs the app active; anything else waits for it.
        guard active else { return .keep }
        guard running else { return .start }
        if let expiresAt, expiresAt.timeIntervalSince(now) < renewBelow { return .renew }
        return .keep
    }
}
