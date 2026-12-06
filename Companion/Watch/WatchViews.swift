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
        // An event that arrives with the app on screen: full screen, not the
        // system's small banner at the bottom.
        .fullScreenCover(isPresented: Binding(
            get: { model.paired != nil && model.alerts.current != nil },
            set: { if !$0 { model.dismissAlert() } }
        )) {
            if let event = model.alerts.current {
                WatchAlertCard(event: event)
                    .id(event.id)
                    .environmentObject(model)
                    .tint(WatchTheme.highlight)
                    .modifier(WatchAlwaysOnOverride())
            }
        }
        .sheet(isPresented: $model.showTip) {
            WatchReturnTipView { model.dismissTip() }
        }
        .confirmationDialog(
            "Allow this request?",
            isPresented: Binding(get: { model.confirmAllow != nil }, set: { if !$0 { model.confirmAllow = nil } }),
            titleVisibility: .visible
        ) {
            Button("Allow") {
                if let target = model.confirmAllow { Task { await model.answer(target, decision: .allow) } }
                model.confirmAllow = nil
            }
            Button("Cancel", role: .cancel) { model.confirmAllow = nil }
        } message: {
            if let target = model.confirmAllow {
                Text(target.confirmation(session: model.pending(target.sessionID).map(WatchPendingText.detail) ?? "A session in Uncoil"))
            } else {
                Text("The agent goes ahead once.")
            }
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
                WatchWaitingSection()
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

    private var statusColor: Color {
        switch model.connection {
        case .connected: WatchTheme.ok
        case .revoked, .unpaired: WatchTheme.danger
        case .searching, .paused, .waiting: WatchTheme.warn
        }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Circle().fill(statusColor).frame(width: 8, height: 8)
                        Text(model.stateText)
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let mac = model.paired {
                        Text(mac.macName)
                            .font(.footnote)
                            .lineLimit(2)
                        Text("\(mac.lastHost) · \(String(mac.lastPort))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    if case .waiting(_, let reason) = model.connection {
                        Text(reason)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("watch.settings.status")
                if model.connection == .revoked {
                    Button("Pair Again") { model.unpair() }
                } else if model.connection != .connected {
                    Button {
                        model.reconnect()
                    } label: {
                        Label("Reconnect", systemImage: "arrow.clockwise")
                    }
                    .accessibilityIdentifier("watch.reconnect")
                    Button {
                        model.findMacAgain()
                    } label: {
                        Label("Find Mac Again", systemImage: "dot.radiowaves.left.and.right")
                    }
                    .accessibilityIdentifier("watch.findMacAgain")
                }
            }
            Section {
                Picker("In Background", selection: Binding(
                    get: { model.backgroundMode },
                    set: { model.setBackgroundMode($0) }
                )) {
                    ForEach(CompanionBackgroundMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .accessibilityIdentifier("watch.settings.backgroundMode")
            } footer: {
                VStack(alignment: .leading, spacing: 2) {
                    switch model.backgroundMode {
                    case .smart:
                        Text("Keeps checking with the wrist down while agents work on the Mac, and stops when it is idle or out of reach. Saves battery.")
                    case .always:
                        Text("Keeps checking for up to an hour after you last opened Uncoil, busy or not. Uses more battery.")
                    case .off:
                        Text("Checks only while Uncoil is open, and about every 15 minutes in the background.")
                    }
                    if model.backgroundMode != .off, let until = model.backgroundUntil {
                        Text("Running until \(until.formatted(date: .omitted, time: .shortened))")
                    }
                }
            }
            Section {
                Toggle("Hide Names", isOn: Binding(
                    get: { model.hideNamesInWidgets },
                    set: { model.setHideNamesInWidgets($0) }
                ))
                .accessibilityIdentifier("watch.settings.hideNamesInWidgets")
            } header: {
                Text("Complications")
            } footer: {
                Text("Show accounts by provider only, without their names, on the watch face. Accounts hidden under Home Screen never appear there.")
            }
            NavigationLink("Home Screen") { WatchHomeLayoutView() }
                .accessibilityIdentifier("watch.settings.home")
            NavigationLink("Connection Log") { WatchConnectionLogView() }
                .accessibilityIdentifier("watch.settings.log")
            NavigationLink("How to keep Uncoil on screen") {
                ScrollView { WatchReturnTipText() }
            }
            .accessibilityIdentifier("watch.settings.tip")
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

/// Settings › Home Screen: which of the accounts the Mac sends the overview's
/// rings and the Limits page show, and whether the overview has the attention counts and the
/// latest event.
struct WatchHomeLayoutView: View {
    @EnvironmentObject private var model: WatchModel

    var body: some View {
        List {
            Section {
                if let accounts = model.usage?.accounts, !accounts.isEmpty {
                    ForEach(accounts) { account in
                        Toggle(isOn: Binding(
                            get: { model.homeLayout.isVisible(account.id) },
                            set: { model.setAccountVisible(account.id, $0) }
                        )) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(WatchTheme.color(provider: account.provider))
                                    .frame(width: 6, height: 6)
                                Text(account.displayName)
                                    .lineLimit(2)
                            }
                        }
                        .accessibilityIdentifier("watch.layout.account.\(account.id)")
                    }
                } else {
                    Text("Accounts appear here once the Mac has sent their usage.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Accounts")
            } footer: {
                Text("The Mac chooses which accounts are sent, in Settings › Watch & iPhone. Here you hide them on this watch only; new ones show until you do.")
            }
            Section {
                Toggle("Attention counts", isOn: Binding(
                    get: { model.homeLayout.showAttention },
                    set: { model.setShowAttention($0) }
                ))
                Toggle("Latest event", isOn: Binding(
                    get: { model.homeLayout.showLatestEvent },
                    set: { model.setShowLatestEvent($0) }
                ))
            } header: {
                Text("Overview")
            }
        }
        .navigationTitle("Home Screen")
    }
}

/// Settings › Connection Log: what the connection did, newest first.
struct WatchConnectionLogView: View {
    @EnvironmentObject private var model: WatchModel
    @ObservedObject private var store = WatchModel.shared.logStore

    var body: some View {
        List {
            if store.log.entries.isEmpty {
                Text("Nothing logged yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    model.sendLogToMac()
                } label: {
                    Label("Send Log to Mac", systemImage: "arrow.up.doc")
                }
                .disabled(model.connection != .connected)
                .accessibilityIdentifier("watch.log.send")
                if let upload = model.logUpload {
                    Text(upload)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Clear Log", role: .destructive) { model.clearConnectionLog() }
            }
            ForEach(store.log.newestFirst) { entry in
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.at.formatted(.dateTime.month(.abbreviated).day().hour().minute().second()))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(entry.text)
                        .font(.caption2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .navigationTitle("Connection Log")
    }
}

// MARK: - Waiting on you

/// The sessions waiting on you right now, at the top of the events page:
/// permission requests with Allow and Deny when the Mac lets this watch
/// answer them ("Answer on the Mac" when not), and sessions waiting for
/// input with the Mac's preset replies.
struct WatchWaitingSection: View {
    @EnvironmentObject private var model: WatchModel

    private var items: [CompanionAttentionItem] {
        (model.status?.attention ?? []).filter { $0.kind == .permission || $0.kind == .input }
    }

    var body: some View {
        if !items.isEmpty || !model.feedback.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text("Waiting on you")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WatchTheme.textDim)
                    .textCase(.uppercase)
                    .accessibilityAddTraits(.isHeader)
                // An answered request leaves the list; its result stays on
                // top, where the buttons were, for a few seconds.
                ForEach(model.feedback.keys.sorted().filter { id in !items.contains { $0.sessionID == id } }, id: \.self) { id in
                    if let feedback = model.feedback[id] {
                        WatchFeedbackLine(feedback: feedback)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WatchTheme.panel.opacity(0.85)))
                            .onAppear { clearLater(id) }
                    }
                }
                ForEach(items, id: \.sessionID) { item in
                    WatchPendingRow(item: item)
                }
            }
            .padding(.bottom, 4)
        }
    }

    private func clearLater(_ id: String) {
        Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            model.clearFeedback(id)
        }
    }
}

enum WatchPendingText {
    static func detail(_ item: CompanionAttentionItem) -> String {
        let parts = [item.projectName, item.sessionTitle].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? "A session in Uncoil" : parts.joined(separator: " · ")
    }
}

struct WatchPendingRow: View {
    @EnvironmentObject private var model: WatchModel
    let item: CompanionAttentionItem
    /// The request Allow was tapped on, held from the tap: a status refresh
    /// while the confirmation is up must not swap in another request.
    @State private var confirming: CompanionPermissionTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: item.kind.symbolName)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.color(for: item.kind))
                Text(item.kind == .permission ? "Permission" : "Waiting for input")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
            }
            Text(WatchPendingText.detail(item))
                .font(.caption2)
                .foregroundStyle(WatchTheme.text.opacity(0.8))
                .lineLimit(2)
            actions
            if let feedback = model.feedback[item.sessionID] {
                WatchFeedbackLine(feedback: feedback)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WatchTheme.panel.opacity(0.85)))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(WatchTheme.color(for: item.kind).opacity(0.9))
                .frame(width: 3)
                .padding(.vertical, 6)
        }
        .confirmationDialog(
            "Allow this request?",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            Button("Allow") {
                if let held = confirming { Task { await model.answer(held, decision: .allow) } }
                confirming = nil
            }
            Button("Cancel", role: .cancel) { confirming = nil }
        } message: {
            Text(confirming?.confirmation(session: WatchPendingText.detail(item)) ?? "\(WatchPendingText.detail(item)). The agent goes ahead once.")
        }
    }

    private var busy: Bool { model.feedback[item.sessionID] == .working }

    /// The request this row shows, bound to its handle now.
    private var target: CompanionPermissionTarget? { CompanionPermissionTarget(item: item) }

    @ViewBuilder
    private var actions: some View {
        if item.kind == .permission {
            if let target, model.offers(CompanionWire.capabilityPermissions) {
                HStack(spacing: 4) {
                    Button(role: .destructive) {
                        Task { await model.answer(target, decision: .deny) }
                    } label: {
                        Text("Deny").frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("watch.permission.deny")
                    Button {
                        confirming = target
                    } label: {
                        Text("Allow").frame(maxWidth: .infinity)
                    }
                    .tint(WatchTheme.ok)
                    .accessibilityIdentifier("watch.permission.allow")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(busy)
            } else {
                Label("Answer on the Mac", systemImage: "desktopcomputer")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.textDim)
                    .lineLimit(2)
            }
        } else if item.canReply == true, model.offers(CompanionWire.capabilityQuickReplies),
                  let presets = model.status?.quickReplies, !presets.isEmpty {
            NavigationLink {
                WatchQuickReplyView(item: item, presets: presets)
            } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left.fill")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(busy)
            .accessibilityIdentifier("watch.reply.open")
        }
    }
}

/// The Mac's preset replies for one session. Nothing is typed here: the
/// watch sends the preset's id, and the Mac sends its own text.
struct WatchQuickReplyView: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.dismiss) private var dismiss
    let item: CompanionAttentionItem
    let presets: [CompanionQuickReplyPreset]

    var body: some View {
        List {
            Section {
                ForEach(presets) { preset in
                    Button {
                        Task {
                            await model.reply(sessionID: item.sessionID, preset: preset)
                            if case .done = model.feedback[item.sessionID] {
                                try? await Task.sleep(nanoseconds: 900_000_000)
                                dismiss()
                            }
                        }
                    } label: {
                        Text(preset.text).lineLimit(2)
                    }
                    .disabled(model.feedback[item.sessionID] == .working)
                }
            } header: {
                Text(WatchPendingText.detail(item)).lineLimit(2)
            } footer: {
                if let feedback = model.feedback[item.sessionID] {
                    WatchFeedbackLine(feedback: feedback)
                } else {
                    Text("Sent as if typed on the Mac. Replies are set in Uncoil's settings.")
                }
            }
        }
        .navigationTitle("Reply")
    }
}

struct WatchFeedbackLine: View {
    let feedback: CompanionActionFeedback

    var body: some View {
        switch feedback {
        case .working:
            HStack(spacing: 4) {
                ProgressView().frame(width: 14, height: 14)
                Text("Sending…").font(.caption2).foregroundStyle(WatchTheme.textDim)
            }
        case .done(let text):
            Label(text, systemImage: "checkmark.circle.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(WatchTheme.ok)
                .lineLimit(2)
        case .failed(let text):
            Label(text, systemImage: "exclamationmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(WatchTheme.warn)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - The Return to App tip

struct WatchReturnTipText: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Keep Uncoil at a glance", systemImage: "applewatch")
                .font(.headline)
            Text("Add the Uncoil complication to your watch face: it shows your limits and what is waiting, and keeps Uncoil up to date in the background.")
                .font(.footnote)
            Text("Touch and hold the face › Edit › Complications › Uncoil")
                .font(.footnote.weight(.semibold))
            Text("To keep the app itself on screen when you lower your wrist — this uses more battery:")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("Settings › General › Return to Clock › Uncoil › Return to App")
                .font(.caption2.weight(.semibold))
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
