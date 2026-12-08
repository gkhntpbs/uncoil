import Foundation
import LocalAuthentication

/// Asks the Mac's owner (Touch ID or the login password) before a vault value
/// is shown, copied or inserted by the user.
///
/// One successful check unlocks the vault for a short while, so revealing two
/// fields in a row asks once. UI-test launches skip the check — a system
/// dialog would stall them, and their vault is in memory anyway.
@MainActor
final class VaultAuthentication {
    static let shared = VaultAuthentication()

    /// How long one check covers.
    static let unlockWindow: TimeInterval = 60

    private var unlockedUntil: Date?

    var isUnlocked: Bool {
        if LaunchConfig.shared.isUITesting { return true }
        guard let unlockedUntil else { return false }
        return unlockedUntil > .now
    }

    /// True when the owner confirmed (or the window is still open).
    func authenticate(reason: String) async -> Bool {
        if isUnlocked { return true }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No password and no biometrics configured: nothing to check
            // against, and refusing would lock the user out of their own data.
            return true
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            if ok { unlockedUntil = Date().addingTimeInterval(Self.unlockWindow) }
            return ok
        } catch {
            return false
        }
    }

    func lock() {
        unlockedUntil = nil
    }
}
