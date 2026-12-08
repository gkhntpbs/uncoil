import SwiftUI

/// The project's vault, pinned under its notes: test accounts, API keys and
/// other secrets, kept in the Keychain. Values stay hidden until the owner
/// confirms; each item says which agents may read it.
struct ProjectVaultPanel: View {
    let project: Project
    @ObservedObject private var store: VaultStore
    @State private var editing: VaultEditTarget?

    init(project: Project) {
        self.project = project
        _store = ObservedObject(wrappedValue: VaultStore.shared(for: project.id))
    }

    private static let rowInset: CGFloat = 6

    private var rowRadius: CGFloat {
        Theme.Radius.concentric(Theme.Radius.panel, inset: Self.rowInset)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                PanelHeading(title: String(localized: "Vault"), count: store.items.count)
                ControlButton(
                    iconName: "plus",
                    help: String(localized: "New vault item"),
                    identifier: "dashboard.vault.add"
                ) { editing = .new }
                .padding(.trailing, 8)
                .padding(.top, 4)
            }
            if store.items.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Test accounts, passwords and API keys for this project, stored in your Keychain. You decide, item by item, which agents may read them.")
                        .font(Theme.ui(.small))
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(String(localized: "Add a secret")) { editing = .new }
                        .buttonStyle(GhostButtonStyle())
                        .accessibilityIdentifier("dashboard.vault.empty.add")
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            } else {
                VStack(spacing: 1) {
                    ForEach(store.items) { item in
                        VaultItemRow(store: store, item: item, radius: rowRadius) {
                            editing = .existing(item.id)
                        }
                    }
                }
                .padding(Self.rowInset)
            }
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dashboard.vault")
        .sheet(item: $editing) { target in
            VaultItemEditorSheet(store: store, project: project, target: target) { editing = nil }
        }
    }
}

enum VaultEditTarget: Identifiable, Equatable {
    case new
    case existing(UUID)

    var id: String {
        switch self {
        case .new: "new"
        case .existing(let id): id.uuidString
        }
    }
}

/// The badge that says who may read an item.
struct VaultAccessBadge: View {
    let access: VaultItem.AgentAccess

    var body: some View {
        HStack(spacing: 3) {
            TablerIcon(name: "robot", size: 10, color: tint)
            Text(short)
                .font(Theme.mono(.micro, .medium))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
        .infoHelp(String(localized: "Agent access: \(access.title)"))
    }

    private var short: String {
        switch access {
        case .never: String(localized: "Never")
        case .ask: String(localized: "Ask")
        case .projectSessions: String(localized: "Project")
        case .specificSessions: String(localized: "Some")
        }
    }

    private var tint: Color {
        switch access {
        case .never: Theme.textFaint
        case .ask: Theme.info
        case .projectSessions, .specificSessions: Theme.warn
        }
    }
}

private struct VaultItemRow: View {
    @ObservedObject var store: VaultStore
    let item: VaultItem
    let radius: CGFloat
    let onOpen: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TablerIcon(name: item.kind.icon, size: 12, color: Theme.textFaint)
                    .frame(width: 14)
                Text(item.title.isEmpty ? String(localized: "Untitled") : item.title)
                    .font(Theme.ui(.body, .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if let username = item.username, !username.isEmpty {
                    Text(username)
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textDim)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                VaultAccessBadge(access: item.agentAccess)
            }
            ForEach(item.fields) { field in
                VaultFieldLine(store: store, item: item, field: field)
                    .padding(.leading, 22)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .background(hovering ? Theme.panelHover : .clear, in: RoundedRectangle(cornerRadius: radius))
        .onHover { value in withAnimation(Theme.Motion.quick) { hovering = value } }
        .onTapGesture(perform: onOpen)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dashboard.vault.row.\(item.id.uuidString)")
    }
}

/// "Password  ••••••  👁 ⧉" — a hidden value the owner can reveal or copy.
struct VaultFieldLine: View {
    @ObservedObject var store: VaultStore
    let item: VaultItem
    let field: VaultField
    @State private var revealed: String?
    @State private var copied = false
    @State private var hideTask: Task<Void, Never>?

    /// How long a revealed value stays on screen.
    static let revealDuration: Duration = .seconds(20)

    var body: some View {
        HStack(spacing: 6) {
            Text(field.label.isEmpty ? field.kind.title : field.label)
                .font(Theme.ui(.small))
                .foregroundStyle(Theme.textFaint)
                .lineLimit(1)
                .frame(maxWidth: 90, alignment: .leading)
            Text(revealed ?? "••••••••")
                .font(Theme.mono(.small))
                .foregroundStyle(revealed == nil ? Theme.textFaint : Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            Button {
                Task { await toggleReveal() }
            } label: {
                TablerIcon(name: revealed == nil ? "eye" : "eye-off", size: 11, color: Theme.textFaint)
            }
            .buttonStyle(.plain)
            .infoHelp(revealed == nil ? String(localized: "Reveal") : String(localized: "Hide"))
            .accessibilityIdentifier("vault.reveal.\(field.id.uuidString)")
            Button {
                Task { await copy() }
            } label: {
                TablerIcon(name: copied ? "check" : "copy", size: 11, color: copied ? Theme.ok : Theme.textFaint)
            }
            .buttonStyle(.plain)
            .infoHelp(String(localized: "Copy — cleared from the clipboard after 30 seconds"))
            .accessibilityIdentifier("vault.copy.\(field.id.uuidString)")
        }
        .onDisappear {
            hideTask?.cancel()
            revealed = nil
        }
    }

    /// The value to show or copy: a TOTP field gives its current code.
    private func currentValue() -> String? {
        if field.kind == .totp {
            return store.oneTimeCode(itemID: item.id, fieldID: field.id, interactive: true)?.code
        }
        return store.value(itemID: item.id, fieldID: field.id, interactive: true)
    }

    private func toggleReveal() async {
        if revealed != nil {
            revealed = nil
            return
        }
        guard await VaultAuthentication.shared.authenticate(
            reason: String(localized: "show a secret from the project vault")
        ) else { return }
        revealed = currentValue() ?? String(localized: "(empty)")
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: Self.revealDuration)
            guard !Task.isCancelled else { return }
            revealed = nil
        }
    }

    private func copy() async {
        guard await VaultAuthentication.shared.authenticate(
            reason: String(localized: "copy a secret from the project vault")
        ), let value = currentValue(), !value.isEmpty else { return }
        ClipboardGuard.shared.copy(value)
        copied = true
        try? await Task.sleep(for: .seconds(1.2))
        copied = false
    }
}
