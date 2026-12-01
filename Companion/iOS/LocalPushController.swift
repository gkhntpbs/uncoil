import CoreLocation
import Foundation
@preconcurrency import NetworkExtension

/// Background delivery through Apple's Local Push Connectivity.
///
/// The app configures an `NEAppPushManager`; iOS then runs the
/// `UncoilCompanionPush` extension whenever the iPhone is on one of the listed
/// Wi-Fi networks — locked, with the app closed — and the extension keeps the
/// event stream to the Mac open and posts the notifications.
///
/// It needs the restricted `app-push-provider` Network Extension entitlement,
/// which Apple grants on request. A build without it (`LOCAL_PUSH_ENTITLED`
/// unset, the default) never touches `NEAppPushManager`: the screen explains
/// what is missing and the app keeps its foreground stream.
@MainActor
final class LocalPushController: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = LocalPushController()
    static let entitlementRequestURL = URL(string: "https://developer.apple.com/contact/request/local-push-connectivity")!

    /// Whether this build was signed with the Local Push entitlement — set by
    /// `LOCAL_PUSH_ENTITLED=YES` in `Companion/project.yml`.
    static var isEntitled: Bool {
        #if LOCAL_PUSH_YES
        true
        #else
        false
        #endif
    }

    private static let ssidsKey = "localPushSSIDs"
    private static let enabledKey = "localPushEnabled"

    /// The Wi-Fi networks on which the extension runs.
    @Published private(set) var ssids: [String]
    /// What the user asked for.
    @Published private(set) var isEnabled: Bool
    /// iOS reports the extension running (the iPhone is on a listed network).
    @Published private(set) var isActive = false
    @Published private(set) var isSaving = false
    @Published private(set) var problem: String?
    @Published private(set) var ssidProblem: String?
    @Published private(set) var isReadingSSID = false

    private var manager: NEAppPushManager?
    private var activeObservation: NSKeyValueObservation?
    private lazy var locationManager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        return manager
    }()
    private var authorizationWaiter: CheckedContinuation<Void, Never>?

    private override init() {
        let defaults = CompanionShared.defaults
        ssids = defaults.stringArray(forKey: Self.ssidsKey) ?? []
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        super.init()
    }

    /// One word for the row on the main screen.
    var summary: String {
        guard Self.isEntitled else { return "Not available" }
        if !isEnabled { return "Off" }
        return isActive ? "Active" : "On"
    }

    /// The status line on the background-delivery screen.
    var statusText: String {
        if !isEnabled { return "Off" }
        if ssids.isEmpty { return "Add a Wi-Fi network" }
        if manager == nil { return isSaving ? "Saving…" : "Not configured" }
        return isActive ? "Active — connected in the background" : "Waiting for a listed network"
    }

    // MARK: Manager

    /// Loads the saved configuration and starts watching `isActive`.
    func refresh() {
        guard Self.isEntitled else { return }
        NEAppPushManager.loadAllFromPreferences { [weak self] managers, error in
            Task { @MainActor in
                guard let self else { return }
                if let error { self.problem = error.localizedDescription; return }
                let mine = managers?.first { $0.providerBundleIdentifier == CompanionShared.pushProviderBundleID }
                self.adopt(mine)
                if let mine {
                    if self.ssids.isEmpty, !mine.matchSSIDs.isEmpty { self.setSSIDs(mine.matchSSIDs) }
                }
            }
        }
    }

    private func adopt(_ manager: NEAppPushManager?) {
        self.manager = manager
        activeObservation = manager?.observe(\.isActive, options: [.initial, .new]) { [weak self] manager, _ in
            let active = manager.isActive
            Task { @MainActor in self?.isActive = active }
        }
        if manager == nil { isActive = false }
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        CompanionShared.defaults.set(enabled, forKey: Self.enabledKey)
        save()
    }

    /// The pairing changed: point the extension at the new Mac, or remove the
    /// configuration when there is none.
    func pairingChanged() {
        guard Self.isEntitled else { return }
        if PairingStore.load() == nil {
            manager?.removeFromPreferences { _ in }
            adopt(nil)
        } else {
            save()
        }
    }

    private func save() {
        guard Self.isEntitled else { return }
        guard let mac = PairingStore.load() else {
            problem = "Pair with a Mac first."
            return
        }
        if !isEnabled, manager == nil { return }
        let target = manager ?? NEAppPushManager()
        target.localizedDescription = "Uncoil"
        target.providerBundleIdentifier = CompanionShared.pushProviderBundleID
        target.providerConfiguration = PushConfiguration.dictionary(for: mac)
        target.matchSSIDs = ssids
        target.isEnabled = isEnabled && !ssids.isEmpty
        isSaving = true
        problem = nil
        target.saveToPreferences { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                self.isSaving = false
                if let error {
                    self.problem = Self.describe(error)
                    return
                }
                target.loadFromPreferences { _ in
                    Task { @MainActor in self.adopt(target) }
                }
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NEAppPushErrorDomain, nsError.code == NEAppPushManagerError.configurationInvalid.rawValue {
            return "iOS refused the configuration. Check that this build carries the Local Push entitlement."
        }
        return error.localizedDescription
    }

    // MARK: Networks

    private func setSSIDs(_ list: [String]) {
        ssids = list
        CompanionShared.defaults.set(list, forKey: Self.ssidsKey)
    }

    /// Adds a network by name. Returns false for an empty or duplicate name.
    @discardableResult
    func addSSID(_ raw: String) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 32 else {
            ssidProblem = name.isEmpty ? nil : "A Wi-Fi name is at most 32 bytes."
            return false
        }
        guard !ssids.contains(name) else {
            ssidProblem = "“\(name)” is already listed."
            return false
        }
        ssidProblem = nil
        setSSIDs(ssids + [name])
        save()
        return true
    }

    func removeSSIDs(at offsets: IndexSet) {
        var list = ssids
        for index in offsets.sorted(by: >) where list.indices.contains(index) { list.remove(at: index) }
        setSSIDs(list)
        save()
    }

    /// Reads the current Wi-Fi name and adds it.
    ///
    /// iOS only reveals it (`NEHotspotNetwork.fetchCurrent`) to an app with the
    /// Access Wi-Fi Information entitlement that also has precise location
    /// access (or a VPN/hotspot/DNS configuration, which this app has not).
    /// Anything short of that returns nothing — the user types the name instead.
    func addCurrentNetwork() async {
        ssidProblem = nil
        isReadingSSID = true
        defer { isReadingSSID = false }

        if locationManager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { continuation in
                authorizationWaiter = continuation
                locationManager.requestWhenInUseAuthorization()
            }
        }
        switch locationManager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            break
        default:
            ssidProblem = "Reading the Wi-Fi name needs Location access (iOS treats network names as location). Type the name below instead, or allow Location for Uncoil in Settings."
            return
        }
        if locationManager.accuracyAuthorization != .fullAccuracy {
            ssidProblem = "Reading the Wi-Fi name needs Precise Location. Type the name below instead, or turn on Precise Location for Uncoil in Settings."
            return
        }
        let network = await withCheckedContinuation { (continuation: CheckedContinuation<NEHotspotNetwork?, Never>) in
            NEHotspotNetwork.fetchCurrent { continuation.resume(returning: $0) }
        }
        guard let ssid = network?.ssid, !ssid.isEmpty else {
            ssidProblem = "Could not read the current Wi-Fi network. Make sure Wi-Fi is on, or type the name below."
            return
        }
        if ssids.contains(ssid) {
            ssidProblem = "“\(ssid)” is already listed."
            return
        }
        addSSID(ssid)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard manager.authorizationStatus != .notDetermined else { return }
            let waiter = self.authorizationWaiter
            self.authorizationWaiter = nil
            waiter?.resume()
        }
    }
}
