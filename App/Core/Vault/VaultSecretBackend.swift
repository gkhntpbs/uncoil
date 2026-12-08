import Foundation
import LocalAuthentication
import Security

/// Where vault values live. The app uses the Keychain; tests and UI-test
/// launches use memory, so neither ever touches the user's real keychain.
protocol VaultSecretBackend: AnyObject {
    /// Stores or replaces a value. Returns false when the Keychain refused.
    @discardableResult
    func set(_ value: Data, account: String, label: String) -> Bool
    /// Reads a value. With `interactive` false the read never shows a system
    /// dialog: a locked keychain or an ACL prompt is a nil answer instead.
    func read(account: String, interactive: Bool) -> Data?
    func delete(account: String)
}

/// The login keychain, as generic passwords under one service.
///
/// The app has no keychain-access-group entitlement, so the data-protection
/// keychain is out of reach; the file keychain with
/// `AfterFirstUnlockThisDeviceOnly` and no synchronisation is what remains,
/// and is what the GitHub token already uses. Its ACL is tied to the code
/// signature, so a build signed differently (Debug vs Release) is asked once
/// by macOS before it may read an existing item.
final class KeychainVaultBackend: VaultSecretBackend {
    let service: String

    init(service: String = "com.gokhantopbas.uncoil.vault.v1") {
        self.service = service
    }

    private func identity(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private func nonInteractive() -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [kSecUseAuthenticationContext as String: context]
    }

    @discardableResult
    func set(_ value: Data, account: String, label: String) -> Bool {
        let attributes: [String: Any] = [
            kSecValueData as String: value,
            kSecAttrLabel as String: label,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(identity(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var query = identity(account)
        attributes.forEach { query[$0.key] = $0.value }
        query[kSecAttrSynchronizable as String] = false
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    func read(account: String, interactive: Bool) -> Data? {
        var query = identity(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if !interactive { nonInteractive().forEach { query[$0.key] = $0.value } }
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    func delete(account: String) {
        var query = identity(account)
        nonInteractive().forEach { query[$0.key] = $0.value }
        SecItemDelete(query as CFDictionary)
    }
}

/// A backend that forgets everything when the process ends.
final class InMemoryVaultBackend: VaultSecretBackend {
    private(set) var values: [String: Data] = [:]
    /// When true, reads behave like a locked keychain.
    var isLocked = false

    @discardableResult
    func set(_ value: Data, account: String, label: String) -> Bool {
        values[account] = value
        return true
    }

    func read(account: String, interactive: Bool) -> Data? {
        isLocked ? nil : values[account]
    }

    func delete(account: String) {
        values[account] = nil
    }
}
