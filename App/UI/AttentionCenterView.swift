import SwiftUI

/// Attention Center: everything that wants the user — permission prompts,
/// agents waiting on an answer, finished turns, failing tests, merge
/// conflicts, logins and runtime trouble — with one action per row that jumps
/// to the session it came from.
struct AttentionCenterView: View {
    @ObservedObject private var store = AttentionStore.shared
    let onOpen: (AttentionItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.border)
            if store.items.isEmpty {
                empty
            } else {
                list
            }
        }
        .frame(width: 372)
        .background(Theme.bg)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("attention.panel")
    }

    private var header: some View {
        HStack(spacing: 8) {
            TablerIcon(name: "bell", size: 13, color: Theme.textDim)
            Text("Attention Center")
                .font(Theme.mono(.body, .semibold))
                .foregroundStyle(Theme.text)
            if store.unreadCount > 0 {
                Text("\(store.unreadCount)")
                    .font(Theme.mono(.micro, .semibold))
                    .foregroundStyle(Theme.bg)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Theme.highlight, in: Capsule())
            }
            Spacer()
            if !store.items.isEmpty {
                Button("Read") { store.markAllRead() }
                    .buttonStyle(GhostButtonStyle())
                    .accessibilityIdentifier("attention.markAllRead")
                Button("Clear") { store.resolveAll() }
                    .buttonStyle(GhostButtonStyle())
                    .accessibilityIdentifier("attention.resolveAll")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            TablerIcon(name: "circle-check", size: 22, color: Theme.textFaint)
            Text("Nothing waiting")
                .font(Theme.mono(.body))
                .foregroundStyle(Theme.textFaint)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .accessibilityIdentifier("attention.empty")
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(store.items) { item in
                    AttentionRow(
                        item: item,
                        onOpen: {
                            store.markRead(item.id)
                            onOpen(item)
                        },
                        onResolve: { store.resolve(item.id) }
                    )
                }
            }
            .padding(Theme.Space.tight)
            .uncoilScrollers()
        }
        .frame(maxHeight: 380)
    }
}

private struct AttentionRow: View {
    let item: AttentionItem
    let onOpen: () -> Void
    let onResolve: () -> Void
    @State private var hovering = false

    /// The rows sit `Theme.Space.tight` inside the popover (the list's
    /// padding), so their corners follow the popover's.
    private var radius: CGFloat {
        Theme.Radius.concentric(Theme.Radius.sheet, inset: Theme.Space.tight)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            TablerIcon(name: item.kind.iconName, size: 14, color: item.kind.color)
                .frame(width: 16, height: 16)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.kind.label)
                        .font(Theme.mono(.small, .semibold))
                        .foregroundStyle(item.kind.color)
                    if !item.isRead {
                        Circle()
                            .fill(item.kind.color)
                            .frame(width: 4.5, height: 4.5)
                    }
                    Spacer(minLength: 2)
                    Text(RelativeClock.short(since: item.createdAt))
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                }
                Text(item.title)
                    .font(Theme.mono(.body, item.isRead ? .regular : .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if let detail = item.detail, !detail.isEmpty {
                    Text(detail)
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textDim)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // A usage row is the one kind with something to *do* beyond going
            // there, and burying that action inside a popover on the session
            // header put it where neither a hurried user nor a test could
            // reach it.
            if item.kind == .usageLow || item.kind == .usageExhausted,
               let sessionID = item.sessionID {
                Button {
                    Router.shared.go(to: .handoff(sessionID: sessionID))
                    onOpen()
                } label: {
                    Text(String(localized: "Hand off"))
                        .font(Theme.mono(.small, .medium))
                        .foregroundStyle(item.kind.color)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            item.kind.color.opacity(0.14),
                            in: Capsule()
                        )
                }
                .buttonStyle(.pressable)
                .accessibilityIdentifier("attention.handoff")
            }

            Button(action: onResolve) {
                TablerIcon(
                    name: "check",
                    size: 12,
                    color: hovering ? Theme.text : Theme.textFaint
                )
                .frame(width: 18, height: 18)
            }
            .buttonStyle(.pressable)
            .opacity(hovering ? 1 : 0.35)
            .help("Mark as resolved")
            .accessibilityIdentifier("attention.resolve.\(item.id)")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            hovering ? Theme.panelHover : (item.isRead ? .clear : Theme.panel.opacity(0.55)),
            in: RoundedRectangle(cornerRadius: radius)
        )
        .contentShape(RoundedRectangle(cornerRadius: radius))
        .onTapGesture(perform: onOpen)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("attention.item.\(item.id)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onOpen)
    }
}

/// The bell that opens the Attention Center, with an unread mark: a small
/// glyph in a rail, or a pinned tile at the top of the sidebar.
struct AttentionRailButton: View {
    enum Style {
        case rail
        case tile
    }

    let onOpen: (AttentionItem) -> Void
    var style: Style = .rail
    @ObservedObject private var store = AttentionStore.shared
    @ObservedObject private var motion = AttentionMotion.shared
    @State private var showPanel = false
    @State private var hovering = false

    var body: some View {
        Button {
            showPanel = true
        } label: {
            switch style {
            case .rail:
                ZStack(alignment: .topTrailing) {
                    bell(size: 12)
                        .frame(width: 20, height: 20)
                        .background(hovering ? Theme.panelHover : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
                    unreadMark
                        .offset(x: -2, y: 2)
                }
            case .tile:
                PinnedTileSurface(hovering: hovering) {
                    bell(size: 17)
                }
                .overlay(alignment: .topTrailing) {
                    // Inset by the same amount from both edges, so the mark
                    // sits on the tile's corner curve rather than off it.
                    unreadMark
                        .padding(Theme.Space.tight)
                }
            }
        }
        .buttonStyle(.pressable)
        .onHover { hovering = $0 }
        .help(
            store.unreadCount > 0
                ? "\(store.unreadCount) pending notifications"
                : "Attention center"
        )
        .accessibilityIdentifier("sidebar.attentionButton")
        .accessibilityValue("\(store.unreadCount)")
        .popover(isPresented: $showPanel, arrowEdge: .top) {
            AttentionCenterView { item in
                showPanel = false
                onOpen(item)
            }
            .sweepScrollers()
        }
        .dismissWithTransientPopups($showPanel)
    }

    private func bell(size: CGFloat) -> some View {
        TablerIcon(
            name: store.items.isEmpty ? "bell" : "bell-ringing",
            size: size,
            color: badgeColor ?? (hovering ? Theme.text : Theme.textDim)
        )
    }

    @ViewBuilder
    private var unreadMark: some View {
        if store.unreadCount > 0 {
            Circle()
                .fill(badgeColor ?? Theme.highlight)
                .frame(width: 6, height: 6)
        }
    }

    private var badgeColor: Color? {
        // Attention › Where it shows can keep the bell neutral.
        guard AttentionResolver.railUsesColor(motion.settings) else { return nil }
        return store.items
            .filter { !$0.isRead }
            .max { $0.kind.priority < $1.kind.priority }?
            .kind.color
    }
}
