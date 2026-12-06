import Foundation
import Security

// What the watch keeps: its own pairing with the Mac (in its defaults), its
// own token (in its own Keychain — never in defaults, never logged), the recent
// events, and the address the iPhone last handed over. The watch has no App
// Group with the iPhone; it does not need one, because it connects itself.

enum WatchPairingStore {
    private static let key = "watch.pairedMac"

    static func load() -> CompanionPairedMac? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(CompanionPairedMac.self, from: data)
    }

    static func save(_ mac: CompanionPairedMac) {
        UserDefaults.standard.set(try? JSONEncoder().encode(mac), forKey: key)
    }

    static func delete() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

enum WatchTokenStore {
    private static let service = "com.gokhantopbas.uncoil.companion.watch.token"
    private static let account = "bridge"

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func save(_ token: String) {
        delete()
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func read() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

extension CompanionLinkStorage {
    /// The watch's own pairing and token.
    static let watch = CompanionLinkStorage(
        loadPairing: { WatchPairingStore.load() },
        savePairing: { WatchPairingStore.save($0) },
        readToken: { WatchTokenStore.read() }
    )
}

/// Small flags and lists in the watch's defaults.
enum WatchDefaults {
    private static let eventsKey = "watch.recentEvents"
    private static let endpointKey = "watch.handoffEndpoint"
    private static let tipKey = "watch.returnToAppTipShown"
    private static let usageKey = "watch.usage"
    private static let stayConnectedKey = "watch.stayConnectedInBackground"
    private static let backgroundModeKey = "watch.backgroundMode"
    private static let hideNamesKey = "watch.hideNamesInWidgets"
    private static let widgetPolicyKey = "watch.widgetReloadPolicy"
    private static let connectionLogKey = "watch.connectionLog"
    static let maxEvents = 50

    static func loadEvents() -> [CompanionEvent] {
        guard let data = UserDefaults.standard.data(forKey: eventsKey) else { return [] }
        return (try? CompanionWire.makeDecoder().decode([CompanionEvent].self, from: data)) ?? []
    }

    static func saveEvents(_ events: [CompanionEvent]) {
        UserDefaults.standard.set(try? CompanionWire.makeEncoder().encode(events), forKey: eventsKey)
    }

    /// The Mac address the iPhone sent last, to prefill the pairing screen.
    static func loadEndpoint() -> CompanionWatchHandoff? {
        guard let data = UserDefaults.standard.data(forKey: endpointKey) else { return nil }
        return try? JSONDecoder().decode(CompanionWatchHandoff.self, from: data)
    }

    static func saveEndpoint(_ endpoint: CompanionWatchHandoff?) {
        var bare = endpoint
        bare?.token = nil
        bare?.deviceID = nil
        UserDefaults.standard.set(bare.flatMap { try? JSONEncoder().encode($0) }, forKey: endpointKey)
    }

    /// The last usage report, shown on launch until the Mac sends a new one.
    static func loadUsage() -> CompanionUsageReport? {
        guard let data = UserDefaults.standard.data(forKey: usageKey) else { return nil }
        return try? CompanionWire.makeDecoder().decode(CompanionUsageReport.self, from: data)
    }

    static func saveUsage(_ report: CompanionUsageReport?) {
        UserDefaults.standard.set(report.flatMap { try? CompanionWire.makeEncoder().encode($0) }, forKey: usageKey)
    }

    /// Settings › In Background. A watch that only stored the old on/off
    /// switch is migrated once: on is Smart, off stays off.
    static var backgroundMode: CompanionBackgroundMode {
        get {
            if let raw = UserDefaults.standard.string(forKey: backgroundModeKey),
               let mode = CompanionBackgroundMode(rawValue: raw) { return mode }
            let migrated = CompanionBackgroundMode.migrated(
                fromStayConnected: UserDefaults.standard.object(forKey: stayConnectedKey) as? Bool)
            UserDefaults.standard.set(migrated.rawValue, forKey: backgroundModeKey)
            return migrated
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: backgroundModeKey) }
    }

    /// The connection log, kept across launches: what happened while the app
    /// was away is the part worth reading.
    static func loadConnectionLog() -> CompanionConnectionLog {
        guard let data = UserDefaults.standard.data(forKey: connectionLogKey),
              let log = try? JSONDecoder().decode(CompanionConnectionLog.self, from: data)
        else { return CompanionConnectionLog() }
        return log
    }

    static func saveConnectionLog(_ log: CompanionConnectionLog) {
        UserDefaults.standard.set(try? JSONEncoder().encode(log), forKey: connectionLogKey)
    }

    /// Settings › Complications › Hide Names. Off unless turned on.
    static var hideNamesInWidgets: Bool {
        get { UserDefaults.standard.bool(forKey: hideNamesKey) }
        set { UserDefaults.standard.set(newValue, forKey: hideNamesKey) }
    }

    /// When the complication was last reloaded, kept across launches so the
    /// daily budget holds.
    static func loadWidgetPolicy() -> CompanionWidgetReloadPolicy {
        guard let data = UserDefaults.standard.data(forKey: widgetPolicyKey),
              let policy = try? JSONDecoder().decode(CompanionWidgetReloadPolicy.self, from: data)
        else { return CompanionWidgetReloadPolicy() }
        return policy
    }

    static func saveWidgetPolicy(_ policy: CompanionWidgetReloadPolicy) {
        UserDefaults.standard.set(try? JSONEncoder().encode(policy), forKey: widgetPolicyKey)
    }

    /// Settings › Home Screen.
    static let homeLayout = CompanionWatchHomeLayoutStore()

    /// The Return to App tip: shown by itself once, ever.
    static var returnTip: CompanionOnceFlag { CompanionOnceFlag(key: tipKey) }
}
