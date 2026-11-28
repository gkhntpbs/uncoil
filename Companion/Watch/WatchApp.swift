import SwiftUI
import WatchConnectivity
import WatchKit

@main
struct UncoilCompanionWatchApp: App {
    @StateObject private var model = WatchModel.shared

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environmentObject(model)
        }
    }
}

/// What the iPhone relays: recent events and its connection to the Mac.
///
/// The watch does not talk to the Mac itself in v1. Notifications reach the
/// wrist the system's way — the iPhone's local notifications are mirrored to the
/// watch while the phone is locked — and this app is the list behind them.
@MainActor
final class WatchModel: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchModel()
    static let maxEvents = 50

    @Published private(set) var events: [CompanionEvent] = []
    @Published private(set) var stateText = "Waiting for iPhone…"
    @Published private(set) var connected = false
    @Published private(set) var macName = ""

    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: "recentEvents"),
           let saved = try? CompanionWire.makeDecoder().decode([CompanionEvent].self, from: data) {
            events = saved
        }
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    private func receive(_ event: CompanionEvent, live: Bool) {
        guard !events.contains(where: { $0.id == event.id }) else { return }
        events.insert(event, at: 0)
        events.sort { $0.ts > $1.ts }
        if events.count > Self.maxEvents { events.removeLast(events.count - Self.maxEvents) }
        save()
        if live, WKApplication.shared().applicationState == .active {
            WKInterfaceDevice.current().play(event.kind == .permission ? .notification : .click)
        }
    }

    private func apply(context: [String: Any]) {
        if let text = context["state"] as? String { stateText = text }
        connected = context["connected"] as? Bool ?? false
        macName = context["mac"] as? String ?? ""
        if let data = context["recent"] as? Data,
           let recent = try? CompanionWire.makeDecoder().decode([CompanionEvent].self, from: data) {
            for event in recent { receive(event, live: false) }
        }
    }

    private func save() {
        UserDefaults.standard.set(try? CompanionWire.makeEncoder().encode(events), forKey: "recentEvents")
    }

    nonisolated private static func decodeEvent(_ payload: [String: Any]) -> CompanionEvent? {
        guard let data = payload["event"] as? Data else { return nil }
        return try? CompanionWire.makeDecoder().decode(CompanionEvent.self, from: data)
    }

    // MARK: WCSessionDelegate

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let context = session.receivedApplicationContext
        Task { @MainActor in self.apply(context: context) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let event = Self.decodeEvent(message) else { return }
        Task { @MainActor in self.receive(event, live: true) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let event = Self.decodeEvent(userInfo) else { return }
        Task { @MainActor in self.receive(event, live: true) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.apply(context: applicationContext) }
    }
}

struct WatchRootView: View {
    @EnvironmentObject private var model: WatchModel

    var body: some View {
        NavigationStack {
            List {
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.connected ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(model.macName.isEmpty ? model.stateText : "\(model.macName) · \(model.stateText)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .listRowBackground(Color.clear)

                if model.events.isEmpty {
                    Text("No notifications yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.events) { event in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: event.kind.symbolName)
                            .foregroundStyle(Self.color(event.kind))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.kind.headline)
                                .font(.headline)
                                .lineLimit(2)
                            Text(event.detailLine)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Text(event.ts, style: .relative)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Uncoil")
        }
    }

    static func color(_ kind: CompanionEventKind) -> Color {
        switch kind {
        case .permission: .orange
        case .input: .blue
        case .turnDone: .green
        case .backgroundWait: .purple
        case .problem: .red
        case .test, .unknown: .gray
        }
    }
}
