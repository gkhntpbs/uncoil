import SwiftUI

struct WatchRootView: View {
    @EnvironmentObject private var model: WatchModel
    @State private var pairPath: [WatchPairRoute] = []

    var body: some View {
        Group {
            if model.paired == nil {
                NavigationStack(path: $pairPath) {
                    WatchPairingView(path: $pairPath)
                        .navigationDestination(for: WatchPairRoute.self) { route in
                            switch route {
                            case .find: WatchFindMacView(path: $pairPath)
                            case .approve(let mac): WatchApproveView(mac: mac.mac)
                            case .other: WatchOtherOptionsView(path: $pairPath)
                            case .address: WatchAddressView()
                            case .code: WatchKeypadView()
                            }
                        }
                }
                .onAppear {
                    #if DEBUG
                    WatchAutomation.navigate = { pairPath.append($0) }
                    if WatchAutomation.findOnLaunch, pairPath.isEmpty { pairPath = [.find] }
                    #endif
                }
            } else {
                NavigationStack {
                    WatchHomeView()
                }
                .onAppear { pairPath = [] }
            }
        }
        .tint(WatchTheme.highlight)
        .sheet(isPresented: $model.showTip) {
            WatchReturnTipView { model.dismissTip() }
        }
        #if DEBUG
        .modifier(WatchAutomationEnvironment())
        #endif
    }
}

// MARK: - Events

/// The second page: what happened, newest first.
struct WatchEventsPage: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
                Text("Recent")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WatchTheme.textDim)
                    .textCase(.uppercase)
                    .accessibilityAddTraits(.isHeader)
                if model.events.isEmpty {
                    Text("No events yet. They arrive while Uncoil is open on the watch.")
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TimelineView(.everyMinute) { context in
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(model.events) { event in
                            WatchEventRow(event: event, now: context.date, dimmed: dimmed)
                        }
                    }
                }
            }
            .padding(.leading, 2)
            .padding(.trailing, 8)
        }
        .containerBackground(WatchTheme.pageBackground(dimmed: dimmed), for: .tabView)
    }
}

struct WatchEventRow: View {
    let event: CompanionEvent
    var now = Date()
    var dimmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: event.kind.symbolName)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.color(for: event.kind).opacity(dimmed ? 0.6 : 1))
                Text(WatchTheme.shortHeadline(event.kind))
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(event.ts > now.addingTimeInterval(-45) ? "now" : WatchTime.duration(now.timeIntervalSince(event.ts)))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(WatchTheme.textDim)
                    .lineLimit(1)
                    .fixedSize()
            }
            Text(event.detailLine)
                .font(.caption2)
                .foregroundStyle(dimmed ? WatchTheme.textDim : WatchTheme.text.opacity(0.8))
                .lineLimit(2)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(dimmed ? Color.clear : WatchTheme.panel.opacity(0.85))
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(WatchTheme.color(for: event.kind).opacity(dimmed ? 0.4 : 0.9))
                .frame(width: 3)
                .padding(.vertical, 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(event.kind.headline), \(event.detailLine), \(WatchTime.ago(event.ts, now: now))")
    }
}

struct WatchSettingsView: View {
    @EnvironmentObject private var model: WatchModel
    @State private var confirmUnpair = false

    var body: some View {
        List {
            if let mac = model.paired {
                VStack(alignment: .leading, spacing: 2) {
                    Text(mac.macName).font(.headline).lineLimit(2)
                    Text("\(mac.lastHost) · \(String(mac.lastPort))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            if case .waiting(_, let reason) = model.connection {
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            NavigationLink("Stay Open Tip") {
                ScrollView { WatchReturnTipText() }
            }
            if !model.events.isEmpty {
                Button("Clear List") { model.clearEvents() }
            }
            Button("Unpair", role: .destructive) { confirmUnpair = true }
        }
        .navigationTitle("Settings")
        .confirmationDialog("Unpair this watch?", isPresented: $confirmUnpair) {
            Button("Unpair", role: .destructive) { model.unpair() }
        } message: {
            Text("Also revoke it on the Mac, in Settings › Watch & iPhone.")
        }
    }
}

// MARK: - The Return to App tip

struct WatchReturnTipText: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Keep Uncoil open", systemImage: "applewatch")
                .font(.headline)
            Text("The watch receives events only while Uncoil is open. So it stays open when you lower your wrist:")
                .font(.footnote)
            Text("Settings › General › Return to Clock › Uncoil › Return to App")
                .font(.footnote.weight(.semibold))
            Text("Events missed while it was closed arrive when you open it again.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct WatchReturnTipView: View {
    let done: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                WatchReturnTipText()
                Button("Got It", action: done)
            }
        }
    }
}

// MARK: - Pairing

/// The Mac's address, typed on the watch: a host (IP address or `.local`
/// name) and one of the bridge's ports.
struct WatchAddressView: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var port = CompanionWire.portRange.lowerBound

    var body: some View {
        List {
            TextField("192.168.1.20", text: $host)
                .textContentType(.URL)
            Picker("Port", selection: $port) {
                ForEach(Array(CompanionWire.portRange), id: \.self) { value in
                    Text(String(value)).tag(value)
                }
            }
            Button("Save") {
                model.setManualEndpoint(host: host, port: port)
                dismiss()
            }
            .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .navigationTitle("Address")
        .onAppear {
            if let endpoint = model.endpoint {
                host = endpoint.host
                if CompanionWire.portRange.contains(endpoint.port) { port = endpoint.port }
            }
        }
    }
}

/// A compact six-digit keypad for the pairing code.
struct WatchKeypadView: View {
    @EnvironmentObject private var model: WatchModel
    @State private var code = ""
    @State private var working = false
    @State private var error: String?

    private let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "del", "0", "ok"]
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)

    var body: some View {
        VStack(spacing: 4) {
            if let error {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
            } else {
                Text(display)
                    .font(.system(size: 20, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(code.isEmpty ? "No digits entered" : "\(code.count) of 6 digits entered")
            }
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(keys, id: \.self) { key in
                    Button { tap(key) } label: { label(for: key) }
                        .buttonStyle(.plain)
                        .disabled(working || isDisabled(key))
                }
            }
        }
        .padding(.horizontal, 2)
        .navigationTitle("Code")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var display: String {
        let typed = Array(code)
        return (0..<CompanionWire.pairingCodeLength)
            .map { $0 < typed.count ? String(typed[$0]) : "·" }
            .joined(separator: " ")
    }

    @ViewBuilder
    private func label(for key: String) -> some View {
        Group {
            switch key {
            case "del": Image(systemName: "delete.left").accessibilityLabel("Delete")
            case "ok":
                if working { ProgressView() } else { Image(systemName: "checkmark").accessibilityLabel("Pair") }
            default: Text(key).font(.system(size: 18, weight: .medium, design: .rounded))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 30)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(key == "ok" ? Color.accentColor.opacity(isDisabled(key) ? 0.25 : 0.8) : Color.gray.opacity(0.25))
        )
        .contentShape(Rectangle())
    }

    private func isDisabled(_ key: String) -> Bool {
        switch key {
        case "ok": code.count != CompanionWire.pairingCodeLength
        case "del": code.isEmpty
        default: code.count >= CompanionWire.pairingCodeLength
        }
    }

    private func tap(_ key: String) {
        error = nil
        switch key {
        case "del": if !code.isEmpty { code.removeLast() }
        case "ok": Task { await submit() }
        default: if code.count < CompanionWire.pairingCodeLength { code += key }
        }
    }

    private func submit() async {
        working = true
        defer { working = false }
        do {
            try await model.pair(code: code)
        } catch {
            self.error = error.localizedDescription
            code = ""
        }
    }
}
