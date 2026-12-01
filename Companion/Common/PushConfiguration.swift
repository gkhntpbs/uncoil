import Foundation

/// The keys of `NEAppPushManager.providerConfiguration`: where the paired Mac
/// was last seen, for the extension to start from. Never the token — that is
/// in the shared Keychain. The pairing in the App Group, which the app keeps
/// current, takes precedence; this is the fallback.
enum PushConfiguration {
    static let macID = "macID"
    static let deviceID = "deviceID"
    static let macName = "macName"
    static let serviceName = "serviceName"
    static let host = "host"
    static let port = "port"
    static let localHostName = "localHostName"

    static func dictionary(for mac: CompanionPairedMac) -> [String: Any] {
        var config: [String: Any] = [
            Self.deviceID: mac.deviceID,
            Self.macName: mac.macName,
            Self.host: mac.lastHost,
            Self.port: NSNumber(value: mac.lastPort),
        ]
        if let id = mac.macID { config[Self.macID] = id }
        if let name = mac.serviceName { config[Self.serviceName] = name }
        if let local = mac.localHostName { config[Self.localHostName] = local }
        return config
    }

    static func pairedMac(from config: [String: Any]?) -> CompanionPairedMac? {
        guard let config,
              let device = config[Self.deviceID] as? String,
              let address = config[Self.host] as? String,
              let number = (config[Self.port] as? NSNumber)?.uint16Value
        else { return nil }
        return CompanionPairedMac(
            macID: config[Self.macID] as? String,
            deviceID: device,
            macName: config[Self.macName] as? String ?? "Mac",
            serviceName: config[Self.serviceName] as? String,
            lastHost: address,
            lastPort: number,
            localHostName: config[Self.localHostName] as? String
        )
    }
}
