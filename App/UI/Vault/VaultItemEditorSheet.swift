import SwiftUI

/// Creates or edits one vault item.
///
/// Unlike notes, nothing is saved until Save: values go to the Keychain, and a
/// half-typed password written on every keystroke would be a strange thing to
/// leave behind. A value field left empty on an existing item keeps the stored
/// value.
struct VaultItemEditorSheet: View {
    @ObservedObject var store: VaultStore
    let project: Project
    let target: VaultEditTarget
    let onDone: () -> Void

    @EnvironmentObject private var projectStore: ProjectStore
    @State private var draft = VaultItem(title: "")
    /// Values typed in this sheet, by field id. Never read back from the
    /// Keychain into this state.
    @State private var values: [UUID: String] = [:]
    @State private var confirmsDelete = false
    @State private var loaded = false

    private static let padding: CGFloat = 18
    /// The sheet's one width. Fixed rather than ideal: an ideal width lets
    /// wide content grow the view past the sheet, which then clips it.
    static let width: CGFloat = 620

    private var isNew: Bool { target == .new }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                TablerIcon(name: draft.kind.icon, size: 16, color: Theme.textDim)
                TextField(String(localized: "Title"), text: $draft.title)
                    .textFieldStyle(.plain)
                    .font(Theme.ui(.title, .semibold))
                    .foregroundStyle(Theme.text)
                    .accessibilityIdentifier("vault.editor.title")
                Picker("", selection: $draft.kind) {
                    ForEach(VaultItem.Kind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            .padding(Self.padding)
            Divider().overlay(Theme.border)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    details
                    secrets
                    access
                    if !isNew { history }
                }
                .padding(Self.padding)
                .frame(width: Self.width, alignment: .leading)
            }
            Divider().overlay(Theme.border)
            footer
        }
        .frame(width: Self.width)
        .frame(minHeight: 520, idealHeight: 620)
        .background(Theme.bg)
        .onAppear(perform: load)
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if case .existing(let id) = target, let item = store.item(id: id) {
            draft = item
        } else {
            draft = VaultItem(
                title: "", kind: .login,
                fields: [VaultField(label: String(localized: "Password"), kind: .password)]
            )
        }
    }

    // MARK: - Sections

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(Theme.mono(.small, .semibold))
                .foregroundStyle(Theme.textDim)
                .textCase(.uppercase)
                .kerning(0.5)
            content()
        }
    }

    private var details: some View {
        section(String(localized: "Details")) {
            labelled(String(localized: "Username")) {
                input(String(localized: "Not secret — shown in lists"), text: optional(\.username), monospaced: true)
            }
            labelled(String(localized: "URL")) {
                input("https://…", text: optional(\.url), monospaced: true)
            }
            labelled(String(localized: "Notes")) {
                input(String(localized: "Not secret"), text: optional(\.notes))
            }
        }
    }

    private var secrets: some View {
        section(String(localized: "Secrets")) {
            ForEach($draft.fields) { $field in
                HStack(spacing: 6) {
                    input(String(localized: "Label"), text: $field.label)
                        .frame(width: 120)
                    Picker("", selection: $field.kind) {
                        ForEach(VaultField.Kind.allCases, id: \.self) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                    SecureField(placeholder(for: field), text: Binding(
                        get: { values[field.id] ?? "" },
                        set: { values[field.id] = $0 }
                    ))
                    .textFieldStyle(.plain)
                    .font(Theme.mono(.body))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .accessibilityIdentifier("vault.editor.value.\(field.label)")
                    if field.kind == .password {
                        Button {
                            values[field.id] = PasswordGenerator.generate()
                        } label: {
                            TablerIcon(name: "refresh", size: 12)
                        }
                        .buttonStyle(.plain)
                        .infoHelp(String(localized: "Generate a strong password"))
                    }
                    Button {
                        let id = field.id
                        draft.fields.removeAll { $0.id == id }
                        values[id] = nil
                    } label: {
                        TablerIcon(name: "x", size: 11, color: Theme.textFaint)
                    }
                    .buttonStyle(.plain)
                    .infoHelp(String(localized: "Remove this secret"))
                }
            }
            Button {
                draft.fields.append(VaultField(label: "", kind: .secret))
            } label: {
                HStack(spacing: 5) {
                    TablerIcon(name: "plus", size: 10)
                    Text("Add a secret")
                }
            }
            .buttonStyle(GhostButtonStyle())
            Text("Values are stored in your login Keychain, never in Uncoil's files. A one-time code field takes a base32 seed or an otpauth:// link; only the current code is ever shown or handed out.")
                .font(Theme.ui(.small))
                .foregroundStyle(Theme.textFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func placeholder(for field: VaultField) -> String {
        if isNew || !store.hasValue(itemID: draft.id, fieldID: field.id) {
            return String(localized: "Value")
        }
        return String(localized: "Stored — type to replace")
    }

    private var sessions: [SessionRecord] {
        projectStore.sessions(for: project.id).filter { $0.provider != .terminal }
    }

    private var access: some View {
        section(String(localized: "Agent access")) {
            Picker("", selection: $draft.agentAccess) {
                ForEach(VaultItem.AgentAccess.allCases, id: \.self) { access in
                    Text(access.title).tag(access)
                }
            }
            // A vertical choice: four long labels do not fit a segmented
            // control at this width.
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .accessibilityIdentifier("vault.editor.access")
            Text(accessExplanation)
                .font(Theme.ui(.small))
                .foregroundStyle(Theme.textFaint)
                .fixedSize(horizontal: false, vertical: true)
            if draft.agentAccess == .specificSessions {
                if sessions.isEmpty {
                    Text("This project has no agent sessions yet.")
                        .font(Theme.ui(.small))
                        .foregroundStyle(Theme.textDim)
                }
                ForEach(sessions) { session in
                    Toggle(isOn: Binding(
                        get: { draft.allowedSessionIDs.contains(session.id) },
                        set: { on in
                            draft.allowedSessionIDs.removeAll { $0 == session.id }
                            if on { draft.allowedSessionIDs.append(session.id) }
                        }
                    )) {
                        HStack(spacing: 6) {
                            ProviderMark(provider: session.provider, size: 10)
                            Text(session.title)
                                .font(Theme.ui(.body))
                                .lineLimit(1)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
        }
    }

    private var accessExplanation: String {
        switch draft.agentAccess {
        case .never:
            String(localized: "Agents cannot read this item and are not told it exists.")
        case .ask:
            String(localized: "An agent may ask for it; you approve or deny each request.")
        case .projectSessions:
            String(localized: "Any agent session of this project with the vault grants may read it without asking.")
        case .specificSessions:
            String(localized: "The sessions checked below may read it without asking; any other session asks you first.")
        }
    }

    private var history: some View {
        section(String(localized: "Agent reads")) {
            let reads = store.reads(for: draft.id).prefix(8)
            if reads.isEmpty {
                Text("No agent has read this item.")
                    .font(Theme.ui(.small))
                    .foregroundStyle(Theme.textFaint)
            }
            ForEach(Array(reads)) { read in
                HStack(spacing: 8) {
                    Text(read.at, format: .dateTime.month().day().hour().minute())
                        .font(Theme.mono(.small))
                        .foregroundStyle(Theme.textFaint)
                    Text(read.sessionTitle ?? String(localized: "Unknown session"))
                        .font(Theme.ui(.small))
                        .foregroundStyle(Theme.textDim)
                        .lineLimit(1)
                    Spacer()
                    Text(read.outcome.rawValue)
                        .font(Theme.mono(.micro, .medium))
                        .foregroundStyle(read.outcome == .denied || read.outcome == .failed ? Theme.warn : Theme.ok)
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if !isNew {
                Button(role: .destructive) {
                    confirmsDelete = true
                } label: {
                    HStack(spacing: 5) {
                        TablerIcon(name: "trash", size: 11, color: Theme.danger)
                        Text("Delete")
                    }
                }
                .buttonStyle(GhostButtonStyle())
                .confirmationDialog(String(localized: "Delete this vault item?"), isPresented: $confirmsDelete) {
                    Button(String(localized: "Delete"), role: .destructive) {
                        store.delete(id: draft.id)
                        onDone()
                    }
                } message: {
                    Text("Its values are removed from your Keychain. This cannot be undone.")
                }
            }
            Spacer()
            Button(String(localized: "Cancel"), action: onDone)
                .buttonStyle(GhostButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Save"), action: save)
                .buttonStyle(AccentButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("vault.editor.save")
        }
        .padding(.horizontal, Self.padding)
        .padding(.vertical, 12)
    }

    private func save() {
        draft.fields = draft.fields.map { field in
            var field = field
            if field.label.trimmingCharacters(in: .whitespaces).isEmpty { field.label = field.kind.title }
            return field
        }
        let typed = values.filter { !$0.value.isEmpty }
        if isNew {
            store.add(draft, values: typed)
        } else {
            store.update(draft)
            for (fieldID, value) in typed {
                store.setValue(value, itemID: draft.id, fieldID: fieldID)
            }
        }
        values = [:]
        onDone()
    }

    // MARK: - Inputs

    private func labelled<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(Theme.ui(.small))
                .foregroundStyle(Theme.textDim)
                .frame(width: 80, alignment: .leading)
            content()
        }
    }

    private func input(_ prompt: String, text: Binding<String>, monospaced: Bool = false) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain)
            .font(monospaced ? Theme.mono(.body) : Theme.ui(.body))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
    }

    private func optional(_ keyPath: WritableKeyPath<VaultItem, String?>) -> Binding<String> {
        Binding(
            get: { draft[keyPath: keyPath] ?? "" },
            set: { draft[keyPath: keyPath] = $0.isEmpty ? nil : $0 }
        )
    }
}

/// Strong random passwords for the editor's generate button.
enum PasswordGenerator {
    static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789-_.!@#%")

    static func generate(length: Int = 24) -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<max(8, length)).map { _ in alphabet.randomElement(using: &generator)! })
    }
}
