import Foundation

/// What the drawing side can see that the settings cannot.
struct AttentionEnvironment: Equatable, Sendable {
    /// System Reduce Motion.
    var reduceMotion = false
    /// System Increase Contrast.
    var increaseContrast = false
    /// `-disable-animations`: everything holds still for screenshots.
    var disableAnimations = false
    /// False while the window is occluded or the app hidden.
    var windowVisible = true
}

/// How one sidebar row is drawn. Pure output of `AttentionResolver`.
struct AttentionAppearance: Equatable, Sendable {
    /// The trigger the row is marked for; nil = not marked.
    var trigger: AttentionTrigger?
    var color: AttentionColor = .status
    var indicator: AttentionIndicatorKind = .none
    /// Whether the mark may move. The budget can still hold it solid.
    var animate = false
    var orb: AttentionOrbStyle = .status
    var borderOpacityLow: Double = 0
    var borderOpacityHigh: Double = 0
    var priority = 0

    var isMarked: Bool { trigger != nil && indicator != .none }

    static let unmarked = AttentionAppearance()
}

/// The single answer to "how does this session's attention look", shared by
/// the sidebar row, the status orb, the pop-out header, the rail bell and the
/// menu-bar icon so none of them can disagree.
enum AttentionResolver {
    /// - Parameters:
    ///   - status: the session's current status.
    ///   - acknowledged: whether the latest occurrence has been seen.
    ///   - unread: the trigger of an event nobody has seen yet, if any.
    ///   - directed: an Uncoil Auto conversation is driving the session.
    static func resolve(
        status: AgentSessionStatus,
        acknowledged: Bool,
        unread: AttentionTrigger?,
        directed: Bool = false,
        settings: AttentionSettings,
        environment: AttentionEnvironment
    ) -> AttentionAppearance {
        var appearance = AttentionAppearance()
        let statusTrigger = AttentionTrigger.forStatus(status)
        appearance.orb = statusTrigger.map { settings.rule($0).orb } ?? .status

        guard settings.scope.sidebarRows.color else { return appearance }
        guard !directed || settings.markDirectedSessions else { return appearance }

        var candidates: [AttentionTrigger] = []
        if let statusTrigger {
            // A permission request is a live question: looking at it does not
            // answer it. Every other status mark clears once seen, until the
            // next occurrence.
            if statusTrigger == .permission || !acknowledged { candidates.append(statusTrigger) }
        }
        if let unread, !acknowledged { candidates.append(unread) }

        guard let trigger = candidates
            .filter({ settings.rule($0).mark })
            .max(by: { settings.rule($0).priority < settings.rule($1).priority })
        else { return appearance }

        let rule = settings.rule(trigger)
        appearance.trigger = trigger
        appearance.color = rule.color
        appearance.indicator = rule.indicator ?? settings.indicator.kind
        appearance.priority = rule.priority
        appearance.animate = rule.animate
            && settings.scope.sidebarRows.motion
            && motionAllowed(settings: settings, environment: environment)
        var low = settings.indicator.borderOpacityLow
        var high = settings.indicator.borderOpacityHigh
        if environment.increaseContrast {
            low = max(low, AttentionIndicatorSettings.increasedContrastMinimumBorder)
            high = max(high, low)
        }
        appearance.borderOpacityLow = low
        appearance.borderOpacityHigh = high
        return appearance
    }

    /// Motion at all: the user's switch, Reduce Motion, the UI-test freeze, and
    /// whether anything is on screen to see it.
    static func motionAllowed(settings: AttentionSettings, environment: AttentionEnvironment) -> Bool {
        guard settings.animation.enabled, !environment.disableAnimations, environment.windowVisible else {
            return false
        }
        if environment.reduceMotion && settings.animation.respectReduceMotion { return false }
        return true
    }

    /// How a status orb is drawn.
    struct Orb: Equatable, Sendable {
        /// The status the orb draws (a "calm" input orb draws as completed).
        var displayed: AgentSessionStatus
        var hidden = false
        /// The working orb's orbiting dots.
        var orbits = false
        /// The waiting orb's breath.
        var pulses = false
        /// False: attention states draw in a neutral colour.
        var colorful = true
    }

    static func orb(
        status: AgentSessionStatus,
        settings: AttentionSettings,
        environment: AttentionEnvironment
    ) -> Orb {
        let style = AttentionTrigger.forStatus(status).map { settings.rule($0).orb } ?? .status
        var orb = Orb(displayed: style == .calm ? .completed : status)
        orb.hidden = style == .hidden
        let motion = settings.scope.statusOrb.motion && motionAllowed(settings: settings, environment: environment)
        orb.orbits = motion && settings.animation.animateWorkingOrb
        orb.pulses = motion && settings.animation.pulseWaitingOrb
        orb.colorful = settings.scope.statusOrb.color
        return orb
    }

    /// Whether the rail bell's badge takes the urgent row's colour.
    static func railUsesColor(_ settings: AttentionSettings) -> Bool {
        settings.scope.attentionRailColor
    }

    /// Whether the menu-bar mark may change colour.
    static func menuBarUsesColor(_ settings: AttentionSettings) -> Bool {
        settings.scope.menuBarIconColor
    }

    /// What VoiceOver hears for a row: colour is never the only signal.
    static func accessibilityValue(status: AgentSessionStatus, unread: Bool) -> String {
        unread
            ? String(localized: "\(status.label), unread")
            : status.label
    }
}

/// Which marked rows may move, decided once for the whole list.
///
/// Per row, every row would answer "am I among the top N" from its own partial
/// view and they would disagree; one list-level answer keeps them consistent.
enum AttentionBudget {
    struct Candidate: Equatable, Sendable {
        var id: UUID
        var priority: Int
        var occurredAt: Date
    }

    /// The ids allowed to animate: highest priority first, then the most
    /// recent occurrence. `limit` 0 = no limit.
    static func animating(_ candidates: [Candidate], limit: Int) -> Set<UUID> {
        let ordered = candidates.sorted {
            if $0.priority != $1.priority { return $0.priority > $1.priority }
            if $0.occurredAt != $1.occurredAt { return $0.occurredAt > $1.occurredAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        let allowed = limit > 0 ? Array(ordered.prefix(limit)) : ordered
        return Set(allowed.map(\.id))
    }
}

/// The shape of one cycle. Pure, so a row's frame at any instant is testable.
enum AttentionPhase {
    /// The instant every synchronised row measures its phase from.
    static let sharedEpoch = Date(timeIntervalSinceReferenceDate: 0)

    /// 0 = the quiet end of the cycle, 1 = the peak.
    static func value(at date: Date, epoch: Date, period: Double, curve: AttentionCurve) -> Double {
        let period = max(period, 0.05)
        let elapsed = date.timeIntervalSince(epoch)
        var position = elapsed.truncatingRemainder(dividingBy: period) / period
        if position < 0 { position += 1 }
        switch curve {
        case .easeInOut:
            return (1 - cos(position * 2 * .pi)) / 2
        case .linear:
            return position < 0.5 ? position * 2 : (1 - position) * 2
        case .step:
            return position < 0.5 ? 1 : 0
        }
    }

    /// True once a mark has moved for as long as `stopAfter` allows.
    static func holdsSolid(elapsed: TimeInterval, stopAfter: AttentionStopAfter, period: Double) -> Bool {
        guard let limit = stopAfter.limit(period: period) else { return false }
        return elapsed >= limit
    }

    /// How often a moving row needs a new frame. A blink only changes twice a
    /// cycle, so it is redrawn twice a cycle and no more.
    static func frameInterval(period: Double, curve: AttentionCurve) -> TimeInterval {
        switch curve {
        case .step: max(period, 0.05) / 2
        case .easeInOut, .linear: 1.0 / 20.0
        }
    }
}
