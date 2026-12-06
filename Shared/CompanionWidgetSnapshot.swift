import Foundation

// What the watch's complications show, written by the watch app into its App
// Group and read by the widget extension.
//
// The widget never talks to the Mac: a timeline provider gets a short,
// unpredictable runtime, no background time, and would need the signing token
// in a second process. So its figures are "as of the last time the app ran",
// and how old they are is part of what it shows — the timeline itself dims
// the figures after 20 minutes and blanks them after two hours, without the
// app being woken.
//
// Self-contained (Foundation only): the widget extension compiles this one
// file. Mapping the wire types into it is `CompanionWidgetSnapshotBuilder`.

struct CompanionWidgetSnapshot: Codable, Equatable, Sendable {
    static let currentSchema = 1
    /// The App Group the app and the widget share. Someone building with
    /// their own team changes it together with the bundle ids.
    static let appGroup = "group.com.gokhantopbas.uncoil.companion.watch"
    static let fileName = "widget-snapshot.json"
    /// The widget kind, for reloads.
    static let widgetKind = "UncoilLimits"
    /// `widgetURL` targets, read by the app's `onOpenURL`.
    static let limitsURL = URL(string: "uncoil-watch://limits")!
    static let eventsURL = URL(string: "uncoil-watch://events")!

    /// Older than this, the figures are shown dimmed with their time.
    static let agingAfter: TimeInterval = 20 * 60
    /// Older than this, they are not shown at all.
    static let staleAfter: TimeInterval = 2 * 60 * 60

    /// One account's tightest limit.
    struct Ring: Codable, Equatable, Identifiable, Sendable {
        var id: String
        /// "Claude", or "Claude · Work" unless names are hidden.
        var label: String
        /// `claude`, `codex`, … for the colour.
        var provider: String
        /// "Claude": always safe to show.
        var providerName: String
        /// Whole percent left of the tightest window; nil without figures.
        var remainingPercent: Int?
        var resetsAt: Date?
        var limitReached: Bool
        /// The Mac's last read failed; these are older figures.
        var stale: Bool
    }

    struct Counts: Codable, Equatable, Sendable {
        var permission = 0
        var input = 0
        var done = 0

        /// What is waiting on the user.
        var total: Int { permission + input + done }
    }

    enum Freshness: Equatable, Sendable {
        case fresh
        case aging
        case stale
    }

    var schema = currentSchema
    var generatedAt: Date
    /// The app was connected to the Mac when it wrote this.
    var macReachable: Bool
    var accounts: [Ring]
    var attention: Counts

    func freshness(at now: Date) -> Freshness {
        let age = now.timeIntervalSince(generatedAt)
        if age > Self.staleAfter { return .stale }
        if age > Self.agingAfter { return .aging }
        return .fresh
    }

    /// The account a complication shows: the chosen one if it is still
    /// there, else the most constrained — least left, a reached limit first.
    func ring(for accountID: String?) -> Ring? {
        if let accountID, let chosen = accounts.first(where: { $0.id == accountID }) { return chosen }
        return mostConstrained
    }

    var mostConstrained: Ring? {
        accounts.min { lhs, rhs in
            if lhs.limitReached != rhs.limitReached { return lhs.limitReached }
            return (lhs.remainingPercent ?? 101) < (rhs.remainingPercent ?? 101)
        }
    }

    /// When the timeline should change by itself: now, each reset of a shown
    /// window, and the aging and stale boundaries — sorted, from now on.
    func timelineDates(now: Date) -> [Date] {
        var dates: Set<Date> = [now]
        for date in accounts.compactMap(\.resetsAt) where date > now { dates.insert(date) }
        for boundary in [generatedAt.addingTimeInterval(Self.agingAfter), generatedAt.addingTimeInterval(Self.staleAfter)]
            where boundary > now {
            dates.insert(boundary)
        }
        return dates.sorted()
    }

    /// How much the Smart Stack should want to show this, 0–100: high for a
    /// permission or input waiting, a reached limit, or little left.
    func relevanceScore(for accountID: String?, at now: Date) -> Double {
        guard freshness(at: now) != .stale else { return 0 }
        if attention.permission > 0 { return 100 }
        if attention.input > 0 { return 80 }
        guard let ring = ring(for: accountID) else { return attention.done > 0 ? 40 : 0 }
        if ring.limitReached { return 90 }
        if let left = ring.remainingPercent, left < 15 { return 70 }
        return attention.done > 0 ? 40 : 10
    }

    /// The snapshot without its timestamp: what a complication would draw.
    var rendered: CompanionWidgetSnapshot {
        var copy = self
        copy.generatedAt = Date(timeIntervalSince1970: 0)
        return copy
    }

    // MARK: Storage

    func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    static func decode(_ data: Data) -> CompanionWidgetSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let snapshot = try? decoder.decode(CompanionWidgetSnapshot.self, from: data),
              snapshot.schema == currentSchema else { return nil }
        return snapshot
    }

    /// Where the file lives: the App Group's container, or nil when the
    /// group is not provisioned (then there is simply no complication data).
    static func containerFile(appGroup: String = appGroup) -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent(fileName)
    }

    /// Replaces the file in one step: a reader never sees half a snapshot.
    func write(to url: URL) throws {
        guard let data = encoded() else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url, options: [.atomic])
    }

    static func read(from url: URL) -> CompanionWidgetSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)
    }
}

/// When the app should ask WidgetKit to reload the complication.
///
/// A reload is a budget, not a right: watchOS grants a few dozen a day to a
/// complication on the active face. So: only when what it draws changed;
/// while the app is on screen (not counted by WidgetKit) at most once a
/// minute; otherwise at most every 15 minutes, plus up to four extra an hour
/// when something starts or stops waiting on the user — and never more than
/// `dailyCap` counted reloads in 24 hours. A change refused now is compared
/// again on the next write, so it lands as soon as the budget allows.
struct CompanionWidgetReloadPolicy: Codable, Equatable, Sendable {
    static let activeGap: TimeInterval = 60
    static let backgroundGap: TimeInterval = 15 * 60
    static let extraPerHour = 4
    static let dailyCap = 60
    /// An unchanged snapshot is reloaded this long after the last, so a
    /// complication whose figures are still current does not dim at 20 min.
    static let freshnessRefresh: TimeInterval = 15 * 60

    /// What the last reload drew.
    private(set) var reloaded: CompanionWidgetSnapshot?
    private(set) var lastReloadAt: Date?
    /// Counted reloads in the last 24 hours, and which were extras.
    private(set) var counted: [Date] = []
    private(set) var extras: [Date] = []

    init() {}

    /// Decides, and records the reload when it says yes.
    mutating func shouldReload(_ next: CompanionWidgetSnapshot, appActive: Bool, now: Date) -> Bool {
        // Unchanged, unless the drawn figures are about to read as aging
        // while the app knows they are current.
        let refreshes = reloaded.map { next.generatedAt.timeIntervalSince($0.generatedAt) >= Self.freshnessRefresh } ?? true
        guard reloaded?.rendered != next.rendered || refreshes else { return false }
        counted.removeAll { now.timeIntervalSince($0) >= 24 * 3600 || $0 > now }
        extras.removeAll { now.timeIntervalSince($0) >= 3600 || $0 > now }
        let since = lastReloadAt.map { now.timeIntervalSince($0) } ?? .infinity
        if appActive {
            guard since >= Self.activeGap || since < 0 else { return false }
            record(next, at: now, counted: false, extra: false)
            return true
        }
        guard counted.count < Self.dailyCap else { return false }
        if since >= Self.backgroundGap || since < 0 {
            record(next, at: now, counted: true, extra: false)
            return true
        }
        let crossed = (reloaded?.attention.total ?? 0 == 0) != (next.attention.total == 0)
        if crossed, extras.count < Self.extraPerHour {
            record(next, at: now, counted: true, extra: true)
            return true
        }
        return false
    }

    private mutating func record(_ snapshot: CompanionWidgetSnapshot, at now: Date, counted isCounted: Bool, extra: Bool) {
        reloaded = snapshot
        lastReloadAt = now
        if isCounted { counted.append(now) }
        if extra { extras.append(now) }
    }
}
