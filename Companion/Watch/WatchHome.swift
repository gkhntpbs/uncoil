import SwiftUI
import WatchKit

/// The paired watch: three vertical pages the Digital Crown flips through.
///
/// 1. **Overview** — what is waiting on you, how much of each account's
///    limits is left, and the latest event. It is the screen Return to App
///    keeps up, so it is built to be read at a glance and to fit a 40 mm
///    screen without scrolling for the usual handful of accounts.
/// 2. **Events** — the recent notifications, newest first.
/// 3. **Limits** — every account's windows with bars and reset times.
///
/// The header is the system toolbar: the Uncoil mark, the Mac's name and a
/// status dot that only grows a word when something is wrong (tap: the
/// connection) in the leading corner, and a gear (tap: Settings) in the
/// trailing one. With both corners taken watchOS centres the clock, so the
/// leading item is kept to the room left of it (`WatchHeader.maxWidth`).
struct WatchHomeView: View {
    enum Page: Hashable {
        case overview
        case events
        case usage
    }

    @EnvironmentObject private var model: WatchModel
    @State private var page: Page = .overview
    @State private var showStatus = false
    @State private var showSettings = false
    @State private var tipAfterSheet = false

    var body: some View {
        TabView(selection: $page) {
            WatchOverviewPage(open: { page = $0 })
                .modifier(WatchAlwaysOnOverride())
                .tag(Page.overview)
            WatchEventsPage()
                .modifier(WatchAlwaysOnOverride())
                .tag(Page.events)
            WatchUsagePage()
                .modifier(WatchAlwaysOnOverride())
                .tag(Page.usage)
        }
        .tabViewStyle(.verticalPage)
        // The bar beside the crown — the pager's page indicator, which also
        // tracks each page's own scrolling — otherwise stays on screen for as
        // long as a page is shown. Hidden, it comes up only while the crown
        // turns. The environment value reaches every page's ScrollView too.
        .scrollIndicators(.hidden)
        .onChange(of: model.requestedPage) { _, requested in
            guard let requested else { return }
            page = requested
            model.requestedPage = nil
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                WatchHeader { showStatus = true }
                    .modifier(WatchAlwaysOnOverride())
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(WatchTheme.textDim)
                }
                .accessibilityLabel("Settings")
                .accessibilityIdentifier("watch.home.settings")
            }
        }
        .navigationDestination(isPresented: $showSettings) {
            #if DEBUG
            switch WatchAutomation.settingsScreen {
            case "home": WatchHomeLayoutView()
            case "log": WatchConnectionLogView()
            default: WatchSettingsView()
            }
            #else
            WatchSettingsView()
            #endif
        }
        .sheet(isPresented: $showStatus, onDismiss: {
            if tipAfterSheet {
                tipAfterSheet = false
                model.openTip()
            }
        }) {
            WatchConnectionSheet(openSettings: {
                showStatus = false
                showSettings = true
            }, openTip: {
                tipAfterSheet = true
                showStatus = false
            })
        }
        #if DEBUG
        .onAppear {
            if let start = WatchAutomation.startPage { page = start }
            if WatchAutomation.settingsScreen != nil { showSettings = true }
        }
        #endif
    }
}

// MARK: - Status

/// The header, in the clock's row: the Uncoil mark, the Mac's name and the
/// connection dot — with a word only when not connected. Tapping it shows
/// the connection (and a second way to Settings, beside the gear).
///
/// The gear in the other corner puts the clock in the middle of the row, so
/// the header gets the room left of it. Where that is too narrow for the
/// name or the word — a 40 mm watch — it drops to the mark and the dot; the
/// state is still in the accessibility label and in the sheet it opens.
struct WatchHeader: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.isLuminanceReduced) private var dimmed
    let action: () -> Void

    /// Any wider and watchOS drops the clock from the row to make room — on
    /// a watch Uncoil keeps on screen, the clock must stay. With the gear in
    /// the trailing corner the clock is centred: half the screen, less half
    /// the clock's width and the corner's inset.
    static var maxWidth: CGFloat { max(40, (WKInterfaceDevice.current().screenBounds.width / 2 - 36).rounded()) }

    private var color: Color {
        switch model.connection {
        case .connected: WatchTheme.ok
        case .revoked, .unpaired: WatchTheme.danger
        case .searching, .paused, .waiting: WatchTheme.warn
        }
    }

    var body: some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                full
                compact
            }
            .frame(maxWidth: Self.maxWidth, minHeight: 38, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(model.paired?.macName ?? "Mac"), \(model.stateText)")
        .accessibilityHint("Shows the connection and settings")
        .accessibilityIdentifier("watch.status")
    }

    private var dot: some View {
        Circle()
            .fill(model.stateWord == nil ? color.opacity(dimmed ? 0.6 : 1) : color)
            .frame(width: 7, height: 7)
    }

    /// Mark, then the word when something is wrong, or the Mac's name.
    @ViewBuilder private var full: some View {
        HStack(spacing: 4) {
            UncoilMark(size: 16, dimmed: dimmed)
            if let word = model.stateWord {
                dot
                Text(word)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .fixedSize()
            } else {
                Text(model.paired?.macName ?? "Uncoil")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(dimmed ? WatchTheme.textDim : WatchTheme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // Measured at a few letters, so a long name truncates
                    // rather than forcing the compact form; with less room
                    // than that, the compact form it is.
                    .frame(minWidth: 24, idealWidth: 24, alignment: .leading)
                dot
            }
        }
    }

    /// Too narrow for words: the mark and the dot.
    private var compact: some View {
        HStack(spacing: 4) {
            UncoilMark(size: 16, dimmed: dimmed)
            dot
        }
    }
}

/// What the status dot opens: the state in words and a way to act on it.
struct WatchConnectionSheet: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.dismiss) private var dismiss
    let openSettings: () -> Void
    var openTip: () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.stateText)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if let mac = model.paired {
                    Text(mac.macName)
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.textDim)
                    Text("\(mac.lastHost) · \(String(mac.lastPort))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(WatchTheme.textDim)
                }
                if case .waiting(_, let reason) = model.connection {
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.connection == .revoked {
                    Text("The Mac revoked this watch.")
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.textDim)
                    Button("Pair Again") {
                        dismiss()
                        model.unpair()
                    }
                } else if model.connection != .connected {
                    Button {
                        model.reconnect()
                        dismiss()
                    } label: {
                        Label("Reconnect", systemImage: "arrow.clockwise")
                    }
                    .accessibilityIdentifier("watch.reconnect")
                }
                Button {
                    openSettings()
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .accessibilityIdentifier("watch.settings")
                Button {
                    openTip()
                } label: {
                    Label("How to keep Uncoil on screen", systemImage: "applewatch")
                }
                .accessibilityIdentifier("watch.tip")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Overview

struct WatchOverviewPage: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.isLuminanceReduced) private var dimmed
    let open: (WatchHomeView.Page) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if model.connection == .revoked {
                    revoked
                }
                if model.homeLayout.showAttention {
                    Button { open(.events) } label: {
                        WatchAttentionTiles(summary: model.attention, live: model.connection == .connected)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows what is waiting, with the answers this watch may give")
                }
                WatchUsageOverview(report: model.usage, layout: model.homeLayout, supported: usageSupported) { open(.usage) }
                if model.homeLayout.showLatestEvent, let latest = model.events.first {
                    Button { open(.events) } label: {
                        WatchLatestEvent(event: latest)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows recent events")
                }
            }
            .padding(.leading, 2)
            .padding(.trailing, 8)
        }
        .containerBackground(WatchTheme.pageBackground(dimmed: dimmed), for: .tabView)
    }

    /// False only when the Mac is known to be one without usage.
    private var usageSupported: Bool {
        guard let status = model.status else { return true }
        return status.capabilities.contains(CompanionWire.capabilityUsage)
    }

    private var revoked: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("The Mac revoked this watch.")
                .font(.footnote.weight(.semibold))
            Button("Pair Again") { model.unpair() }
        }
    }
}

/// Three counts: permission requests, sessions waiting for a reply, and
/// finished turns not yet seen on the Mac.
struct WatchAttentionTiles: View {
    let summary: WatchAttentionSummary?
    /// False while disconnected: the counts are the last known, and dimmed.
    let live: Bool
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                tile(.permission, count: summary?.permission, label: "Approve")
                tile(.input, count: summary?.input, label: "Reply")
                tile(.turnDone, count: summary?.done, label: "Done")
            }
            if let background = summary?.background, background > 0 {
                Label(background == 1 ? "1 waiting on a command" : "\(background) waiting on a command",
                      systemImage: CompanionEventKind.backgroundWait.symbolName)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.textDim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .opacity(live ? 1 : 0.55)
    }

    private func tile(_ kind: CompanionEventKind, count: Int?, label: String) -> some View {
        let active = (count ?? 0) > 0
        let tint = WatchTheme.color(for: kind)
        return VStack(spacing: 0) {
            HStack(spacing: 3) {
                Image(systemName: kind.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                Text(count.map(String.init) ?? "–")
                    .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .foregroundStyle(active ? tint : WatchTheme.textDim)
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(active ? WatchTheme.text : WatchTheme.textDim)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 38)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(active && !dimmed ? tint.opacity(0.16) : WatchTheme.panel.opacity(dimmed ? 0 : 0.8))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(dimmed ? WatchTheme.border : Color.clear, lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(count.map(String.init) ?? "unknown")")
    }
}

/// The latest event, in one line under the overview.
struct WatchLatestEvent: View {
    let event: CompanionEvent
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: event.kind.symbolName)
                .font(.caption2)
                .foregroundStyle(WatchTheme.color(for: event.kind).opacity(dimmed ? 0.6 : 1))
            VStack(alignment: .leading, spacing: 0) {
                Text(event.kind.headline)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                TimelineView(.everyMinute) { context in
                    Text("\(event.detailLine) · \(WatchTime.ago(event.ts, now: context.date))")
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.textDim)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 38)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Usage, at a glance

/// Every account as a ring pair: the outer ring is the five-hour window, the
/// inner one the week, and the number is what is left of whichever binds
/// first.
struct WatchUsageOverview: View {
    let report: CompanionUsageReport?
    var layout = CompanionWatchHomeLayout()
    let supported: Bool
    let openDetail: () -> Void
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TimelineView(.everyMinute) { context in
                HStack(spacing: 4) {
                    Text("Limits · % left")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(WatchTheme.textDim)
                        .textCase(.uppercase)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Spacer(minLength: 2)
                    if let report, case .accounts = layout.usageContent(report) {
                        Text(freshness(report, now: context.date))
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.textDim)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
            }
            switch layout.usageContent(report) {
            case .accounts(let accounts):
                Button(action: openDetail) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 46, maximum: 70), spacing: 4, alignment: .top)],
                              alignment: .leading, spacing: 6) {
                        ForEach(accounts) { account in
                            WatchUsageRingCell(account: account)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows every limit")
            case .allHidden:
                WatchAllAccountsHiddenNote()
            case .noFigures:
                Text(supported ? "No figures yet. They appear once Uncoil on the Mac has read an account's usage."
                               : "Update Uncoil on the Mac to see limits here.")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// "now", "3m ago" — the oldest account's age, since that is the
    /// figure that could be wrong.
    private func freshness(_ report: CompanionUsageReport, now: Date) -> String {
        // Stale accounts carry their own badge; this is the age of the rest.
        guard let oldest = layout.visibleAccounts(report.accounts).filter({ $0.unavailable == nil && !$0.stale }).map(\.updatedAt).min()
        else { return "" }
        return WatchTime.ago(oldest, now: now)
    }
}

struct WatchUsageRingCell: View {
    let account: CompanionUsageAccount
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        VStack(spacing: 2) {
            WatchUsageRing(account: account, diameter: 44)
            HStack(spacing: 2) {
                Circle()
                    .fill(WatchTheme.color(provider: account.provider))
                    .frame(width: 5, height: 5)
                Text(account.accountName ?? account.providerName)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(dimmed ? WatchTheme.textDim : WatchTheme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WatchUsageText.summary(account))
    }
}

/// Concentric rings for one account.
struct WatchUsageRing: View {
    let account: CompanionUsageAccount
    var diameter: CGFloat = 44
    @Environment(\.isLuminanceReduced) private var dimmed

    private var line: CGFloat { max(4, diameter * 0.11) }

    var body: some View {
        let session = account.window(.session)
        let weekly = account.window(.weekly) ?? (session == nil ? account.windows.first : nil)
        let tightest = account.limitReached ? 0 : account.tightestWindow?.remainingPercent
        ZStack {
            if account.unavailable != nil || account.windows.isEmpty {
                Circle()
                    .strokeBorder(WatchTheme.border, style: StrokeStyle(lineWidth: line, dash: [2, 3]))
                Image(systemName: "minus")
                    .font(.system(size: diameter * 0.3, weight: .bold))
                    .foregroundStyle(WatchTheme.textDim)
            } else {
                ring(session ?? weekly, inset: 0)
                if session != nil, let weekly {
                    ring(weekly, inset: line + 1.5)
                }
                let number = tightest.map { "\(Int($0.rounded(.down)))" } ?? "–"
                Text(number)
                    .font(.system(size: diameter * (number.count > 2 ? 0.24 : 0.3), weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(dimmed ? WatchTheme.textDim : WatchTheme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, line * 2)
            }
        }
        .frame(width: diameter, height: diameter)
        .opacity(account.stale ? 0.55 : 1)
        .overlay(alignment: .topTrailing) {
            if account.stale || account.limitReached {
                Image(systemName: account.limitReached ? "exclamationmark.circle.fill" : "clock.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(account.limitReached ? WatchTheme.danger : WatchTheme.warn)
                    .background(Circle().fill(Color.black).padding(-1))
                    .offset(x: 2, y: -2)
            }
        }
    }

    @ViewBuilder
    private func ring(_ window: CompanionUsageWindow?, inset: CGFloat) -> some View {
        let remaining = account.limitReached ? 0 : (window?.remainingPercent ?? 0)
        let color = WatchTheme.color(remaining: account.limitReached ? 0 : window?.remainingPercent)
        ZStack {
            Circle()
                .stroke(color.opacity(0.22), lineWidth: line)
            if remaining >= 0.5 {
                Circle()
                    .trim(from: 0, to: min(1, remaining / 100))
                    .stroke(color.opacity(dimmed ? 0.55 : 1), style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(dimmed ? nil : .easeOut(duration: 0.4), value: remaining)
            }
        }
        .padding(inset + line / 2)
    }
}

// MARK: - Usage, in detail

/// The third page: every account, every window, with its reset.
struct WatchUsagePage: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("Limits · % left")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WatchTheme.textDim)
                    .textCase(.uppercase)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                if model.offers(CompanionWire.capabilityUsageRefresh) {
                    WatchUsageRefreshControl()
                }
                switch model.homeLayout.usageContent(model.usage) {
                case .accounts(let accounts):
                    TimelineView(.everyMinute) { context in
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(accounts) { account in
                                WatchUsageCard(account: account, now: context.date)
                            }
                        }
                    }
                case .allHidden:
                    WatchAllAccountsHiddenNote()
                case .noFigures:
                    Text("No figures yet.")
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.textDim)
                }
            }
            .padding(.leading, 2).padding(.trailing, 8)
        }
        .containerBackground(WatchTheme.pageBackground(dimmed: dimmed), for: .tabView)
    }
}

/// Every account is hidden in Settings › Home Screen: say so, and where.
struct WatchAllAccountsHiddenNote: View {
    var body: some View {
        Text("All accounts are hidden. Show them in Settings › Home Screen.")
            .font(.caption2)
            .foregroundStyle(WatchTheme.textDim)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("watch.usage.allHidden")
    }
}

/// Refresh on the Limits page: the button, its progress, and how old the
/// newest figures are.
struct WatchUsageRefreshControl: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        TimelineView(.periodic(from: .now, by: dimmed ? 60 : 1)) { context in
            HStack(spacing: 6) {
                Button {
                    model.refreshUsageNow()
                } label: {
                    Group {
                        if model.usageRefresh.isBusy {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(WatchTheme.panel.opacity(dimmed ? 0 : 0.9)))
                }
                .buttonStyle(.plain)
                .disabled(model.usageRefresh.isBusy || model.connection != .connected)
                .accessibilityLabel(model.usageRefresh.isBusy ? "Refreshing" : "Refresh limits")
                .accessibilityIdentifier("watch.usage.refresh")
                Text(line(now: context.date))
                    .font(.caption2)
                    .foregroundStyle(noteColor)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
        }
    }

    private var noteColor: Color {
        if case .note = model.usageRefresh.phase { return WatchTheme.warn }
        return WatchTheme.textDim
    }

    private func line(now: Date) -> String {
        switch model.usageRefresh.phase {
        case .requesting: return "Asking the Mac…"
        case .refreshing(_, let accounts): return accounts == 1 ? "Refreshing 1 account…" : "Refreshing \(accounts) accounts…"
        case .note(let text, _): return text
        case .idle: return CompanionRefreshProgress.updatedText(model.usage, now: now) ?? "Not read yet"
        }
    }
}

struct WatchUsageCard: View {
    let account: CompanionUsageAccount
    let now: Date
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Circle()
                    .fill(WatchTheme.color(provider: account.provider))
                    .frame(width: 6, height: 6)
                Text(account.displayName)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(2)
                Spacer(minLength: 2)
                if let plan = account.plan {
                    Text(plan)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.textDim)
                        .lineLimit(1)
                }
            }
            if let reason = account.unavailable {
                Text(reason.shortText)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.textDim)
            } else {
                if account.limitReached {
                    Label("Limit reached", systemImage: "exclamationmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(WatchTheme.danger)
                }
                ForEach(Array(account.windows.enumerated()), id: \.offset) { _, window in
                    WatchUsageBar(window: window, limitReached: account.limitReached, now: now)
                }
            }
            if account.stale {
                Label("Not refreshed · \(WatchTime.ago(account.updatedAt, now: now))", systemImage: "clock")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.warn)
                    .lineLimit(2)
            } else if account.bestEffort {
                Text("Best effort, read from the CLI")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.textDim)
                    .lineLimit(2)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(dimmed ? Color.clear : WatchTheme.panel.opacity(0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(dimmed ? WatchTheme.border : Color.clear, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}

struct WatchUsageBar: View {
    let window: CompanionUsageWindow
    let limitReached: Bool
    let now: Date
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        let remaining = limitReached ? 0 : window.remainingPercent
        let color = WatchTheme.color(remaining: remaining)
        VStack(alignment: .leading, spacing: 2) {
            // One line when the reset fits beside the label, two when not:
            // a reset time cut to "in 2…" says nothing.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    title.fixedSize()
                    if let reset { resetText("· \(reset)").fixedSize() }
                    Spacer(minLength: 2)
                    percent(remaining, color: color)
                }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        title
                        Spacer(minLength: 2)
                        percent(remaining, color: color)
                    }
                    if let reset { resetText(window.resetsAt == nil ? reset : "Resets \(reset)") }
                }
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(color.opacity(0.2))
                    Capsule()
                        .fill(color.opacity(dimmed ? 0.55 : 1))
                        .frame(width: max(4, proxy.size.width * min(1, remaining / 100)))
                }
            }
            .frame(height: 5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(WatchUsageText.label(window)): \(Int(remaining.rounded(.down))) percent left"
            + (WatchTime.reset(window, now: now).map { window.resetsAt == nil ? ", \($0)" : ", resets \($0)" } ?? ""))
    }

    private var reset: String? {
        WatchTime.reset(window, now: now)
    }

    private var title: some View {
        Text(WatchUsageText.label(window))
            .font(.caption2.weight(.medium))
            .lineLimit(1)
    }

    private func resetText(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(WatchTheme.textDim)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private func percent(_ remaining: Double, color: Color) -> some View {
        Text("\(Int(remaining.rounded(.down)))%")
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(dimmed ? WatchTheme.textDim : color)
            .lineLimit(1)
            .fixedSize()
    }
}

enum WatchUsageText {
    /// "5-hour", "Weekly", "Opus weekly", "Gemini 3 Pro".
    static func label(_ window: CompanionUsageWindow) -> String {
        switch window.kind {
        case .session: return "5-hour"
        case .weekly: return "Weekly"
        case .other:
            let weekly = "Weekly limit · "
            if window.title.hasPrefix(weekly) { return "\(window.title.dropFirst(weekly.count)) weekly" }
            if window.title.hasSuffix(" quota") { return String(window.title.dropLast(" quota".count)) }
            return window.title
        }
    }

    static func summary(_ account: CompanionUsageAccount) -> String {
        if let reason = account.unavailable { return "\(account.displayName): \(reason.shortText)" }
        var parts = [account.displayName]
        if account.limitReached { parts.append("limit reached") }
        for window in account.windows.prefix(2) {
            parts.append("\(label(window)) \(Int(window.remainingPercent.rounded(.down))) percent left")
        }
        if account.stale { parts.append("not refreshed") }
        return parts.joined(separator: ", ")
    }
}

/// In Debug builds, `-uncoil-luminance-reduced` forces the Always-On look on
/// each page (the simulator cannot lower the wrist). Release builds pass the
/// system's value through untouched.
struct WatchAlwaysOnOverride: ViewModifier {
    @Environment(\.isLuminanceReduced) private var system

    func body(content: Content) -> some View {
        #if DEBUG
        content.environment(\.isLuminanceReduced, system || ProcessInfo.processInfo.arguments.contains("-uncoil-luminance-reduced"))
        #else
        content
        #endif
    }
}

#if DEBUG
/// Simulator-only overrides for screenshots: `-uncoil-luminance-reduced`
/// shows the Always-On look, `-uncoil-dynamic-type <size>` a text size
/// (`xxxLarge`, `accessibility1`…), `-uncoil-page events|usage` the page to
/// open on.
struct WatchAutomationEnvironment: ViewModifier {
    func body(content: Content) -> some View {
        let args = ProcessInfo.processInfo.arguments
        var view = AnyView(content)
        if args.contains("-uncoil-luminance-reduced") {
            view = AnyView(view.environment(\.isLuminanceReduced, true))
        }
        if let index = args.firstIndex(of: "-uncoil-dynamic-type"), index + 1 < args.count,
           let size = WatchAutomation.dynamicTypeSize(args[index + 1]) {
            view = AnyView(view.environment(\.dynamicTypeSize, size))
        }
        return view
    }
}

extension WatchAutomation {
    /// `-uncoil-settings home|log|main`: open on that Settings screen.
    static var settingsScreen: String? { value(after: "-uncoil-settings") }

    /// `-uncoil-hide-accounts id,id`: hide those accounts, as Settings ›
    /// Home Screen would.
    static var hiddenAccounts: [String]? {
        value(after: "-uncoil-hide-accounts").map { $0.split(separator: ",").map(String.init) }
    }

    /// `-uncoil-alert-demo`: put sample events up as full-screen alerts.
    static var alertDemo: Bool { ProcessInfo.processInfo.arguments.contains("-uncoil-alert-demo") }

    private static func value(after flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    static var startPage: WatchHomeView.Page? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-uncoil-page"), index + 1 < args.count else { return nil }
        switch args[index + 1] {
        case "events": return .events
        case "usage": return .usage
        default: return .overview
        }
    }

    static func dynamicTypeSize(_ name: String) -> DynamicTypeSize? {
        switch name {
        case "large": .large
        case "xLarge": .xLarge
        case "xxLarge": .xxLarge
        case "xxxLarge": .xxxLarge
        case "accessibility1": .accessibility1
        case "accessibility2": .accessibility2
        case "accessibility3": .accessibility3
        default: nil
        }
    }
}
#endif
