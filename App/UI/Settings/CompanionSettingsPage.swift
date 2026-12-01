import SwiftUI

/// Settings → Watch & iPhone.
///
/// The bridge is off until it is turned on here. Pairing, the device list and
/// the test button only mean something while it runs, so they follow it; the
/// footnotes say plainly what v1 is — plain HTTP on the local network behind a
/// pairing token, delivered while the iPhone app is running — so nobody infers
/// a guarantee it does not make.
struct CompanionSettingsPage: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var bridge = CompanionBridge.shared
    @ObservedObject private var devices = CompanionBridge.shared.devices
    @State private var testSent = false

    private var companion: CompanionSettings { settings.companion }

    var body: some View {
        SettingsPage(title: String(localized: "Watch & iPhone")) {
            Section {
                Toggle(isOn: Binding(
                    get: { companion.enabled },
                    set: { value in
                        var next = companion
                        next.enabled = value
                        settings.setCompanion(next)
                    }
                )) {
                    SettingsLabel(
                        title: String(localized: "Companion bridge"),
                        detail: String(localized: "Listens on the local network so a paired Apple Watch — connected to this Mac directly — receives Uncoil's notifications.")
                    )
                }
                .settingsID("companion.enabled")
                SettingsStatusLine(level: statusLevel, text: statusText)
                    .settingsID("companion.status")
            } footer: {
                SettingsNote(String(localized: "Plain HTTP on your local network, protected by a pairing token that only paired devices hold. Nothing a device sends can control a session, and the agents' control channel is never reachable from the network."))
            }

            if bridge.isRunning, !bridge.pendingPairRequests().isEmpty {
                requestsSection
            }

            if bridge.isRunning {
                pairingSection
            }

            devicesSection

            Section {
                Toggle(isOn: Binding(
                    get: { companion.redactDetails },
                    set: { value in
                        var next = companion
                        next.redactDetails = value
                        settings.setCompanion(next)
                    }
                )) {
                    SettingsLabel(
                        title: String(localized: "Hide project and session names"),
                        detail: String(localized: "Devices are told only what happened, not where.")
                    )
                }
                .settingsID("companion.redact")
                SettingsActionRow(
                    note: testSent ? String(localized: "Sent. It appears on every connected device.") : nil,
                    noteLevel: .ok
                ) {
                    Button(String(localized: "Send test notification")) {
                        bridge.publishTest()
                        testSent = true
                    }
                    .disabled(!bridge.isDelivering)
                    .settingsID("companion.test")
                }
            } header: {
                Text("Delivery")
            } footer: {
                SettingsNote(String(localized: "Which events reach a device is chosen per event, with the Watch/iPhone channel in Settings › Attention. The watch receives them while Uncoil is open on it; set Settings › General › Return to Clock › Uncoil › Return to App on the watch so it stays open. The iPhone receives them only if “Also notify on iPhone” is on in its app."))
            }
        }
    }

    // MARK: Pairing requests

    private var requestsSection: some View {
        Section {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(bridge.pendingPairRequests(now: context.date).map(CompanionPairRequestDisplay.init)) { request in
                        CompanionPairRequestRow(
                            request: request,
                            now: context.date,
                            approve: { bridge.approvePairRequest(request.id) },
                            deny: { bridge.denyPairRequest(request.id) }
                        )
                    }
                }
            }
        } header: {
            Text("Pairing Requests")
        } footer: {
            SettingsNote(String(localized: "Allow a device only if it shows the same code. An allowed device gets a token of its own, once; an unanswered request expires after two minutes."))
        }
    }

    // MARK: Pairing

    private var pairingSection: some View {
        Section {
            if let code = bridge.pairing.code, let expiresAt = bridge.pairing.expiresAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = max(0, Int(expiresAt.timeIntervalSince(context.date).rounded(.up)))
                    VStack(alignment: .leading, spacing: 8) {
                        Text(Self.grouped(code))
                            .font(.system(size: 34, weight: .semibold, design: .monospaced))
                            .foregroundStyle(remaining > 0 ? Theme.text : Theme.textFaint)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("settings.companion.code")
                        Text(remaining > 0
                             ? String(localized: "Expires in \(Self.clock(remaining)) · \(String(bridge.pairing.attemptsLeft)) tries left")
                             : String(localized: "This code expired."))
                            .font(.caption)
                            .foregroundStyle(Theme.textDim)
                    }
                    .padding(.vertical, 4)
                }
                HStack {
                    Button(String(localized: "New code")) { bridge.openPairing() }
                        .settingsID("companion.newCode")
                    Button(String(localized: "Stop pairing")) { bridge.closePairing() }
                        .settingsID("companion.stopPairing")
                }
            } else {
                Button(String(localized: "Show pairing code")) { bridge.openPairing() }
                    .settingsID("companion.pair")
            }
            if let port = bridge.port {
                Text(watchAddressText(port: port))
                    .font(.caption)
                    .foregroundStyle(Theme.textDim)
                    .textSelection(.enabled)
                    .settingsID("companion.address")
            }
        } header: {
            Text("Pair a Device")
        } footer: {
            SettingsNote(String(localized: "Open Uncoil on the watch and tap Find Mac: it finds this Mac on the same Wi-Fi and asks to pair, and you allow it here. If it cannot find the Mac, use Other Options on the watch: enter this address and port, and type the code. A code lasts five minutes and a few wrong tries; after that a new one replaces it."))
        }
    }

    // MARK: Devices

    private var devicesSection: some View {
        // A plain read rather than a timeline: a timeline around a Section
        // would make the whole section one row of the form. The page redraws
        // whenever the bridge or the device list changes, which is when the
        // rows do; a presence report going stale shows on the next redraw.
        let now = Date()
        // The rows are read even while the bridge is off — a device stays
        // paired — but the overall line only means something while it is on.
        let rows = bridge.connectionSummary(enabled: true, now: now)?.devices ?? []
        return Section {
            if let summary = bridge.connectionSummary(enabled: companion.enabled, now: now) {
                CompanionStatusHeadline(summary: summary)
            }
            if rows.isEmpty {
                Text("No device is paired yet.")
                    .foregroundStyle(Theme.textDim)
            }
            ForEach(rows) { row in
                CompanionDeviceStatusRow(
                    status: row,
                    now: now,
                    detail: devices.devices.first { $0.id == row.id }.map(subtitle(for:))
                ) {
                    Button(String(localized: "Revoke"), role: .destructive) { bridge.revoke(row.id) }
                        .settingsID("companion.revoke.\(row.id.uuidString)")
                }
            }
            if rows.count > 1 {
                Button(String(localized: "Revoke all"), role: .destructive) { bridge.revokeAll() }
                    .settingsID("companion.revokeAll")
            }
        } header: {
            Text("Paired Devices")
        } footer: {
            SettingsNote(String(localized: "Revoking a device drops its connection at once; it has to be paired again to receive anything. A watch connected directly is a device of its own. For an iPhone, its watch's state is what the iPhone app reports while it is connected."))
        }
    }

    /// The row's caption: when it was paired. When it was last seen is in
    /// the iPhone half of the status line above it.
    private func subtitle(for device: CompanionDevice) -> String {
        let paired = device.createdAt.formatted(date: .abbreviated, time: .shortened)
        return String(localized: "Paired \(paired)")
    }

    /// Where to point the watch: the Mac's addresses on the local network,
    /// and its `.local` name.
    private func watchAddressText(port: UInt16) -> String {
        let hosts = CompanionIdentityStore.localIPv4Addresses() + [bridge.localHostName].compactMap { $0 }
        let list = hosts.isEmpty ? bridge.macName : hosts.joined(separator: ", ")
        return String(localized: "For the watch: address \(list) · port \(String(port))")
    }

    // MARK: Status

    private var statusText: String {
        switch bridge.runState {
        case .off:
            companion.enabled && !CompanionBridge.mayRun()
                ? String(localized: "Not started in a test launch")
                : String(localized: "Off")
        case .starting: String(localized: "Starting…")
        case .running(let port):
            String(localized: "Listening on port \(String(port)) as “\(bridge.macName)”")
        case .failed(let reason): String(localized: "Could not start: \(reason)")
        }
    }

    private var statusLevel: SettingsStatusLine.Level {
        switch bridge.runState {
        case .off: .neutral
        case .starting: .warning
        case .running: .ok
        case .failed: .error
        }
    }

    static func grouped(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }

    static func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// One pairing request on the settings page: the device, the code to compare,
/// the time left, and Allow / Deny.
struct CompanionPairRequestRow: View {
    let request: CompanionPairRequestDisplay
    var now = Date()
    let approve: () -> Void
    let deny: () -> Void

    var body: some View {
        let remaining = max(0, Int(request.expiresAt.timeIntervalSince(now).rounded(.up)))
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: request.kind == .watch ? "applewatch" : "iphone")
                .font(.system(size: 16))
                .foregroundStyle(Theme.warn)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(request.deviceName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(request.deviceName)
                Text(String(localized: "Expires in \(CompanionSettingsPage.clock(remaining))"))
                    .font(.caption)
                    .foregroundStyle(Theme.textDim)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Text(CompanionApprovalCode.grouped(request.code))
                .font(.system(size: 22, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(String(localized: "Code \(CompanionApprovalCode.grouped(request.code))"))
            Button(String(localized: "Deny"), action: deny)
                .settingsID("companion.request.deny.\(request.id.uuidString)")
            Button(String(localized: "Allow"), action: approve)
                .buttonStyle(.borderedProminent)
                .settingsID("companion.request.allow.\(request.id.uuidString)")
        }
        .padding(.vertical, 2)
    }
}
