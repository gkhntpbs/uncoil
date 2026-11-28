import Foundation

/// Hands an event to the companion bridge when its Watch/iPhone channel is on.
///
/// The same per-event switches that decide banners decide this: the policy
/// only puts `.companion` in a dispatch when the event's channel is on and a
/// device could receive it, so this sink has nothing of its own to decide
/// beyond mapping and redaction.
@MainActor
final class CompanionSink: NotificationSink {
    /// Where the event goes. A closure so the tests can capture it without a
    /// running bridge.
    private let publish: @MainActor (CompanionEvent) -> Void
    private let redact: @MainActor () -> Bool
    private let describe: @MainActor (_ projectID: UUID, _ sessionID: UUID?) -> (project: String?, title: String?)
    private let clock: () -> Date

    init(
        publish: @escaping @MainActor (CompanionEvent) -> Void,
        redact: @escaping @MainActor () -> Bool,
        describe: @escaping @MainActor (UUID, UUID?) -> (project: String?, title: String?),
        clock: @escaping () -> Date = Date.init
    ) {
        self.publish = publish
        self.redact = redact
        self.describe = describe
        self.clock = clock
    }

    func deliver(_ event: OutboundAttentionEvent) async {
        guard event.dispatch.channels.contains(.companion) else { return }
        let shouldRedact = redact()
        let names = shouldRedact ? (project: nil, title: nil) : describe(event.projectID, event.sessionID)
        guard let mapped = CompanionEventMapper.event(
            event,
            projectName: names.project,
            sessionTitle: names.title,
            redact: shouldRedact,
            now: clock()
        ) else { return }
        publish(mapped)
    }
}
