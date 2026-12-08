import AppKit

/// The parts of a pasteboard the guard uses, so tests can stand one in.
protocol GuardedPasteboard: AnyObject {
    var changeCount: Int { get }
    @discardableResult func clearContents() -> Int
    @discardableResult func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool
    @discardableResult func setData(_ data: Data?, forType type: NSPasteboard.PasteboardType) -> Bool
}

extension NSPasteboard: GuardedPasteboard {}

/// Copies a secret and takes it back off the clipboard after a while.
///
/// The copy carries `org.nspasteboard.ConcealedType`, the marker clipboard
/// managers honour by not keeping a history entry. The clear only happens if
/// nothing was copied since — a guard that wiped whatever the user copied next
/// would be worse than none.
@MainActor
final class ClipboardGuard {
    static let shared = ClipboardGuard(pasteboard: NSPasteboard.general)
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    nonisolated static let defaultClearDelay: Duration = .seconds(30)

    private let pasteboard: GuardedPasteboard
    private var pending: Task<Void, Never>?

    init(pasteboard: GuardedPasteboard) {
        self.pasteboard = pasteboard
    }

    /// Copies `value` and returns the change count it was written at.
    @discardableResult
    func copy(_ value: String, clearAfter delay: Duration = ClipboardGuard.defaultClearDelay) -> Int {
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        pasteboard.setData(Data(), forType: Self.concealedType)
        let stamp = pasteboard.changeCount
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.clearIfUnchanged(since: stamp)
        }
        return stamp
    }

    /// Clears the pasteboard if it still holds what was copied at `stamp`.
    @discardableResult
    func clearIfUnchanged(since stamp: Int) -> Bool {
        guard pasteboard.changeCount == stamp else { return false }
        pasteboard.clearContents()
        return true
    }
}
