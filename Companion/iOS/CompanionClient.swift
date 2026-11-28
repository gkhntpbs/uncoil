import Foundation
import Network
import SwiftUI
import UIKit
import UserNotifications

enum CompanionClientError: LocalizedError {
    case message(String)
    case unauthorized
    case http(Int, String?)

    var errorDescription: String? {
        switch self {
        case .message(let text): text
        case .unauthorized: "This iPhone is no longer paired with the Mac. Pair it again."
        case .http(let status, let detail): detail ?? "The Mac answered with HTTP \(status)."
        }
    }
}

/// The Mac this phone is paired with. The token is in the Keychain, not here.
struct PairedMac: Codable, Equatable {
    var host: String
    var port: UInt16
    var macName: String
    var deviceID: String
}

/// The phone's side of the bridge: pairing, the event stream, the recent list,
/// local notifications, and the hand-off to the watch.
///
/// iOS suspends an app soon after it leaves the screen, and a suspended app's
/// connection carries nothing. So this is a foreground listener: it reconnects
/// with backoff while the app runs, refreshes when it comes back, and asks for
/// a little background time when it leaves — it does not pretend to more.
@MainActor
final class CompanionClient: ObservableObject {
    static let shared = CompanionClient()
    static let maxEvents = 50

    enum ConnectionState: Equatable {
        case unpaired
        case connecting
        case connected
        case retrying(seconds: Int, reason: String)
        case unauthorized
        case paused
    }

    @Published private(set) var paired: PairedMac?
    @Published private(set) var state: ConnectionState = .unpaired
    @Published private(set) var events: [CompanionEvent] = []
    @Published private(set) var attention: [CompanionAttentionItem] = []

    private var streamTask: Task<Void, Never>?
    /// Repeats the presence report while a stream is open.
    private var presenceTask: Task<Void, Never>?
    /// What the Mac said it offers in its last `/v1/status`. Presence is only
    /// sent to a Mac that lists it, so an older Mac never sees an unknown route.
    private var macCapabilities: Set<String> = []
    private var lastEventID: String?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private let session: URLSession
    private let defaults = UserDefaults.standard

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 45
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
        if let data = defaults.data(forKey: "pairedMac"),
           let mac = try? JSONDecoder().decode(PairedMac.self, from: data),
           TokenStore.read() != nil {
            paired = mac
            state = .paused
        }
        if let data = defaults.data(forKey: "recentEvents"),
           let saved = try? CompanionWire.makeDecoder().decode([CompanionEvent].self, from: data) {
            events = saved
        }
    }

    // MARK: - Pairing

    nonisolated static func hostString(_ host: NWEndpoint.Host) -> String {
        switch host {
        // An IPv4 address needs no interface scope in a URL; drop "%en0".
        case .ipv4(let address): String("\(address)".split(separator: "%").first ?? "")
        case .ipv6(let address): "\(address)"
        case .name(let name, _): name
        @unknown default: "\(host)"
        }
    }

    nonisolated static func baseURL(host: String, port: UInt16) -> URL? {
        var trimmed = host.trimmingCharacters(in: .whitespaces)
        if trimmed.contains(":"), !trimmed.hasPrefix("[") {
            trimmed = "[\(trimmed.replacingOccurrences(of: "%", with: "%25"))]"
        }
        return URL(string: "http://\(trimmed):\(port)")
    }

    func pair(host: String, port: UInt16, code: String) async throws {
        guard let base = Self.baseURL(host: host, port: port) else {
            throw CompanionClientError.message("That address is not valid.")
        }
        var request = URLRequest(url: base.appendingPathComponent("v1/pair"))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(CompanionPairRequest(
            code: code.filter(\.isNumber),
            deviceName: UIDevice.current.name
        ))
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let detail = (try? JSONDecoder().decode(CompanionErrorBody.self, from: data))?.error
            throw CompanionClientError.http(status, detail.map { Self.pairingMessage(status: status, server: $0) })
        }
        let body = try CompanionWire.makeDecoder().decode(CompanionPairResponse.self, from: data)
        TokenStore.save(body.token)
        let mac = PairedMac(host: host, port: port, macName: body.macName, deviceID: body.deviceID)
        defaults.set(try? JSONEncoder().encode(mac), forKey: "pairedMac")
        paired = mac
        lastEventID = nil
        await requestNotificationPermission()
        connect()
    }

    private static func pairingMessage(status: Int, server: String) -> String {
        switch status {
        case 403: "Wrong code. Check the code shown on the Mac."
        case 409: "Pairing is not open on the Mac. Show a pairing code in Uncoil › Settings › Watch & iPhone."
        case 410: "The code expired. Show a new one on the Mac."
        case 429: "Too many tries. Wait a minute, then try again."
        default: server
        }
    }

    func unpair() {
        streamTask?.cancel()
        streamTask = nil
        stopPresence()
        TokenStore.delete()
        defaults.removeObject(forKey: "pairedMac")
        paired = nil
        attention = []
        state = .unpaired
        WatchRelay.shared.sendState(self)
    }

    func clearEvents() {
        events = []
        saveEvents()
        WatchRelay.shared.sendState(self)
    }

    private func requestNotificationPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    // MARK: - Lifecycle

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            endBackgroundTask()
            if paired != nil, state != .connected { connect() }
            reportPresence()
        case .background:
            beginBackgroundTask()
            reportPresence()
        default:
            break
        }
    }

    /// A little more time to receive after the app leaves the screen. iOS
    /// decides how much; when it runs out the stream simply stops.
    private func beginBackgroundTask() {
        guard backgroundTask == .invalid, paired != nil else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "uncoil.stream") { [weak self] in
            Task { @MainActor in
                self?.pauseForSuspension()
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func pauseForSuspension() {
        streamTask?.cancel()
        streamTask = nil
        stopPresence()
        state = .paused
        endBackgroundTask()
    }

    // MARK: - Stream

    func connect() {
        streamTask?.cancel()
        streamTask = Task { [weak self] in await self?.run() }
    }

    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            guard let mac = paired, let token = TokenStore.read(),
                  let base = Self.baseURL(host: mac.host, port: mac.port) else {
                state = .unpaired
                return
            }
            state = .connecting
            do {
                try await refreshStatus(base: base, token: token)
                try await stream(base: base, token: token) { failures = 0 }
                if Task.isCancelled { return }
                failures += 1
                try? await backoff(failures, reason: "The Mac closed the connection.")
            } catch CompanionClientError.unauthorized {
                state = .unauthorized
                return
            } catch {
                if Task.isCancelled { return }
                failures += 1
                try? await backoff(failures, reason: Self.describe(error))
            }
        }
    }

    private func backoff(_ failures: Int, reason: String) async throws {
        let seconds = min(30, 1 << min(failures, 5))
        state = .retrying(seconds: seconds, reason: reason)
        WatchRelay.shared.sendState(self)
        try await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
    }

    private static func describe(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .networkConnectionLost, .timedOut, .cannotFindHost:
                return "The Mac is not reachable. Is Uncoil running with the bridge on, on the same network?"
            case .notConnectedToInternet:
                return "This iPhone is not on a network."
            default:
                break
            }
        }
        return error.localizedDescription
    }

    func refreshStatus(base: URL, token: String) async throws {
        var request = URLRequest(url: base.appendingPathComponent("v1/status"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw CompanionClientError.unauthorized }
        guard status == 200 else { throw CompanionClientError.http(status, nil) }
        let snapshot = try CompanionWire.makeDecoder().decode(CompanionStatus.self, from: data)
        attention = snapshot.attention
        macCapabilities = Set(snapshot.capabilities)
        if var mac = paired, mac.macName != snapshot.macName {
            mac.macName = snapshot.macName
            paired = mac
            defaults.set(try? JSONEncoder().encode(mac), forKey: "pairedMac")
        }
    }

    private func stream(base: URL, token: String, onOpen: () -> Void) async throws {
        var request = URLRequest(url: base.appendingPathComponent("v1/events"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let lastEventID { request.setValue(lastEventID, forHTTPHeaderField: "Last-Event-ID") }
        // An idle timeout, not a total one: the Mac sends a heartbeat every
        // 15 seconds, so 45 seconds of silence means the link is gone.
        request.timeoutInterval = 45
        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw CompanionClientError.unauthorized }
        guard status == 200 else { throw CompanionClientError.http(status, nil) }
        state = .connected
        onOpen()
        WatchRelay.shared.sendState(self)
        startPresence()
        defer { stopPresence() }

        // Split on "\n" by hand: `AsyncBytes.lines` drops the blank lines
        // that end an SSE frame.
        var parser = CompanionSSE.Parser()
        var line = Data()
        for try await byte in bytes {
            if Task.isCancelled { return }
            guard byte == UInt8(ascii: "\n") else {
                line.append(byte)
                if line.count > 256 * 1024 { throw CompanionClientError.message("Oversized event.") }
                continue
            }
            let text = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)
            guard let message = parser.feed(line: text) else { continue }
            if let id = parser.lastEventID { lastEventID = id }
            guard message.event == nil || message.event == CompanionSSE.eventName,
                  let event = try? CompanionWire.makeDecoder().decode(CompanionEvent.self, from: Data(message.data.utf8))
            else { continue }
            receive(event)
            // Keep the snapshot honest: an answered request leaves the list.
            try? await refreshStatus(base: base, token: token)
        }
    }

    // MARK: - Presence

    /// Reports the watch's state on connect, then every
    /// `CompanionWire.presenceInterval` while the stream stays open.
    private func startPresence() {
        presenceTask?.cancel()
        presenceTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sendPresence()
                try? await Task.sleep(nanoseconds: UInt64(CompanionWire.presenceInterval * 1_000_000_000))
            }
        }
    }

    private func stopPresence() {
        presenceTask?.cancel()
        presenceTask = nil
    }

    /// A one-off report, for a watch state change or an app-state change.
    /// Nothing is sent while no stream is open: the Mac reads "connected" off
    /// the stream, and a report from a phone it cannot reach would be noise.
    func reportPresence() {
        guard state == .connected else { return }
        Task { [weak self] in await self?.sendPresence() }
    }

    private func sendPresence() async {
        guard macCapabilities.contains(CompanionWire.capabilityPresence),
              let mac = paired, let token = TokenStore.read(),
              let base = Self.baseURL(host: mac.host, port: mac.port) else { return }
        let presence = WatchRelay.shared.presence(appState: Self.appState())
        var request = URLRequest(url: base.appendingPathComponent("v1/presence"))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? CompanionWire.makeEncoder().encode(presence)
        // Best effort: a lost report is replaced by the next one, and the
        // stream, not this request, decides whether the link is up.
        _ = try? await session.data(for: request)
    }

    private static func appState() -> CompanionAppState {
        switch UIApplication.shared.applicationState {
        case .active: .active
        case .inactive: .inactive
        case .background: .background
        @unknown default: .unknown
        }
    }

    private func receive(_ event: CompanionEvent) {
        guard !events.contains(where: { $0.id == event.id }) else { return }
        events.insert(event, at: 0)
        if events.count > Self.maxEvents { events.removeLast(events.count - Self.maxEvents) }
        saveEvents()
        postNotification(for: event)
        WatchRelay.shared.forward(event)
    }

    private func saveEvents() {
        defaults.set(try? CompanionWire.makeEncoder().encode(events), forKey: "recentEvents")
    }

    /// A local notification. When the iPhone is locked and the watch is on the
    /// wrist, iOS mirrors it to the watch on its own.
    private func postNotification(for event: CompanionEvent) {
        let content = UNMutableNotificationContent()
        content.title = event.kind.headline
        content.body = event.detailLine
        content.sound = .default
        content.threadIdentifier = event.projectName ?? "uncoil"
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: event.id,
            content: content,
            trigger: nil
        ))
    }

    /// One line for the status header, shared with the watch.
    var stateText: String {
        switch state {
        case .unpaired: "Not paired"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .retrying(let seconds, _): "Reconnecting in \(seconds) s"
        case .unauthorized: "Pairing revoked on the Mac"
        case .paused: "Paused — open the app to reconnect"
        }
    }
}
