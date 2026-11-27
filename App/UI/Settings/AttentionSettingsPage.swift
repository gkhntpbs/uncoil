import SwiftUI

/// Settings › Attention — how a session that wants you is marked, what clears
/// the mark, and where it reaches you.
///
/// Every behaviour has its own control: whether a trigger marks a row at all,
/// how the row is drawn, whether and how it moves, when it counts as seen, and
/// which channels an event uses. The live preview at the top draws with the
/// same modifier the sidebar does, so what is set here is what the list shows.
struct AttentionSettingsPage: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var previewTrigger: AttentionTrigger = .permission

    private var attention: AttentionSettings { settings.attention }

    var body: some View {
        SettingsPage(title: String(localized: "Attention")) {
            previewSection
            triggersSection
            indicatorSection
            animationSection
            clearingSection
            scopeSection
            channelsSection
            otherEventsSection
            resetSection
        }
    }

    // MARK: Preview

    private var previewSection: some View {
        Section {
            AttentionPreviewRow(trigger: previewTrigger, settings: attention)
                .settingsID("attention.preview")
            Picker(selection: $previewTrigger) {
                ForEach(AttentionTrigger.allCases) { trigger in
                    Text(trigger.title).tag(trigger)
                }
            } label: {
                SettingsLabel(title: String(localized: "Preview a trigger"))
            }
            .settingsID("attention.previewTrigger")
        } header: {
            Text("Preview")
        } footer: {
            SettingsNote(String(localized: "Drawn the way the sidebar draws it. A trigger whose row mark is off shows only its status dot."))
        }
    }

    // MARK: Triggers

    private var triggersSection: some View {
        Section {
            HStack(spacing: 10) {
                Button(String(localized: "Mark permission requests only")) {
                    settings.updateAttention { $0.applyPermissionOnly() }
                }
                .disabled(attention.isPermissionOnly)
                .settingsID("attention.permissionOnly")
                Spacer(minLength: 0)
            }
            ForEach(AttentionTrigger.allCases) { trigger in
                AttentionTriggerRow(trigger: trigger)
            }
            Toggle(isOn: bind(\.markDirectedSessions)) {
                SettingsLabel(
                    title: String(localized: "Mark sessions Uncoil Auto is driving"),
                    detail: String(localized: "Off: an Uncoil Auto conversation reports for the agents it directs, and their rows stay quiet.")
                )
            }
            .settingsID("attention.markDirected")
        } header: {
            Text("What Is Marked")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                SettingsNote(String(localized: "Open a trigger for its dot, motion, colour, indicator, priority and notification channels."))
                ForEach(AttentionCoverage.providersWithoutPermission) { descriptor in
                    if let note = descriptor.permissionSignalNote {
                        SettingsNote(note)
                    }
                }
                if !AttentionCoverage.providersWithoutStatus.isEmpty {
                    SettingsNote(String(localized: "\(AttentionCoverage.providersWithoutStatus.map(\.displayName).formatted(.list(type: .and))) report no live status, so only turn-done, problem and unread rules can mark their sessions."))
                }
            }
        }
    }

    // MARK: Indicator

    private var indicatorSection: some View {
        Section {
            Picker(selection: bind(\.indicator.kind)) {
                ForEach(AttentionIndicatorKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            } label: {
                SettingsLabel(
                    title: String(localized: "Indicator"),
                    detail: String(localized: "How a marked row is drawn. A trigger can choose its own.")
                )
            }
            .settingsID("attention.indicator")

            let kinds = Set(AttentionTrigger.allCases.map { attention.rule($0).indicator ?? attention.indicator.kind })
            if !kinds.isDisjoint(with: [.border, .borderAndWash]) {
                slider(
                    String(localized: "Border width"), \.indicator.borderWidth,
                    in: AttentionIndicatorSettings.borderWidthRange, step: 0.5, format: .points,
                    id: "attention.borderWidth"
                )
            }
            if !kinds.isDisjoint(with: [.border, .borderAndWash, .wash, .glow]) {
                Toggle(String(localized: "Follow the row's corners"), isOn: bind(\.indicator.followRowCorners))
                    .settingsID("attention.followCorners")
                if !attention.indicator.followRowCorners {
                    slider(
                        String(localized: "Corner radius"), \.indicator.cornerRadius,
                        in: AttentionIndicatorSettings.cornerRadiusRange, step: 1, format: .points,
                        id: "attention.cornerRadius"
                    )
                }
            }
            if !kinds.isDisjoint(with: [.wash, .borderAndWash]) {
                slider(
                    String(localized: "Wash strength"), \.indicator.washOpacity,
                    in: AttentionIndicatorSettings.washOpacityRange, step: 0.02, format: .percent,
                    id: "attention.washOpacity"
                )
            }
            if !kinds.isDisjoint(with: [.border, .borderAndWash, .leadingBar, .dot, .glow]) {
                slider(
                    String(localized: "Strength at rest"), \.indicator.borderOpacityLow,
                    in: AttentionIndicatorSettings.borderOpacityRange, step: 0.05, format: .percent,
                    id: "attention.borderLow"
                )
                slider(
                    String(localized: "Strength at peak"), \.indicator.borderOpacityHigh,
                    in: AttentionIndicatorSettings.borderOpacityRange, step: 0.05, format: .percent,
                    id: "attention.borderHigh"
                )
            }
            if kinds.contains(.leadingBar) {
                slider(
                    String(localized: "Bar width"), \.indicator.barWidth,
                    in: AttentionIndicatorSettings.barWidthRange, step: 0.5, format: .points,
                    id: "attention.barWidth"
                )
            }
            if kinds.contains(.dot) {
                slider(
                    String(localized: "Dot size"), \.indicator.dotSize,
                    in: AttentionIndicatorSettings.dotSizeRange, step: 1, format: .points,
                    id: "attention.dotSize"
                )
            }
            if kinds.contains(.glow) {
                slider(
                    String(localized: "Glow radius"), \.indicator.glowRadius,
                    in: AttentionIndicatorSettings.glowRadiusRange, step: 0.5, format: .points,
                    id: "attention.glowRadius"
                )
            }
        } header: {
            Text("Indicator")
        } footer: {
            SettingsNote(String(localized: "A still mark sits at its peak strength. Increase Contrast never lets the border fade below 70%."))
        }
    }

    // MARK: Animation

    private var animationSection: some View {
        Section {
            Toggle(isOn: bind(\.animation.enabled)) {
                SettingsLabel(
                    title: String(localized: "Blink and pulse"),
                    detail: String(localized: "Off: a marked row holds still at its peak strength, and no status dot moves.")
                )
            }
            .settingsID("attention.animate")

            Group {
                slider(
                    String(localized: "Cycle length"), \.animation.period,
                    in: AttentionAnimationSettings.periodRange, step: 0.1, format: .seconds,
                    id: "attention.period"
                )
                Picker(selection: bind(\.animation.curve)) {
                    ForEach(AttentionCurve.allCases) { curve in
                        Text(curve.title).tag(curve)
                    }
                } label: {
                    SettingsLabel(title: String(localized: "Curve"))
                }
                .pickerStyle(.segmented)
                .settingsID("attention.curve")
                Toggle(String(localized: "Move every row in step"), isOn: bind(\.animation.synchronised))
                    .settingsID("attention.synchronised")
                LabeledContent {
                    Stepper(value: bind(\.animation.maxSimultaneous), in: AttentionAnimationSettings.maxSimultaneousRange) {
                        Text(attention.animation.maxSimultaneous == 0
                             ? String(localized: "No limit")
                             : "\(attention.animation.maxSimultaneous)")
                            .monospacedDigit()
                    }
                } label: {
                    SettingsLabel(
                        title: String(localized: "Rows moving at once"),
                        detail: String(localized: "The most urgent move; the rest hold still, still marked.")
                    )
                }
                .settingsID("attention.maxSimultaneous")
                stopAfterRow
                Toggle(String(localized: "Animate the working dot"), isOn: bind(\.animation.animateWorkingOrb))
                    .settingsID("attention.workingOrb")
                Toggle(String(localized: "Pulse the waiting dot"), isOn: bind(\.animation.pulseWaitingOrb))
                    .settingsID("attention.waitingOrb")
            }
            .disabled(!attention.animation.enabled)

            Toggle(isOn: bind(\.animation.respectReduceMotion)) {
                SettingsLabel(
                    title: String(localized: "Follow Reduce Motion"),
                    detail: String(localized: "While Reduce Motion is on in System Settings › Accessibility › Display, every mark and dot holds still.")
                )
            }
            .settingsID("attention.reduceMotion")
        } header: {
            Text("Motion")
        }
    }

    private var stopAfterRow: some View {
        let stop = attention.animation.stopAfter
        let kind: Int = switch stop {
        case .never: 0
        case .cycles: 1
        case .seconds: 2
        }
        return VStack(alignment: .leading, spacing: 6) {
            Picker(selection: Binding(
                get: { kind },
                set: { value in
                    settings.updateAttention {
                        $0.animation.stopAfter = switch value {
                        case 1: .cycles(5)
                        case 2: .seconds(30)
                        default: .never
                        }
                    }
                }
            )) {
                Text("Never").tag(0)
                Text("After a number of cycles").tag(1)
                Text("After a number of seconds").tag(2)
            } label: {
                SettingsLabel(
                    title: String(localized: "Stop moving"),
                    detail: String(localized: "Then the mark holds still until it is cleared.")
                )
            }
            .settingsID("attention.stopAfter")
            switch stop {
            case .never:
                EmptyView()
            case .cycles(let count):
                Stepper(value: Binding(
                    get: { count },
                    set: { new in settings.updateAttention { $0.animation.stopAfter = .cycles(new) } }
                ), in: AttentionStopAfter.cycleRange) {
                    Text("\(count) cycles").monospacedDigit()
                }
                .settingsID("attention.stopAfterCycles")
            case .seconds(let seconds):
                Stepper(value: Binding(
                    get: { Int(seconds) },
                    set: { new in settings.updateAttention { $0.animation.stopAfter = .seconds(Double(new)) } }
                ), in: 1...600, step: 5) {
                    Text("\(Int(seconds)) seconds").monospacedDigit()
                }
                .settingsID("attention.stopAfterSeconds")
            }
        }
    }

    // MARK: Clearing

    private var clearingSection: some View {
        Section {
            Picker(selection: bind(\.acknowledge.mode)) {
                ForEach(AttentionAcknowledgeMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            } label: {
                SettingsLabel(
                    title: String(localized: "Clear a mark"),
                    detail: String(localized: "Looking means the session is selected, in a split pane, or in a pop-out window that is in front.")
                )
            }
            .settingsID("attention.acknowledgeMode")
            if attention.acknowledge.mode == .onView {
                slider(
                    String(localized: "Looked at for at least"), \.acknowledge.viewDwell,
                    in: AttentionAcknowledgeSettings.dwellRange, step: 0.5, format: .seconds,
                    id: "attention.dwell"
                )
            }
        } header: {
            Text("Clearing")
        } footer: {
            SettingsNote(String(localized: "A permission request is never cleared by looking — only by answering it. Reading a row in the Attention Center counts as looking, and the other way round."))
        }
    }

    // MARK: Scope

    private var scopeSection: some View {
        Section {
            Toggle(String(localized: "Sidebar rows: colour"), isOn: bind(\.scope.sidebarRows.color))
                .settingsID("attention.scope.rowsColor")
            Toggle(String(localized: "Sidebar rows: motion"), isOn: bind(\.scope.sidebarRows.motion))
                .disabled(!attention.scope.sidebarRows.color)
                .settingsID("attention.scope.rowsMotion")
            Toggle(String(localized: "Status dots: colour"), isOn: bind(\.scope.statusOrb.color))
                .settingsID("attention.scope.orbColor")
            Toggle(String(localized: "Status dots: motion"), isOn: bind(\.scope.statusOrb.motion))
                .settingsID("attention.scope.orbMotion")
            Toggle(String(localized: "Attention Center bell: colour"), isOn: bind(\.scope.attentionRailColor))
                .settingsID("attention.scope.railColor")
            Toggle(String(localized: "Menu-bar icon: colour"), isOn: bind(\.scope.menuBarIconColor))
                .settingsID("attention.scope.menuBarColor")
        } header: {
            Text("Where It Shows")
        } footer: {
            SettingsNote(String(localized: "Sidebar colour off leaves rows unmarked; the status dot still shows the state. A dot without colour is drawn grey."))
        }
    }

    // MARK: Channels

    private var channelsSection: some View {
        Section {
            ForEach(NotificationChannel.allCases) { channel in
                Toggle(isOn: Binding(
                    get: { settings.notifications.channels[channel] },
                    set: { value in
                        settings.notifications.channels[channel] = value
                        settings.save()
                    }
                )) {
                    SettingsLabel(title: channel.title, detail: channel.detail)
                }
                .settingsID("attention.channel.\(channel.rawValue)")
            }
        } header: {
            Text("Channels")
        } footer: {
            SettingsNote(
                settings.notifications.enabled
                    ? String(localized: "The defaults for every event; a trigger above, or an event below, can turn one on or off for itself. The sidebar mark is not a channel: it follows the rules above even with notifications off.")
                    : String(localized: "Notifications are off in Settings › Notifications, so no banner, sound, badge or bounce goes out. The sidebar mark and the menu-bar count still work.")
            )
        }
    }

    private var otherEventsSection: some View {
        Section {
            ForEach([NotificationEvent.taskCompleted, .mergeReady, .loginRequired, .unusedQuota]) { event in
                AttentionEventChannels(event: event)
            }
        } header: {
            Text("Other Events")
        } footer: {
            SettingsNote(String(localized: "Events with no trigger of their own mark a row through “Other unread events”."))
        }
    }

    private var resetSection: some View {
        Section {
            Button(String(localized: "Reset Attention to Defaults")) {
                settings.resetAttention()
            }
            .disabled(attention == .default)
            .settingsID("attention.reset")
        }
    }

    // MARK: Helpers

    private func bind<Value>(_ keyPath: WritableKeyPath<AttentionSettings, Value>) -> Binding<Value> {
        Binding(
            get: { settings.attention[keyPath: keyPath] },
            set: { value in settings.updateAttention { $0[keyPath: keyPath] = value } }
        )
    }

    enum SliderFormat { case points, percent, seconds }

    private func slider(
        _ title: String,
        _ keyPath: WritableKeyPath<AttentionSettings, Double>,
        in range: ClosedRange<Double>,
        step: Double,
        format: SliderFormat,
        id: String
    ) -> some View {
        let value = attention[keyPath: keyPath]
        let shown: String = switch format {
        case .points: String(localized: "\(value.formatted(.number.precision(.fractionLength(0...1)))) pt")
        case .percent: value.formatted(.percent.precision(.fractionLength(0)))
        case .seconds: String(localized: "\(value.formatted(.number.precision(.fractionLength(1)))) s")
        }
        return AdaptiveRow {
            SettingsLabel(title: title)
        } control: {
            HStack(spacing: 8) {
                Slider(value: bind(keyPath), in: range, step: step)
                    .frame(minWidth: 120, maxWidth: 180)
                    .accessibilityLabel(title)
                Text(shown)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(Theme.textDim)
                    .frame(width: 52, alignment: .trailing)
            }
        }
        .settingsID(id)
    }
}

// MARK: - Trigger row

/// One trigger: the mark switch, and behind a disclosure its dot, motion,
/// colour, indicator, priority and the channels of its notification event.
struct AttentionTriggerRow: View {
    let trigger: AttentionTrigger
    @EnvironmentObject private var settings: SettingsStore
    @State private var isExpanded: Bool

    init(trigger: AttentionTrigger, startsExpanded: Bool = false) {
        self.trigger = trigger
        _isExpanded = State(initialValue: startsExpanded)
    }

    private var rule: AttentionRule { settings.attention.rule(trigger) }

    private func bind<Value>(_ keyPath: WritableKeyPath<AttentionRule, Value>) -> Binding<Value> {
        Binding(
            get: { settings.attention.rule(trigger)[keyPath: keyPath] },
            set: { value in settings.updateAttention { $0.update(trigger) { $0[keyPath: keyPath] = value } } }
        )
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(String(localized: "Move"), isOn: bind(\.animate))
                    .disabled(!rule.mark)
                    .settingsID("attention.rule.\(trigger.rawValue).animate")
                Picker(String(localized: "Status dot"), selection: bind(\.orb)) {
                    ForEach(AttentionOrbStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .settingsID("attention.rule.\(trigger.rawValue).orb")
                AttentionColorControl(trigger: trigger, color: bind(\.color))
                    .disabled(!rule.mark)
                Picker(String(localized: "Indicator"), selection: bind(\.indicator)) {
                    Text("Default (\(settings.attention.indicator.kind.title))").tag(AttentionIndicatorKind?.none)
                    Divider()
                    ForEach(AttentionIndicatorKind.allCases) { kind in
                        Text(kind.title).tag(AttentionIndicatorKind?.some(kind))
                    }
                }
                .disabled(!rule.mark)
                .settingsID("attention.rule.\(trigger.rawValue).indicator")
                Stepper(value: bind(\.priority), in: AttentionRule.priorityRange, step: 5) {
                    Text("Priority \(rule.priority)").monospacedDigit()
                }
                .settingsID("attention.rule.\(trigger.rawValue).priority")
                if let event = trigger.notificationEvent {
                    AttentionChannelToggles(event: event)
                }
                if trigger.needsStatusReporting {
                    SettingsNote(String(localized: "Only agents that report their status can reach this."))
                }
            }
            .padding(.vertical, 4)
        } label: {
            // The switch stays beside the title at every width; the detail
            // wraps instead of pushing the switch onto a line of its own.
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                SettingsLabel(title: trigger.title, detail: trigger.detail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(Theme.Motion.quick) { isExpanded.toggle() } }
                Toggle(String(localized: "Mark"), isOn: bind(\.mark))
                    .labelsHidden()
                    .accessibilityLabel(String(localized: "Mark \(trigger.title)"))
                    .settingsID("attention.rule.\(trigger.rawValue).mark")
            }
        }
        .accessibilityIdentifier("settings.attention.rule.\(trigger.rawValue)")
    }
}

/// Status colour, a palette colour, or one of your own.
private struct AttentionColorControl: View {
    let trigger: AttentionTrigger
    @Binding var color: AttentionColor

    private enum Choice: Hashable {
        case status
        case token(AttentionThemeToken)
        case custom
    }

    private var choice: Choice {
        switch color {
        case .status: .status
        case .token(let token): .token(token)
        case .custom: .custom
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Picker(String(localized: "Colour"), selection: Binding(
                get: { choice },
                set: { new in
                    switch new {
                    case .status: color = .status
                    case .token(let token): color = .token(token)
                    case .custom:
                        if case .custom = color { return }
                        color = .custom(0xE0A030)
                    }
                }
            )) {
                Text("Status colour").tag(Choice.status)
                Divider()
                ForEach(AttentionThemeToken.allCases) { token in
                    Text(token.title).tag(Choice.token(token))
                }
                Divider()
                Text("Custom").tag(Choice.custom)
            }
            .settingsID("attention.rule.\(trigger.rawValue).color")
            if case .custom(let hex) = color {
                ColorPicker(String(localized: "Custom colour"), selection: Binding(
                    get: { Color(hex: hex) },
                    set: { color = .custom(Self.hex(of: $0) ?? hex) }
                ), supportsOpacity: false)
                .labelsHidden()
                .settingsID("attention.rule.\(trigger.rawValue).customColor")
            }
        }
    }

    static func hex(of color: Color) -> UInt32? {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        let r = UInt32((rgb.redComponent * 255).rounded().clamped(to: 0...255))
        let g = UInt32((rgb.greenComponent * 255).rounded().clamped(to: 0...255))
        let b = UInt32((rgb.blueComponent * 255).rounded().clamped(to: 0...255))
        return (r << 16) | (g << 8) | b
    }
}

/// The five channels of one event, each following the global switch until it
/// is flipped; flipping it back to the global value removes the override.
private struct AttentionChannelToggles: View {
    let event: NotificationEvent
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Channels for “\(event.title)”")
                .font(.caption)
                .foregroundStyle(Theme.textDim)
            LazyVGrid(
                columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                alignment: .leading,
                spacing: 6
            ) {
                ForEach(NotificationChannel.allCases) { channel in
                    Toggle(channel.title, isOn: Binding(
                        get: { settings.notifications.isChannelOn(channel, for: event) },
                        set: { value in
                            let global = settings.notifications.channels[channel]
                            settings.notifications.setChannel(channel, for: event, value == global ? nil : value)
                            settings.save()
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .lineLimit(1)
                    .settingsID("attention.channel.\(event.rawValue).\(channel.rawValue)")
                }
            }
        }
    }
}

/// An event without a trigger of its own, with its channels.
private struct AttentionEventChannels: View {
    let event: NotificationEvent
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            AttentionChannelToggles(event: event)
                .padding(.vertical, 4)
        } label: {
            SettingsLabel(title: event.title, detail: event.detail, symbol: event.symbolName)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(Theme.Motion.quick) { isExpanded.toggle() } }
        }
        .accessibilityIdentifier("settings.attention.event.\(event.rawValue)")
    }
}

// MARK: - Preview

/// A sidebar-shaped row drawn with the real indicator modifier and orb.
struct AttentionPreviewRow: View {
    let trigger: AttentionTrigger
    let settings: AttentionSettings
    @ObservedObject private var motion = AttentionMotion.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    /// The status the preview session is in for this trigger.
    var status: AgentSessionStatus {
        switch trigger {
        case .permission: .waitingForPermission
        case .input: .waitingForInput
        case .backgroundWait: .waitingForBackground
        case .subagentWait: .waitingForSubagents
        case .turnDone, .problem, .unread: .idle
        }
    }

    var appearance: AttentionAppearance {
        AttentionResolver.resolve(
            status: status,
            acknowledged: false,
            unread: AttentionTrigger.forStatus(status) == nil ? trigger : nil,
            settings: settings,
            environment: motion.environment(reduceMotion: reduceMotion, increaseContrast: contrast == .increased)
        )
    }

    var body: some View {
        let appearance = appearance
        HStack(spacing: 8) {
            ProviderMark(provider: .claude, size: 11)
            Text(verbatim: "claude: preview session")
                .font(Theme.mono(.body))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            StatusOrb(status: status, size: 11)
            Text(verbatim: "2m")
                .font(Theme.mono(.small))
                .foregroundStyle(Theme.textFaint)
                .frame(width: 34, alignment: .trailing)
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
        .attentionIndicator(
            appearance,
            color: appearance.trigger.map { appearance.color.resolved(trigger: $0, status: status) } ?? .clear,
            settings: settings,
            moving: appearance.animate,
            occurredAt: Date(timeIntervalSinceReferenceDate: 0),
            leadingInset: 16
        )
        .padding(6)
        .background(Theme.sidebarSurface, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "Preview"))
        .accessibilityValue(AttentionResolver.accessibilityValue(status: status, unread: AttentionTrigger.forStatus(status) == nil))
    }
}
