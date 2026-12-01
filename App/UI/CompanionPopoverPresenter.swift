import Foundation

/// When the Watch & iPhone status popover is open, worked out without a view.
///
/// Two ways in, with different lifetimes:
/// - **Hover.** Resting on the dot for `openDelay` opens it; it stays while the
///   pointer is over the dot or the popover, and closes `closeDelay` after the
///   pointer has left both — long enough to cross the gap between them.
/// - **Click.** Pins it open. A pinned popover ignores the pointer and closes
///   on a second click on the dot, Escape, or a click anywhere else.
///
/// Pure: every event carries its own time, and `tick(at:)` advances the two
/// delays, so the whole behaviour is testable with a fake clock. The view asks
/// `nextDeadline` when to tick next.
struct CompanionPopoverPresenter: Equatable {
    enum Phase: Equatable {
        case closed
        /// The pointer rests on the dot; opens at `at` unless it leaves first.
        case opening(at: Date)
        /// Open because the pointer is over the dot or the popover.
        case hoverOpen
        /// Open, but the pointer has left both; closes at `at` unless it
        /// comes back first.
        case closing(at: Date)
        /// Open because it was clicked; only a deliberate act closes it.
        case pinned
    }

    enum Event: Equatable {
        case anchorHover(Bool)
        case popoverHover(Bool)
        /// A click on the dot.
        case click
        case escape
        /// The popover was closed from outside: a click elsewhere, another
        /// surface taking over, the app losing focus.
        case dismissed
    }

    static let openDelay: TimeInterval = 0.35
    static let closeDelay: TimeInterval = 0.3
    /// A click on the dot also counts as a click outside the popover, and the
    /// system closes the popover first. A click this soon after such a close is
    /// that same click arriving at the dot, not a new one.
    static let clickAfterDismissal: TimeInterval = 0.4

    private(set) var phase: Phase = .closed
    private(set) var overAnchor = false
    private(set) var overPopover = false
    private var lastDismissal: (at: Date, wasPinned: Bool)?

    var isPresented: Bool {
        switch phase {
        case .hoverOpen, .closing, .pinned: true
        case .closed, .opening: false
        }
    }

    var isPinned: Bool { phase == .pinned }

    /// When `tick(at:)` has something to do, if anything.
    var nextDeadline: Date? {
        switch phase {
        case .opening(let at), .closing(let at): at
        case .closed, .hoverOpen, .pinned: nil
        }
    }

    mutating func handle(_ event: Event, at now: Date) {
        switch event {
        case .anchorHover(let inside):
            overAnchor = inside
            if inside {
                switch phase {
                case .closed: phase = .opening(at: now.addingTimeInterval(Self.openDelay))
                case .closing: phase = .hoverOpen
                case .opening, .hoverOpen, .pinned: break
                }
            } else {
                switch phase {
                case .opening: phase = .closed
                case .hoverOpen where !overPopover: phase = .closing(at: now.addingTimeInterval(Self.closeDelay))
                default: break
                }
            }

        case .popoverHover(let inside):
            overPopover = inside
            if inside {
                if case .closing = phase { phase = .hoverOpen }
            } else if phase == .hoverOpen, !overAnchor {
                phase = .closing(at: now.addingTimeInterval(Self.closeDelay))
            }

        case .click:
            if phase == .pinned {
                close(at: now, recording: false)
            } else if let last = lastDismissal, now.timeIntervalSince(last.at) <= Self.clickAfterDismissal {
                // The system already closed it for this very click. A pinned
                // popover stays closed — the click was meant to unpin it — and
                // a hover-opened one is pinned, as the click meant.
                lastDismissal = nil
                if !last.wasPinned { phase = .pinned }
            } else {
                phase = .pinned
            }

        case .escape:
            close(at: now, recording: false)

        case .dismissed:
            guard isPresented else { return }
            close(at: now, recording: true)
        }
    }

    /// Lets a delay that has run out take effect.
    mutating func tick(at now: Date) {
        switch phase {
        case .opening(let at) where now >= at:
            phase = overAnchor ? .hoverOpen : .closed
        case .closing(let at) where now >= at:
            phase = (overAnchor || overPopover) ? .hoverOpen : .closed
        default:
            break
        }
    }

    private mutating func close(at now: Date, recording: Bool) {
        lastDismissal = recording ? (now, phase == .pinned) : nil
        phase = .closed
        // A closed popover is not under the pointer, whatever the last report
        // said; the dot's own hover is still true until the pointer leaves it,
        // and staying closed until then is deliberate — a popover dismissed
        // with the pointer on the dot does not spring back open.
        overPopover = false
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.phase == rhs.phase && lhs.overAnchor == rhs.overAnchor && lhs.overPopover == rhs.overPopover
            && lhs.lastDismissal?.at == rhs.lastDismissal?.at
            && lhs.lastDismissal?.wasPinned == rhs.lastDismissal?.wasPinned
    }
}
