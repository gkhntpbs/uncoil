import Foundation
import Security

// What the iPhone app and its Local Push extension share: the pairing, the
// token, and the list of events already shown. Compiled into both targets.
//
// Both live in the App Group `CompanionShared.appGroup` — the pairing and the
// event log in its container, the token in the Keychain under the group's
// access group. Without the App Group (a build signed without it) everything
// falls back to the app's own storage, which is exactly the app-only
// behaviour of the first version.

enum CompanionShared {
    static let appGroup = "group.com.gokhantopbas.uncoil.companion"
    /// The Local Push extension's bundle id.
    static let pushProviderBundleID = "com.gokhantopbas.uncoil.companion.push"

    /// The group's defaults, or the process's own when the group is missing.
    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroup) ?? .standard
    }

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }
}

/// The paired Mac, in the App Group.
enum PairingStore {
    private static let key = "pairedMac"

    static func load() -> CompanionPairedMac? {
        let shared = CompanionShared.defaults
        if let data = shared.data(forKey: key),
           let mac = try? JSONDecoder().decode(CompanionPairedMac.self, from: data) {
            return mac
        }
        // The first version kept it in the app's own defaults, as
        // `{host, port, macName, deviceID}`. Move it over once.
        if shared !== UserDefaults.standard,
           let data = UserDefaults.standard.data(forKey: key),
           let mac = try? JSONDecoder().decode(CompanionPairedMac.self, from: data) {
            save(mac)
            UserDefaults.standard.removeObject(forKey: key)
            return mac
        }
        return nil
    }

    static func save(_ mac: CompanionPairedMac) {
        CompanionShared.defaults.set(try? JSONEncoder().encode(mac), forKey: key)
    }

    static func delete() {
        CompanionShared.defaults.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// The bearer token, in the Keychain only — never in defaults, never logged,
/// never in the Local Push configuration. Kept under the App Group's access
/// group so the extension can read it.
enum TokenStore {
    private static let service = "com.gokhantopbas.uncoil.companion.token"
    private static let account = "bridge"

    private static func query(group: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    static func save(_ token: String) {
        delete()
        var item = query(group: CompanionShared.appGroup)
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        if SecItemAdd(item as CFDictionary, nil) != errSecSuccess {
            // Signed without the App Group: keep it in the app's own group.
            item[kSecAttrAccessGroup as String] = nil
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    static func read() -> String? {
        if let token = read(group: CompanionShared.appGroup) { return token }
        // The first version stored it in the app's default group. Move it
        // into the shared one, so the extension can read it from now on.
        guard let legacy = read(group: nil) else { return nil }
        save(legacy)
        return legacy
    }

    private static func read(group: String?) -> String? {
        var request = query(group: group)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() {
        SecItemDelete(query(group: CompanionShared.appGroup) as CFDictionary)
        SecItemDelete(query(group: nil) as CFDictionary)
    }
}

/// The events this iPhone has received, shared by the app and the extension.
///
/// It is how the two avoid showing one event twice when both are connected:
/// whoever records an event id first posts the notification; the other sees
/// it is already there. A file in the App Group container under an advisory
/// lock, because the two are separate processes.
enum SharedEventLog {
    static let capacity = 50

    private static var fileURL: URL? {
        CompanionShared.containerURL?.appendingPathComponent("recent-events.json")
    }

    /// The process-local fallback when there is no App Group container.
    nonisolated(unsafe) private static var memory: [CompanionEvent] = []
    private static let memoryLock = NSLock()

    /// Records the event. True when it was new — the caller should notify.
    @discardableResult
    static func record(_ event: CompanionEvent) -> Bool {
        var isNew = false
        update { events in
            guard !events.contains(where: { $0.id == event.id }) else { return }
            isNew = true
            events.insert(event, at: 0)
            events.sort { $0.ts > $1.ts }
            if events.count > capacity { events.removeLast(events.count - capacity) }
        }
        return isNew
    }

    static func load() -> [CompanionEvent] {
        var result: [CompanionEvent] = []
        update { result = $0 }
        return result
    }

    static func clear() {
        update { $0.removeAll() }
    }

    /// Read-modify-write under an exclusive `flock` on a sibling lock file.
    private static func update(_ body: (inout [CompanionEvent]) -> Void) {
        guard let fileURL else {
            memoryLock.lock()
            defer { memoryLock.unlock() }
            body(&memory)
            return
        }
        let lockPath = fileURL.path + ".lock"
        let descriptor = open(lockPath, O_CREAT | O_RDWR, 0o600)
        if descriptor >= 0 { flock(descriptor, LOCK_EX) }
        defer {
            if descriptor >= 0 {
                flock(descriptor, LOCK_UN)
                close(descriptor)
            }
        }
        var events: [CompanionEvent] = []
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? CompanionWire.makeDecoder().decode([CompanionEvent].self, from: data) {
            events = saved
        }
        let before = events
        body(&events)
        guard events != before, let data = try? CompanionWire.makeEncoder().encode(events) else { return }
        // Readable while the phone is locked, which is when the extension
        // most often writes it.
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

extension CompanionLinkStorage {
    /// The App Group pairing and the shared Keychain token — what the app and
    /// its Local Push extension both read.
    static let appGroup = CompanionLinkStorage(
        loadPairing: { PairingStore.load() },
        savePairing: { PairingStore.save($0) },
        readToken: { TokenStore.read() }
    )
}
