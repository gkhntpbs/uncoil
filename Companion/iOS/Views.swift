import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: CompanionClient

    var body: some View {
        NavigationStack {
            Group {
                if model.paired == nil {
                    PairingView()
                } else {
                    EventsView()
                }
            }
            // One Done button for every keyboard in the app — the number pads
            // have no Return key of their own.
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { Keyboard.dismiss() }
                        .accessibilityIdentifier("keyboard.done")
                }
            }
        }
    }
}

// MARK: - Pairing

struct PairingView: View {
    @EnvironmentObject private var model: CompanionClient
    @StateObject private var browser = BonjourBrowser()

    private enum Field: Hashable { case host, port, code }

    @State private var selectedMac: DiscoveredMac?
    @State private var manualHost = ""
    @State private var manualPort = String(CompanionWire.portRange.lowerBound)
    @State private var code = ""
    @State private var isWorking = false
    @State private var error: String?
    @FocusState private var focus: Field?

    var body: some View {
        Form {
            Section {
                if browser.macs.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Looking for Macs running Uncoil…")
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(browser.macs) { mac in
                    Button {
                        selectedMac = mac
                        manualHost = ""
                        focus = .code
                    } label: {
                        HStack {
                            Label(mac.name, systemImage: "desktopcomputer")
                            Spacer()
                            if selectedMac == mac {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                }
                if let problem = browser.problem {
                    Text(problem).font(.footnote).foregroundStyle(.orange)
                }
            } header: {
                Text("Your Mac")
            } footer: {
                Text("Turn on the bridge in Uncoil › Settings › Watch & iPhone on your Mac. Both devices must be on the same network.")
            }

            Section {
                TextField("Address, e.g. 192.168.1.20", text: $manualHost)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focus, equals: .host)
                    .onSubmit { focus = .port }
                    .onChange(of: manualHost) { _, value in
                        if !value.isEmpty { selectedMac = nil }
                    }
                TextField("Port", text: $manualPort)
                    .keyboardType(.numberPad)
                    .focused($focus, equals: .port)
            } header: {
                Text("Or enter it by hand")
            } footer: {
                Text("The Mac shows its port in the same settings page.")
            }

            Section {
                TextField("6-digit code", text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .font(.title2.monospacedDigit())
                    .focused($focus, equals: .code)
                    .onChange(of: code) { _, value in
                        let digits = String(value.filter(\.isNumber).prefix(CompanionWire.pairingCodeLength))
                        if digits != value { code = digits }
                    }
                Button {
                    Task { await pair() }
                } label: {
                    HStack {
                        Text("Pair")
                        if isWorking { Spacer(); ProgressView() }
                    }
                }
                .disabled(!canPair || isWorking)
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            } header: {
                Text("Pairing code")
            } footer: {
                Text("Click “Show pairing code” on the Mac and type the six digits here.")
            }

            Section {
                Text("Notifications arrive while this app is open or was just in use. To receive them while the iPhone is locked, turn on Background delivery after pairing. The link is plain HTTP on your local network, protected by the pairing token.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Pair with Uncoil")
        .onAppear { browser.start() }
        .onDisappear { browser.stop() }
    }

    private var canPair: Bool {
        code.count == CompanionWire.pairingCodeLength && (selectedMac != nil || !manualHost.isEmpty)
    }

    private func pair() async {
        Keyboard.dismiss()
        isWorking = true
        error = nil
        defer { isWorking = false }
        do {
            let target: (host: String, port: UInt16)
            var serviceName: String?
            if let selectedMac, manualHost.isEmpty {
                target = try await MacLocator.resolve(selectedMac.endpoint)
                serviceName = selectedMac.name
            } else {
                guard let port = UInt16(manualPort) else {
                    throw CompanionClientError.message("The port must be a number.")
                }
                target = (manualHost.trimmingCharacters(in: .whitespaces), port)
            }
            try await model.pair(host: target.host, port: target.port, serviceName: serviceName, code: code)
            code = ""
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Events

struct EventsView: View {
    @EnvironmentObject private var model: CompanionClient
    @ObservedObject private var localPush = LocalPushController.shared
    @State private var confirmUnpair = false

    private var statusColor: Color {
        switch model.state {
        case .connected: .green
        case .unauthorized: .red
        default: .orange
        }
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.paired?.macName ?? "Mac").font(.headline)
                        Text(model.stateText).font(.subheadline).foregroundStyle(.secondary)
                        if case .retrying(_, let reason) = model.state {
                            Text(reason).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if model.state != .connected, model.state != .unauthorized {
                        Button("Reconnect") { model.connect() }
                            .buttonStyle(.bordered)
                    }
                }
                if model.state == .unauthorized {
                    Text("The Mac revoked this iPhone. Unpair below, then pair again.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                NavigationLink {
                    LocalPushView()
                } label: {
                    LabeledContent("Background delivery") {
                        Text(localPush.summary)
                    }
                }
            } footer: {
                Text("Receive notifications while the iPhone is locked or the app is closed, on Wi-Fi networks you choose.")
            }

            if !model.attention.isEmpty {
                Section("Waiting on you") {
                    ForEach(model.attention, id: \.sessionID) { item in
                        EventRow(kind: item.kind, title: item.kind.headline,
                                 detail: [item.projectName, item.sessionTitle].compactMap { $0 }.joined(separator: " · "),
                                 date: nil)
                    }
                }
            }

            Section {
                if model.events.isEmpty {
                    Text("Nothing yet. Notifications from your agents appear here.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.events) { event in
                    EventRow(kind: event.kind, title: event.kind.headline, detail: event.detailLine, date: event.ts)
                }
            } header: {
                Text("Recent")
            }

            Section {
                if !model.events.isEmpty {
                    Button("Clear list") { model.clearEvents() }
                }
                Button("Unpair this iPhone", role: .destructive) { confirmUnpair = true }
            } footer: {
                Text("Moving to another network or restarting Uncoil on the Mac does not need a new pairing: this iPhone finds the Mac again on its own. Only revoking it on the Mac does.")
            }
        }
        .navigationTitle("Uncoil")
        .refreshable {
            model.connect()
        }
        .confirmationDialog("Unpair from \(model.paired?.macName ?? "the Mac")?", isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) { model.unpair() }
        } message: {
            Text("Also revoke it on the Mac, in Settings › Watch & iPhone.")
        }
    }
}

struct EventRow: View {
    let kind: CompanionEventKind
    let title: String
    let detail: String
    let date: Date?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: kind.symbolName)
                .foregroundStyle(Self.color(kind))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                if !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            if let date {
                Text(date, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 2)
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

// MARK: - Background delivery

struct LocalPushView: View {
    @ObservedObject private var push = LocalPushController.shared
    @EnvironmentObject private var model: CompanionClient
    @State private var newSSID = ""
    @FocusState private var ssidFocused: Bool

    var body: some View {
        Form {
            if LocalPushController.isEntitled {
                configuration
            } else {
                notEntitled
            }
        }
        .navigationTitle("Background delivery")
        .onAppear { push.refresh() }
    }

    private var notEntitled: some View {
        Section {
            Label("Background delivery needs Apple's Local Push entitlement", systemImage: "lock.shield")
                .font(.headline)
            Text("iOS only keeps a connection to your Mac alive in the background for apps Apple has granted the Local Push Connectivity entitlement. This build does not carry it yet, so notifications arrive while this app is open or was just in use.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Link("Request the entitlement from Apple", destination: LocalPushController.entitlementRequestURL)
        } footer: {
            Text("Once Apple grants it, build the app with LOCAL_PUSH_ENTITLED=YES — see docs/current/COMPANION.md.")
        }
    }

    @ViewBuilder
    private var configuration: some View {
        Section {
            Toggle("Background delivery", isOn: Binding(
                get: { push.isEnabled },
                set: { push.setEnabled($0) }
            ))
            .disabled(model.paired == nil || push.isSaving)
            LabeledContent("Status") {
                Text(push.statusText)
            }
            if let problem = push.problem {
                Text(problem).font(.footnote).foregroundStyle(.red)
            }
        } footer: {
            Text("While the iPhone is on one of the networks below, iOS keeps a connection to your Mac open — locked, or with this app closed — and notifications arrive as they happen. Elsewhere, they arrive while the app is open.")
        }

        Section {
            if push.ssids.isEmpty {
                Text("No network yet.").foregroundStyle(.secondary)
            }
            ForEach(push.ssids, id: \.self) { ssid in
                Label(ssid, systemImage: "wifi")
            }
            .onDelete { push.removeSSIDs(at: $0) }
            Button {
                Keyboard.dismiss()
                Task { await push.addCurrentNetwork() }
            } label: {
                HStack {
                    Label("Add current network", systemImage: "plus.circle")
                    if push.isReadingSSID { Spacer(); ProgressView() }
                }
            }
            .disabled(push.isReadingSSID)
            HStack {
                TextField("Network name (SSID)", text: $newSSID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($ssidFocused)
                    .onSubmit(addTyped)
                Button("Add", action: addTyped)
                    .disabled(newSSID.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let problem = push.ssidProblem {
                Text(problem).font(.footnote).foregroundStyle(.orange)
            }
        } header: {
            Text("Wi-Fi networks")
        } footer: {
            Text("Add the networks where your Mac is — home, office. Reading the current network's name needs Location access; you can always type it.")
        }
    }

    private func addTyped() {
        if push.addSSID(newSSID) { newSSID = "" }
        ssidFocused = false
    }
}
