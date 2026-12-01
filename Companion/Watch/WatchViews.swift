import SwiftUI

struct WatchRootView: View {
    @EnvironmentObject private var model: WatchModel

    var body: some View {
        NavigationStack {
            if model.paired == nil {
                WatchPairingView()
            } else {
                WatchEventsView()
            }
        }
        .sheet(isPresented: $model.showTip) {
            WatchReturnTipView { model.dismissTip() }
        }
    }
}

// MARK: - Events

struct WatchEventsView: View {
    @EnvironmentObject private var model: WatchModel

    private var dotColor: Color {
        switch model.connection {
        case .connected: .green
        case .revoked: .red
        default: .orange
        }
    }

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(dotColor).frame(width: 8, height: 8)
                    Text(model.stateText)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(2)
                }
                Text(model.paired?.macName ?? "Mac")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if case .waiting(_, let reason) = model.connection {
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            .listRowBackground(Color.clear)
            .accessibilityElement(children: .combine)

            if model.connection == .revoked {
                Text("The Mac revoked this watch.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button("Pair Again") { model.unpair() }
            } else if model.connection != .connected {
                Button {
                    model.reconnect()
                } label: {
                    Label("Reconnect", systemImage: "arrow.clockwise")
                }
            }

            if model.events.isEmpty {
                Text("No notifications yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.events) { event in
                WatchEventRow(event: event)
            }

            NavigationLink {
                WatchSettingsView()
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
        }
        .navigationTitle("Uncoil")
    }
}

struct WatchEventRow: View {
    let event: CompanionEvent

    var body: some View {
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
        .accessibilityElement(children: .combine)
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

struct WatchPairingView: View {
    @EnvironmentObject private var model: WatchModel

    var body: some View {
        List {
            if let endpoint = model.endpoint {
                VStack(alignment: .leading, spacing: 2) {
                    Text(endpoint.macName).font(.headline).lineLimit(2)
                    Text("\(endpoint.host) · \(String(endpoint.port))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                NavigationLink {
                    WatchKeypadView()
                } label: {
                    Label("Enter Code", systemImage: "number")
                }
            } else {
                Text("Send your Mac's address from Uncoil on the iPhone, or enter it here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            NavigationLink {
                WatchAddressView()
            } label: {
                Label(model.endpoint == nil ? "Enter Address" : "Change Address", systemImage: "desktopcomputer")
            }
            Text("On the Mac: Uncoil › Settings › Watch & iPhone › Show pairing code. The address and port are shown there too. The watch must be on the same Wi-Fi.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .listRowBackground(Color.clear)
        }
        .navigationTitle("Pair")
    }
}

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
