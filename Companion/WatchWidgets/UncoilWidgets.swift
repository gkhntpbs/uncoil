import AppIntents
import SwiftUI
import WidgetKit

// The Uncoil complications: how much of an account's limit is left, and how
// many sessions wait on you. Everything comes from the snapshot the watch app
// writes into the App Group (`CompanionWidgetSnapshot`); the widget never
// talks to the Mac. How old that snapshot is decides what is drawn: dimmed
// with its time after 20 minutes, blank after two hours.

@main
struct UncoilWidgets: WidgetBundle {
    var body: some Widget {
        UncoilLimitsWidget()
    }
}

// MARK: - Configuration: which account

/// An account the complication can show, from the last snapshot.
struct WidgetAccountEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Account"
    static var defaultQuery = WidgetAccountQuery()

    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct WidgetAccountQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetAccountEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [WidgetAccountEntity] {
        WidgetData.load()?.accounts.map { WidgetAccountEntity(id: $0.id, name: $0.label) } ?? []
    }
}

/// The complication's one setting. No account means the most constrained
/// one, whichever it is at the moment.
struct SelectAccountIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Account"
    static var description = IntentDescription("Which account's limit the complication shows.")

    @Parameter(title: "Account")
    var account: WidgetAccountEntity?

    init() {}

    init(account: WidgetAccountEntity?) {
        self.account = account
    }
}

// MARK: - Timeline

enum WidgetData {
    static func load() -> CompanionWidgetSnapshot? {
        CompanionWidgetSnapshot.containerFile().flatMap(CompanionWidgetSnapshot.read(from:))
    }
}

struct UncoilEntry: TimelineEntry {
    var date: Date
    var snapshot: CompanionWidgetSnapshot?
    var accountID: String?
    var relevance: TimelineEntryRelevance?

    var ring: CompanionWidgetSnapshot.Ring? { snapshot?.ring(for: accountID) }
    var freshness: CompanionWidgetSnapshot.Freshness { snapshot?.freshness(at: date) ?? .stale }
}

struct UncoilProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> UncoilEntry {
        UncoilEntry(date: Date(), snapshot: CompanionWidgetSnapshot(
            generatedAt: Date(), macReachable: true,
            accounts: [CompanionWidgetSnapshot.Ring(id: "placeholder", label: "Claude", provider: "claude",
                                                    providerName: "Claude", remainingPercent: 62, resetsAt: nil,
                                                    limitReached: false, stale: false)],
            attention: CompanionWidgetSnapshot.Counts(permission: 0, input: 2, done: 0)
        ))
    }

    func snapshot(for configuration: SelectAccountIntent, in context: Context) async -> UncoilEntry {
        context.isPreview ? placeholder(in: context) : entry(at: Date(), snapshot: WidgetData.load(), account: configuration.account?.id)
    }

    func timeline(for configuration: SelectAccountIntent, in context: Context) async -> Timeline<UncoilEntry> {
        let now = Date()
        let snapshot = WidgetData.load()
        let dates = snapshot?.timelineDates(now: now) ?? [now]
        let entries = dates.map { entry(at: $0, snapshot: snapshot, account: configuration.account?.id) }
        // The app reloads the timeline when it learns something new; past
        // the last boundary there is nothing left to change by itself.
        return Timeline(entries: entries, policy: .never)
    }

    /// One per account, plus the most constrained: on watchOS the face
    /// editor offers these, not a form.
    func recommendations() -> [AppIntentRecommendation<SelectAccountIntent>] {
        var list = [AppIntentRecommendation(intent: SelectAccountIntent(), description: "Tightest limit")]
        for ring in WidgetData.load()?.accounts ?? [] {
            list.append(AppIntentRecommendation(
                intent: SelectAccountIntent(account: WidgetAccountEntity(id: ring.id, name: ring.label)),
                description: Text(ring.label)))
        }
        return list
    }

    private func entry(at date: Date, snapshot: CompanionWidgetSnapshot?, account: String?) -> UncoilEntry {
        let score = snapshot?.relevanceScore(for: account, at: date) ?? 0
        return UncoilEntry(date: date, snapshot: snapshot, accountID: account,
                           relevance: TimelineEntryRelevance(score: Float(score)))
    }
}

// MARK: - Widget

struct UncoilLimitsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: CompanionWidgetSnapshot.widgetKind, intent: SelectAccountIntent.self,
                               provider: UncoilProvider()) { entry in
            UncoilWidgetView(entry: entry)
        }
        .configurationDisplayName("Uncoil")
        .description("How much of a limit is left, and what is waiting on you.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct UncoilWidgetView: View {
    let entry: UncoilEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .widgetURL(entry.snapshot.map { $0.attention.total > 0 } == true
                       ? CompanionWidgetSnapshot.eventsURL : CompanionWidgetSnapshot.limitsURL)
            .containerBackground(for: .widget) { Color.clear }
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular: UncoilCircularView(entry: entry)
        case .accessoryCorner: UncoilCornerView(entry: entry)
        case .accessoryRectangular: UncoilRectangularView(entry: entry)
        default: UncoilInlineView(entry: entry)
        }
    }
}

// MARK: - Families

enum WidgetStyle {
    static func color(provider: String) -> Color {
        switch provider {
        case "claude": Color(red: 0.85, green: 0.47, blue: 0.34)
        case "codex": Color(red: 0.35, green: 0.75, blue: 0.62)
        case "gemini": Color(red: 0.42, green: 0.55, blue: 0.95)
        default: Color(red: 0.6, green: 0.6, blue: 0.65)
        }
    }

    /// The figure to show, or nil when there is none to trust.
    static func percent(_ entry: UncoilEntry) -> Int? {
        guard entry.freshness != .stale, let ring = entry.ring else { return nil }
        if ring.limitReached { return 0 }
        return ring.remainingPercent
    }

    static func waiting(_ entry: UncoilEntry) -> Int {
        guard entry.freshness != .stale else { return 0 }
        return entry.snapshot?.attention.total ?? 0
    }

    static func updated(_ entry: UncoilEntry) -> String? {
        guard entry.freshness == .aging, let at = entry.snapshot?.generatedAt else { return nil }
        return at.formatted(date: .omitted, time: .shortened)
    }
}

struct UncoilCircularView: View {
    let entry: UncoilEntry

    var body: some View {
        let percent = WidgetStyle.percent(entry)
        let waiting = WidgetStyle.waiting(entry)
        Gauge(value: Double(percent ?? 0), in: 0...100) {
            Text("Uncoil")
        } currentValueLabel: {
            if waiting > 0 {
                Text("\(waiting)")
                    .privacySensitive()
            } else if let percent {
                Text("\(percent)")
                    .privacySensitive()
            } else {
                Text("—")
            }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .tint(entry.ring.map { WidgetStyle.color(provider: $0.provider) } ?? .gray)
        .opacity(entry.freshness == .fresh ? 1 : 0.5)
        .widgetAccentable()
    }
}

struct UncoilCornerView: View {
    let entry: UncoilEntry

    var body: some View {
        let percent = WidgetStyle.percent(entry)
        let waiting = WidgetStyle.waiting(entry)
        Image(systemName: waiting > 0 ? "bell.fill" : "gauge.with.dots.needle.50percent")
            .font(.title3)
            .widgetAccentable()
            .widgetLabel {
                Gauge(value: Double(percent ?? 0), in: 0...100) {
                    Text("Left")
                } currentValueLabel: {
                    Text(label(percent: percent, waiting: waiting))
                } minimumValueLabel: {
                    Text("")
                } maximumValueLabel: {
                    Text("")
                }
                .tint(entry.ring.map { WidgetStyle.color(provider: $0.provider) } ?? .gray)
                .privacySensitive()
            }
            .opacity(entry.freshness == .fresh ? 1 : 0.5)
    }

    private func label(percent: Int?, waiting: Int) -> String {
        let left = percent.map { "\($0)%" } ?? "—"
        return waiting > 0 ? "\(left) · \(waiting)" : left
    }
}

struct UncoilRectangularView: View {
    let entry: UncoilEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if entry.freshness == .stale || entry.snapshot == nil {
                Text("Uncoil")
                    .font(.headline)
                Text(entry.snapshot == nil ? "Open Uncoil to set up" : "Not updated for 2 hours")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(rows) { ring in
                    HStack(spacing: 4) {
                        Text(ring.label)
                            .font(.caption2)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Text(ring.limitReached ? "0%" : ring.remainingPercent.map { "\($0)%" } ?? "—")
                            .font(.caption2.monospacedDigit())
                            .privacySensitive()
                    }
                    ProgressView(value: Double(ring.limitReached ? 0 : ring.remainingPercent ?? 0), total: 100)
                        .tint(WidgetStyle.color(provider: ring.provider))
                        .widgetAccentable()
                }
                footer
            }
        }
        .opacity(entry.freshness == .aging ? 0.6 : 1)
    }

    /// The chosen account first, then the most constrained of the rest.
    private var rows: [CompanionWidgetSnapshot.Ring] {
        guard let snapshot = entry.snapshot else { return [] }
        var list = snapshot.accounts.sorted { ($0.remainingPercent ?? 101) < ($1.remainingPercent ?? 101) }
        if let chosen = entry.ring, let index = list.firstIndex(where: { $0.id == chosen.id }) {
            list.insert(list.remove(at: index), at: 0)
        }
        let room = WidgetStyle.waiting(entry) > 0 || WidgetStyle.updated(entry) != nil ? 2 : 3
        return Array(list.prefix(room))
    }

    @ViewBuilder private var footer: some View {
        let waiting = WidgetStyle.waiting(entry)
        if let updated = WidgetStyle.updated(entry) {
            Text("Updated \(updated)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else if waiting > 0 {
            Text("\(waiting) waiting")
                .font(.caption2.weight(.semibold))
                .privacySensitive()
        }
    }
}

struct UncoilInlineView: View {
    let entry: UncoilEntry

    var body: some View {
        let percent = WidgetStyle.percent(entry)
        let waiting = WidgetStyle.waiting(entry)
        if entry.freshness == .stale {
            Text("Uncoil —")
        } else if waiting > 0 {
            Text("Uncoil \(percent.map { "\($0)%" } ?? "—") · \(waiting) waiting")
                .privacySensitive()
        } else {
            Text("Uncoil \(percent.map { "\($0)% left" } ?? "—")")
                .privacySensitive()
        }
    }
}
