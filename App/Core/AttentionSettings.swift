import Foundation

// MARK: - Triggers

/// What a session can want attention for.
///
/// Four of these follow a session's status and last as long as it does; the
/// other three are moments — a notification-worthy event — that last until the
/// session is acknowledged. Rules are keyed by trigger, never by provider, so
/// they apply to every kind of session; what differs between providers is which
/// triggers they can reach at all (see `AttentionCoverage`).
enum AttentionTrigger: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The agent is asking to use a tool.
    case permission
    /// The agent finished its turn and is waiting for a message.
    case input
    /// A turn ended (an event, not a state).
    case turnDone
    /// The turn ended but a command the agent started is still running.
    case backgroundWait
    /// The agent's turn ended but sub-agents it started are still working.
    case subagentWait
    /// A runtime error, a failing test, a dropped login.
    case problem
    /// Anything else a notification was raised for and nobody looked at.
    case unread

    var id: String { rawValue }

    var title: String {
        switch self {
        case .permission: String(localized: "Permission requests")
        case .input: String(localized: "Waiting for a reply")
        case .turnDone: String(localized: "Turn done")
        case .backgroundWait: String(localized: "Background command running")
        case .subagentWait: String(localized: "Sub-agents working")
        case .problem: String(localized: "Problems")
        case .unread: String(localized: "Other unread events")
        }
    }

    var detail: String {
        switch self {
        case .permission:
            String(localized: "The agent stopped to ask before using a tool. Never cleared by looking — only by answering.")
        case .input:
            String(localized: "The agent finished and waits for your next message.")
        case .turnDone:
            String(localized: "A turn finished while you were elsewhere.")
        case .backgroundWait:
            String(localized: "The turn is over but a command it started is still running.")
        case .subagentWait:
            String(localized: "The agent's own turn is over; sub-agents it started are still working.")
        case .problem:
            String(localized: "A runtime error, a failing test or a dropped connection.")
        case .unread:
            String(localized: "Task results, merges, logins and quota events nobody has looked at.")
        }
    }

    /// The trigger a status raises on its own, while the session stays in it.
    static func forStatus(_ status: AgentSessionStatus) -> AttentionTrigger? {
        switch status {
        case .waitingForPermission: .permission
        case .waitingForInput: .input
        case .waitingForBackground: .backgroundWait
        case .waitingForSubagents: .subagentWait
        case .unknown, .idle, .thinking, .running, .completed, .suspended, .hibernated, .terminated: nil
        }
    }

    /// The trigger a notification event marks a session with.
    static func forEvent(_ event: NotificationEvent) -> AttentionTrigger {
        switch event {
        case .permission: .permission
        case .input: .input
        case .turnCompleted: .turnDone
        case .backgroundWait: .backgroundWait
        case .problem: .problem
        case .taskCompleted, .mergeReady, .loginRequired, .unusedQuota: .unread
        }
    }

    /// The notification event this trigger corresponds to, when there is
    /// exactly one — the trigger table offers that event's channels inline.
    var notificationEvent: NotificationEvent? {
        switch self {
        case .permission: .permission
        case .input: .input
        case .turnDone: .turnCompleted
        case .backgroundWait: .backgroundWait
        case .problem: .problem
        case .subagentWait, .unread: nil
        }
    }

    /// Only a provider that reports its status can ever reach these.
    var needsStatusReporting: Bool {
        switch self {
        case .permission, .input, .backgroundWait, .subagentWait: true
        case .turnDone, .problem, .unread: false
        }
    }

    /// Ordering when several apply at once, and for the animation budget.
    var defaultPriority: Int {
        switch self {
        case .permission: 60
        case .problem: 50
        case .input: 40
        case .turnDone: 30
        case .unread: 20
        case .backgroundWait: 10
        case .subagentWait: 5
        }
    }
}

// MARK: - Small value types

/// How a session's status orb is drawn while a trigger applies.
enum AttentionOrbStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The status's own orb.
    case status
    /// The calm "finished" orb — for people to whom a finished turn is not news.
    case calm
    /// No orb at all (the space stays, so the row does not shift).
    case hidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .status: String(localized: "Status dot")
        case .calm: String(localized: "Calm dot")
        case .hidden: String(localized: "Hidden")
        }
    }
}

/// A palette colour an indicator can borrow, so a theme change carries it.
enum AttentionThemeToken: String, Codable, CaseIterable, Identifiable, Sendable {
    case highlight, warn, ok, info, danger, accent, text

    var id: String { rawValue }

    var title: String {
        switch self {
        case .highlight: String(localized: "Highlight")
        case .warn: String(localized: "Warning")
        case .ok: String(localized: "Success")
        case .info: String(localized: "Info")
        case .danger: String(localized: "Danger")
        case .accent: String(localized: "Accent")
        case .text: String(localized: "Text")
        }
    }
}

/// The colour of one trigger's indicator.
///
/// Encoded as one string — `status`, `token:<name>`, `#RRGGBB` — so a preset
/// file stays readable and a value from a later build falls back to `status`
/// instead of failing the whole settings group.
enum AttentionColor: Equatable, Hashable, Sendable, Codable {
    /// The status's own colour, the same one the orb uses.
    case status
    case token(AttentionThemeToken)
    /// sRGB, 0xRRGGBB.
    case custom(UInt32)

    var encoded: String {
        switch self {
        case .status: "status"
        case .token(let token): "token:\(token.rawValue)"
        case .custom(let hex): String(format: "#%06X", hex & 0xFFFFFF)
        }
    }

    init(encoded raw: String) {
        if raw.hasPrefix("token:"), let token = AttentionThemeToken(rawValue: String(raw.dropFirst(6))) {
            self = .token(token)
        } else if raw.hasPrefix("#"), raw.count == 7, let hex = UInt32(raw.dropFirst(), radix: 16) {
            self = .custom(hex)
        } else {
            self = .status
        }
    }

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "status"
        self.init(encoded: raw)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(encoded)
    }
}

/// How a marked row is drawn.
enum AttentionIndicatorKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case border
    case wash
    case borderAndWash
    case leadingBar
    case dot
    case glow
    /// No row decoration; the orb (and VoiceOver) carry the state.
    case none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .border: String(localized: "Border")
        case .wash: String(localized: "Wash")
        case .borderAndWash: String(localized: "Border and wash")
        case .leadingBar: String(localized: "Leading bar")
        case .dot: String(localized: "Dot")
        case .glow: String(localized: "Inner glow")
        case .none: String(localized: "None")
        }
    }
}

enum AttentionCurve: String, Codable, CaseIterable, Identifiable, Sendable {
    /// A breath.
    case easeInOut
    /// A steady ramp up and down.
    case linear
    /// A true blink: on for half the period, off for the other half.
    case step

    var id: String { rawValue }

    var title: String {
        switch self {
        case .easeInOut: String(localized: "Breathe")
        case .linear: String(localized: "Linear")
        case .step: String(localized: "Blink")
        }
    }
}

/// When a mark stops moving and holds solid.
enum AttentionStopAfter: Equatable, Hashable, Sendable, Codable {
    case never
    case cycles(Int)
    case seconds(Double)

    static let cycleRange = 1...100
    static let secondsRange: ClosedRange<Double> = 1...600

    var encoded: String {
        switch self {
        case .never: "never"
        case .cycles(let count): "cycles:\(count)"
        case .seconds(let seconds): "seconds:\(seconds)"
        }
    }

    init(encoded raw: String) {
        let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
        switch (parts.first, parts.count == 2 ? parts[1] : nil) {
        case ("cycles", let value?):
            self = Int(value).map { .cycles($0.clamped(to: Self.cycleRange)) } ?? .never
        case ("seconds", let value?):
            self = Double(value).map { .seconds($0.clamped(to: Self.secondsRange)) } ?? .never
        default:
            self = .never
        }
    }

    init(from decoder: Decoder) throws {
        self.init(encoded: (try? decoder.singleValueContainer().decode(String.self)) ?? "never")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(encoded)
    }

    /// Seconds of motion before holding solid, nil = keep moving.
    func limit(period: Double) -> TimeInterval? {
        switch self {
        case .never: nil
        case .cycles(let count): Double(count) * period
        case .seconds(let seconds): seconds
        }
    }
}

/// What makes a session count as seen.
enum AttentionAcknowledgeMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Looking at the session (selection, a split pane, a key pop-out window).
    case onView
    /// Only replying — the next turn starting — or reading it in the Attention
    /// Center clears a mark; looking does not.
    case onReply
    /// Marks follow the session's state alone: only the next turn clears them.
    case never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .onView: String(localized: "When viewed")
        case .onReply: String(localized: "When you reply")
        case .never: String(localized: "Only when the state changes")
        }
    }
}

// MARK: - Rule

/// Everything about one trigger.
struct AttentionRule: Equatable, Sendable, Codable {
    /// Mark the sidebar row at all.
    var mark: Bool
    var orb: AttentionOrbStyle = .status
    /// Whether the mark moves (subject to the animation settings).
    var animate: Bool = true
    var color: AttentionColor = .status
    /// nil follows the global indicator.
    var indicator: AttentionIndicatorKind? = nil
    /// Higher wins when several triggers apply, and for the animation budget.
    var priority: Int

    static let priorityRange = 0...100

    static func `default`(for trigger: AttentionTrigger) -> AttentionRule {
        switch trigger {
        // Sub-agents still working is not the user's turn yet; it was never
        // marked before this model existed and is not marked by default now.
        case .subagentWait:
            AttentionRule(mark: false, animate: false, priority: trigger.defaultPriority)
        default:
            AttentionRule(mark: true, priority: trigger.defaultPriority)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case mark, orb, animate, color, indicator, priority
    }

    init(
        mark: Bool,
        orb: AttentionOrbStyle = .status,
        animate: Bool = true,
        color: AttentionColor = .status,
        indicator: AttentionIndicatorKind? = nil,
        priority: Int
    ) {
        self.mark = mark
        self.orb = orb
        self.animate = animate
        self.color = color
        self.indicator = indicator
        self.priority = priority
    }

    /// Without a trigger to take defaults from, a bare decode assumes the
    /// generic rule; `AttentionSettings` decodes rules through `patched`.
    init(from decoder: Decoder) throws {
        self = try Self.patched(Self(mark: true, priority: 50), from: decoder)
    }

    /// `base` with every field the decoder has overwritten, unknown enum values
    /// and missing keys keeping the base's value.
    static func patched(_ base: AttentionRule, from decoder: Decoder) throws -> AttentionRule {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var rule = base
        rule.mark = (try? c.decodeIfPresent(Bool.self, forKey: .mark)) ?? base.mark
        rule.orb = (try? c.decodeIfPresent(AttentionOrbStyle.self, forKey: .orb)) ?? base.orb
        rule.animate = (try? c.decodeIfPresent(Bool.self, forKey: .animate)) ?? base.animate
        rule.color = (try? c.decodeIfPresent(AttentionColor.self, forKey: .color)) ?? base.color
        if c.contains(.indicator) {
            // An unknown indicator falls back to "follow the global one".
            rule.indicator = try? c.decodeIfPresent(AttentionIndicatorKind.self, forKey: .indicator)
        }
        rule.priority = ((try? c.decodeIfPresent(Int.self, forKey: .priority)) ?? base.priority)
            .clamped(to: priorityRange)
        return rule
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mark, forKey: .mark)
        try c.encode(orb, forKey: .orb)
        try c.encode(animate, forKey: .animate)
        try c.encode(color, forKey: .color)
        try c.encodeIfPresent(indicator, forKey: .indicator)
        try c.encode(priority, forKey: .priority)
    }
}

// MARK: - Indicator

struct AttentionIndicatorSettings: Equatable, Sendable, Codable {
    var kind: AttentionIndicatorKind = .borderAndWash
    var borderWidth: Double = 1
    /// True: the row's own corner radius. False: `cornerRadius`.
    var followRowCorners = true
    var cornerRadius: Double = 6
    var washOpacity: Double = 0.10
    /// Border opacity at the bottom and the top of the motion; a solid mark
    /// sits at `borderOpacityHigh`.
    var borderOpacityLow: Double = 0.32
    var borderOpacityHigh: Double = 0.58
    var barWidth: Double = 3
    var dotSize: Double = 6
    var glowRadius: Double = 4

    static let borderWidthRange: ClosedRange<Double> = 0.5...3
    static let cornerRadiusRange: ClosedRange<Double> = 0...12
    static let washOpacityRange: ClosedRange<Double> = 0...0.4
    static let borderOpacityRange: ClosedRange<Double> = 0...1
    static let barWidthRange: ClosedRange<Double> = 2...6
    static let dotSizeRange: ClosedRange<Double> = 4...10
    static let glowRadiusRange: ClosedRange<Double> = 1...8

    /// Increase Contrast never lets the border fade below this.
    static let increasedContrastMinimumBorder = 0.7

    init() {}

    private enum CodingKeys: String, CodingKey {
        case kind, borderWidth, followRowCorners, cornerRadius, washOpacity
        case borderOpacityLow, borderOpacityHigh, barWidth, dotSize, glowRadius
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AttentionIndicatorSettings()
        kind = (try? c.decodeIfPresent(AttentionIndicatorKind.self, forKey: .kind)) ?? d.kind
        borderWidth = (try? c.decodeIfPresent(Double.self, forKey: .borderWidth)) ?? d.borderWidth
        followRowCorners = (try? c.decodeIfPresent(Bool.self, forKey: .followRowCorners)) ?? d.followRowCorners
        cornerRadius = (try? c.decodeIfPresent(Double.self, forKey: .cornerRadius)) ?? d.cornerRadius
        washOpacity = (try? c.decodeIfPresent(Double.self, forKey: .washOpacity)) ?? d.washOpacity
        borderOpacityLow = (try? c.decodeIfPresent(Double.self, forKey: .borderOpacityLow)) ?? d.borderOpacityLow
        borderOpacityHigh = (try? c.decodeIfPresent(Double.self, forKey: .borderOpacityHigh)) ?? d.borderOpacityHigh
        barWidth = (try? c.decodeIfPresent(Double.self, forKey: .barWidth)) ?? d.barWidth
        dotSize = (try? c.decodeIfPresent(Double.self, forKey: .dotSize)) ?? d.dotSize
        glowRadius = (try? c.decodeIfPresent(Double.self, forKey: .glowRadius)) ?? d.glowRadius
        self = normalized()
    }

    func normalized() -> AttentionIndicatorSettings {
        var n = self
        n.borderWidth = borderWidth.clamped(to: Self.borderWidthRange)
        n.cornerRadius = cornerRadius.clamped(to: Self.cornerRadiusRange)
        n.washOpacity = washOpacity.clamped(to: Self.washOpacityRange)
        n.borderOpacityLow = borderOpacityLow.clamped(to: Self.borderOpacityRange)
        n.borderOpacityHigh = max(n.borderOpacityLow, borderOpacityHigh.clamped(to: Self.borderOpacityRange))
        n.barWidth = barWidth.clamped(to: Self.barWidthRange)
        n.dotSize = dotSize.clamped(to: Self.dotSizeRange)
        n.glowRadius = glowRadius.clamped(to: Self.glowRadiusRange)
        return n
    }
}

// MARK: - Animation

struct AttentionAnimationSettings: Equatable, Sendable, Codable {
    var enabled = true
    /// Seconds for one full cycle — on and back off again.
    var period: Double = 3.6
    var curve: AttentionCurve = .easeInOut
    /// How many rows may move at once; 0 = no limit. The rest hold solid.
    var maxSimultaneous = 12
    /// One shared phase for every row, rather than each starting on its own.
    var synchronised = true
    var stopAfter: AttentionStopAfter = .never
    /// Reduce Motion (System Settings › Accessibility › Display) holds every
    /// mark and orb solid while this is on.
    var respectReduceMotion = true
    /// The three orbiting dots of a working agent.
    var animateWorkingOrb = true
    /// The breathing glow of a waiting orb.
    var pulseWaitingOrb = true

    /// Seconds, full cycle. The long end exists because the old "Subtle" level
    /// at half speed was a 7.2-second cycle, and a migrated setting must not
    /// quietly change speed.
    static let periodRange: ClosedRange<Double> = 0.4...8
    static let maxSimultaneousRange = 0...200

    init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, period, curve, maxSimultaneous, synchronised, stopAfter
        case respectReduceMotion, animateWorkingOrb, pulseWaitingOrb
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AttentionAnimationSettings()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
        period = (try? c.decodeIfPresent(Double.self, forKey: .period)) ?? d.period
        curve = (try? c.decodeIfPresent(AttentionCurve.self, forKey: .curve)) ?? d.curve
        maxSimultaneous = (try? c.decodeIfPresent(Int.self, forKey: .maxSimultaneous)) ?? d.maxSimultaneous
        synchronised = (try? c.decodeIfPresent(Bool.self, forKey: .synchronised)) ?? d.synchronised
        stopAfter = (try? c.decodeIfPresent(AttentionStopAfter.self, forKey: .stopAfter)) ?? d.stopAfter
        respectReduceMotion = (try? c.decodeIfPresent(Bool.self, forKey: .respectReduceMotion)) ?? d.respectReduceMotion
        animateWorkingOrb = (try? c.decodeIfPresent(Bool.self, forKey: .animateWorkingOrb)) ?? d.animateWorkingOrb
        pulseWaitingOrb = (try? c.decodeIfPresent(Bool.self, forKey: .pulseWaitingOrb)) ?? d.pulseWaitingOrb
        self = normalized()
    }

    func normalized() -> AttentionAnimationSettings {
        var n = self
        n.period = period.isFinite ? period.clamped(to: Self.periodRange) : AttentionAnimationSettings().period
        n.maxSimultaneous = maxSimultaneous.clamped(to: Self.maxSimultaneousRange)
        n.stopAfter = AttentionStopAfter(encoded: stopAfter.encoded)
        return n
    }
}

// MARK: - Acknowledgement and scope

struct AttentionAcknowledgeSettings: Equatable, Sendable, Codable {
    var mode: AttentionAcknowledgeMode = .onView
    /// Seconds a session has to be on screen before it counts as seen.
    var viewDwell: Double = 0

    static let dwellRange: ClosedRange<Double> = 0...5

    init() {}

    private enum CodingKeys: String, CodingKey { case mode, viewDwell }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? c.decodeIfPresent(AttentionAcknowledgeMode.self, forKey: .mode)) ?? .onView
        viewDwell = ((try? c.decodeIfPresent(Double.self, forKey: .viewDwell)) ?? 0).clamped(to: Self.dwellRange)
    }
}

/// Whether one surface uses colour and motion for attention.
struct AttentionSurfacePrefs: Equatable, Sendable, Codable {
    var color = true
    var motion = true

    init(color: Bool = true, motion: Bool = true) {
        self.color = color
        self.motion = motion
    }

    private enum CodingKeys: String, CodingKey { case color, motion }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        color = (try? c.decodeIfPresent(Bool.self, forKey: .color)) ?? true
        motion = (try? c.decodeIfPresent(Bool.self, forKey: .motion)) ?? true
    }
}

/// Where attention shows. The rail bell and the menu-bar icon never move, so
/// they only have a colour switch.
struct AttentionScope: Equatable, Sendable, Codable {
    /// `color` off: rows are never marked (the orb still shows the state).
    var sidebarRows = AttentionSurfacePrefs()
    /// `color` off: attention states draw a neutral orb; `motion` off: no orb moves.
    var statusOrb = AttentionSurfacePrefs()
    /// Off: the Attention Center bell's badge stays neutral.
    var attentionRailColor = true
    /// Off: the menu-bar mark stays single-colour while something waits.
    var menuBarIconColor = true

    init() {}

    private enum CodingKeys: String, CodingKey {
        case sidebarRows, statusOrb, attentionRailColor, menuBarIconColor
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sidebarRows = (try? c.decodeIfPresent(AttentionSurfacePrefs.self, forKey: .sidebarRows)) ?? .init()
        statusOrb = (try? c.decodeIfPresent(AttentionSurfacePrefs.self, forKey: .statusOrb)) ?? .init()
        attentionRailColor = (try? c.decodeIfPresent(Bool.self, forKey: .attentionRailColor)) ?? true
        menuBarIconColor = (try? c.decodeIfPresent(Bool.self, forKey: .menuBarIconColor)) ?? true
    }
}

// MARK: - The whole model

/// Every attention behaviour, individually configurable.
///
/// Replaces `AttentionEmphasis` + `AttentionStyle` in memory. Those two keys
/// are still read (when `attention` is absent, or when an older build edited
/// them after this one wrote `attention`) and still written as the nearest
/// projection, so a downgrade or a restored backup keeps the user's choices.
/// Only enums, numbers, booleans and colours — which is what makes it safe to
/// ship as an interface preset later.
struct AttentionSettings: Equatable, Sendable, Codable {
    var rules: [AttentionTrigger: AttentionRule] = Dictionary(
        uniqueKeysWithValues: AttentionTrigger.allCases.map { ($0, AttentionRule.default(for: $0)) }
    )
    var indicator = AttentionIndicatorSettings()
    var animation = AttentionAnimationSettings()
    var acknowledge = AttentionAcknowledgeSettings()
    var scope = AttentionScope()
    /// Mark sessions an Uncoil Auto conversation is driving. Off: the
    /// conversation reports for them, and its children do not blink on their own.
    var markDirectedSessions = false

    static let `default` = AttentionSettings()

    init() {}

    func rule(_ trigger: AttentionTrigger) -> AttentionRule {
        rules[trigger] ?? .default(for: trigger)
    }

    mutating func update(_ trigger: AttentionTrigger, _ change: (inout AttentionRule) -> Void) {
        var value = rule(trigger)
        change(&value)
        value.priority = value.priority.clamped(to: AttentionRule.priorityRange)
        rules[trigger] = value
    }

    /// Every number inside its range.
    func normalized() -> AttentionSettings {
        var n = self
        n.indicator = indicator.normalized()
        n.animation = animation.normalized()
        n.acknowledge.viewDwell = acknowledge.viewDwell.clamped(to: AttentionAcknowledgeSettings.dwellRange)
        for trigger in AttentionTrigger.allCases {
            var rule = rule(trigger)
            rule.priority = rule.priority.clamped(to: AttentionRule.priorityRange)
            n.rules[trigger] = rule
        }
        return n
    }

    /// "Permission only": nothing but a permission request marks a row.
    var isPermissionOnly: Bool {
        AttentionTrigger.allCases.allSatisfy { rule($0).mark == ($0 == .permission) }
    }

    mutating func applyPermissionOnly() {
        for trigger in AttentionTrigger.allCases {
            update(trigger) { $0.mark = trigger == .permission }
        }
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case rules, indicator, animation, acknowledge, scope, markDirectedSessions
    }

    private struct DynamicKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// One rule as written, every field optional and read on its own, so a
    /// bad value costs that field rather than the rule.
    private struct RuleFields: Decodable {
        var mark: Bool?
        var orb: AttentionOrbStyle?
        var animate: Bool?
        var color: AttentionColor?
        var hasIndicator = false
        var indicator: AttentionIndicatorKind?
        var priority: Int?

        private enum Keys: String, CodingKey { case mark, orb, animate, color, indicator, priority }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            mark = try? c.decodeIfPresent(Bool.self, forKey: .mark)
            orb = try? c.decodeIfPresent(AttentionOrbStyle.self, forKey: .orb)
            animate = try? c.decodeIfPresent(Bool.self, forKey: .animate)
            color = try? c.decodeIfPresent(AttentionColor.self, forKey: .color)
            hasIndicator = c.contains(.indicator)
            indicator = try? c.decodeIfPresent(AttentionIndicatorKind.self, forKey: .indicator)
            priority = try? c.decodeIfPresent(Int.self, forKey: .priority)
        }

        func applied(to base: AttentionRule) -> AttentionRule {
            var rule = base
            rule.mark = mark ?? base.mark
            rule.orb = orb ?? base.orb
            rule.animate = animate ?? base.animate
            rule.color = color ?? base.color
            // An unknown indicator falls back to "follow the global one".
            if hasIndicator { rule.indicator = indicator }
            rule.priority = (priority ?? base.priority).clamped(to: AttentionRule.priorityRange)
            return rule
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AttentionSettings()
        if let table = try? c.nestedContainer(keyedBy: DynamicKey.self, forKey: .rules) {
            for key in table.allKeys {
                // An unknown trigger from a later build is ignored, not fatal.
                guard let trigger = AttentionTrigger(rawValue: key.stringValue),
                      let fields = try? table.decode(RuleFields.self, forKey: key)
                else { continue }
                rules[trigger] = fields.applied(to: .default(for: trigger))
            }
        }
        indicator = (try? c.decodeIfPresent(AttentionIndicatorSettings.self, forKey: .indicator)) ?? d.indicator
        animation = (try? c.decodeIfPresent(AttentionAnimationSettings.self, forKey: .animation)) ?? d.animation
        acknowledge = (try? c.decodeIfPresent(AttentionAcknowledgeSettings.self, forKey: .acknowledge)) ?? d.acknowledge
        scope = (try? c.decodeIfPresent(AttentionScope.self, forKey: .scope)) ?? d.scope
        markDirectedSessions = (try? c.decodeIfPresent(Bool.self, forKey: .markDirectedSessions)) ?? d.markDirectedSessions
        self = normalized()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let table = Dictionary(uniqueKeysWithValues: AttentionTrigger.allCases.map { ($0.rawValue, rule($0)) })
        try c.encode(table, forKey: .rules)
        try c.encode(indicator, forKey: .indicator)
        try c.encode(animation, forKey: .animation)
        try c.encode(acknowledge, forKey: .acknowledge)
        try c.encode(scope, forKey: .scope)
        try c.encode(markDirectedSessions, forKey: .markDirectedSessions)
    }
}

// MARK: - Legacy projection

extension AttentionSettings {
    /// The legacy emphasis levels' periods were half a cycle (one breath in);
    /// `animation.period` is a full one.
    private static func fullCycle(_ emphasis: AttentionEmphasis) -> Double {
        // `.off` has no period of its own; its speed is kept against Subtle's.
        2 * (emphasis == .off ? AttentionEmphasis.subtle.period : emphasis.period)
    }

    /// The settings an older `settings.json` describes.
    static func derived(emphasis: AttentionEmphasis?, style: AttentionStyle?) -> AttentionSettings {
        var settings = AttentionSettings.default
        settings.applyLegacy(emphasis: emphasis ?? .subtle, style: style ?? .default)
        return settings
    }

    /// Overwrites exactly the fields the legacy pair can express.
    mutating func applyLegacy(emphasis: AttentionEmphasis, style: AttentionStyle) {
        let speed = style.speed.clamped(to: AttentionStyle.speedRange)
        animation.enabled = emphasis.animates
        animation.period = (Self.fullCycle(emphasis) / speed).clamped(to: AttentionAnimationSettings.periodRange)
        animation.animateWorkingOrb = style.animateWorkingOrb
        animation.pulseWaitingOrb = style.pulseWaitingOrb
        indicator.kind = .borderAndWash
        indicator.washOpacity = style.fillOpacity(for: emphasis).clamped(to: AttentionIndicatorSettings.washOpacityRange)
        let range = style.borderRange(for: emphasis)
        indicator.borderOpacityLow = range.low
        indicator.borderOpacityHigh = range.high
        scope.sidebarRows.color = style.highlightRows
        update(.permission) { $0.mark = style.markPermission }
        update(.input) {
            $0.mark = style.markInput && !style.inputLooksReady
            $0.orb = style.inputLooksReady ? .calm : .status
        }
        for trigger in [AttentionTrigger.turnDone, .backgroundWait, .problem, .unread] {
            update(trigger) { $0.mark = style.markUnseen }
        }
    }

    /// The nearest legacy emphasis.
    var legacyEmphasis: AttentionEmphasis {
        guard animation.enabled else { return .off }
        // Wash-to-border is the one ratio intensity cannot move (neither end
        // reaches its clamp): Subtle's is 0.31, Full's 0.96.
        let low = indicator.borderOpacityLow
        guard low > 0 else { return .subtle }
        return indicator.washOpacity / low > 0.6 ? .full : .subtle
    }

    /// The nearest legacy style.
    var legacyStyle: AttentionStyle {
        let emphasis = legacyEmphasis
        var style = AttentionStyle()
        style.highlightRows = scope.sidebarRows.color
        style.markPermission = rule(.permission).mark
        style.inputLooksReady = rule(.input).orb == .calm
        style.markInput = rule(.input).mark || style.inputLooksReady
        style.markUnseen = rule(.unread).mark
        style.animateWorkingOrb = animation.animateWorkingOrb
        style.pulseWaitingOrb = animation.pulseWaitingOrb
        style.speed = (Self.fullCycle(emphasis) / animation.period)
            .roundedToTenth.clamped(to: AttentionStyle.speedRange)
        let base = emphasis == .off ? emphasis.borderRange.high : emphasis.borderRange.low
        let measured = emphasis == .off ? indicator.borderOpacityHigh : indicator.borderOpacityLow
        style.intensity = (base > 0 ? measured / base : 1)
            .roundedToTenth.clamped(to: AttentionStyle.intensityRange)
        return style
    }
}

// MARK: - Provider coverage

/// Which providers can reach which triggers — what the settings pane says next
/// to the trigger table instead of offering switches that silently do nothing.
enum AttentionCoverage {
    /// Agents that report no status at all: only event triggers (turn done,
    /// problems, unread) can ever fire for their sessions.
    static var providersWithoutStatus: [AgentDescriptor] {
        AgentRegistry.agents.filter { $0.provider.isAgent && $0.provider != .uncoil && $0.statusSource == .none }
    }

    /// Agents that report their status but never a permission wait.
    static var providersWithoutPermission: [AgentDescriptor] {
        AgentDescriptor.withoutPermissionSignal
    }
}

// MARK: - Helpers

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        Swift.min(range.upperBound, Swift.max(range.lowerBound, self))
    }
}

private extension Double {
    var roundedToTenth: Double { (self * 10).rounded() / 10 }
}
