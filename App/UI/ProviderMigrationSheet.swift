import SwiftUI

/// Previews a provider migration, applies it on the user's click, and undoes
/// it the same way.
///
/// Everything shown comes from `ProviderMigrationPlan` — the list read here is
/// the list applied. Nothing migrates on open, on launch or on update.
struct ProviderMigrationSheet: View {
    let from: AgentProvider
    let to: AgentProvider

    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var projectStore: ProjectStore
    @EnvironmentObject private var sessionStore: SessionStore
    @Environment(\.dismiss) private var dismiss

    @State private var choices: [UUID: ProviderMigrationPlan.SessionChoice] = [:]
    @State private var plan: ProviderMigrationPlan?
    @State private var message: (level: SettingsStatusLine.Level, text: String)?
    @State private var installing: AgentInstallScript?
    @State private var renamed: Set<UUID> = []

    private var lifecycle: ProviderLifecycle { from.descriptor.lifecycle }
    private var migrationID: String { lifecycle.migrationID ?? "\(from.rawValue)-to-\(to.rawValue)" }
    private var isApplied: Bool { settings.appliedProviderMigrations.contains(migrationID) }
    private var successorInstalled: Bool { settings.binaryPath(for: to) != nil }

    private var service: ProviderMigrationService {
        ProviderMigrationService(
            settings: settings,
            projects: projectStore,
            dataDirectory: ProjectStore.defaultDirectory()
        )
    }

    /// Sessions whose process may be alive. A session the store knows ended
    /// is not; one Uncoil has not heard about yet (`unknown`, the state every
    /// session starts in before the daemon answers) is treated as alive.
    private var runningSessionIDs: Set<UUID> {
        Set(projectStore.sessions.filter { record in
            guard record.endedAt == nil else { return false }
            let status = sessionStore.status(of: record.id)
            return status == .unknown || (status.isKnownLive && status != .hibernated)
        }.map(\.id))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !successorInstalled { installRow }
                    if let plan { planList(plan) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 220, maxHeight: 420)
            if let message {
                SettingsStatusLine(level: message.level, text: message.text)
            }
            footer
        }
        .padding(20)
        .frame(width: 620)
        .background(Theme.bg)
        .tint(Theme.highlight)
        .accessibilityIdentifier("providerMigration.sheet")
        .onAppear(perform: replan)
        .sheet(item: Binding(
            get: { installing.map(InstallTarget.init) },
            set: { installing = $0?.script }
        )) { target in
            AgentInstallScriptSheet(script: target.script) {
                Task {
                    await settings.resolveBinaries()
                    replan()
                }
            }
            .environmentObject(settings)
        }
    }

    private struct InstallTarget: Identifiable {
        let script: AgentInstallScript
        var id: String { script.provider.rawValue }
    }

    // MARK: - Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ProviderMark(provider: from, size: 18)
                Image(systemName: "arrow.right").foregroundStyle(Theme.textDim)
                ProviderMark(provider: to, size: 18)
                Text("Move Uncoil's setup from \(from.descriptor.fullName) to \(to.descriptor.fullName)")
                    .font(.headline)
                    .foregroundStyle(Theme.text)
            }
            if let works = lifecycle.stillWorksFor {
                Text(works)
                    .font(Theme.ui(.body))
                    .foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Nothing changes until you click Migrate. Uncoil backs up its settings and sessions first, and Undo puts them back.")
                .font(Theme.ui(.small))
                .foregroundStyle(Theme.textFaint)
                .fixedSize(horizontal: false, vertical: true)
            if let url = lifecycle.learnMoreURL {
                Link(String(localized: "Learn more"), destination: url)
                    .font(Theme.ui(.small, .semibold))
            }
        }
    }

    @ViewBuilder
    private var installRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(Theme.warn).frame(width: 7, height: 7)
                Text("\(to.descriptor.fullName) is not installed yet. Sessions converted now start once it is.")
                    .font(Theme.ui(.body))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let script = AgentInstallScript.script(for: to) {
                Button(String(localized: "Install \(to.descriptor.displayName)…")) { installing = script }
                    .accessibilityIdentifier("providerMigration.install")
            }
        }
    }

    @ViewBuilder
    private func planList(_ plan: ProviderMigrationPlan) -> some View {
        if isApplied {
            SettingsStatusLine(level: .ok, text: String(localized: "This migration has been applied. Undo restores what it changed."))
        } else if plan.isEmpty {
            SettingsStatusLine(level: .neutral, text: String(localized: "Nothing of Uncoil's refers to \(from.descriptor.fullName) — there is nothing to migrate."))
        } else {
            Text("Migrate will")
                .font(Theme.ui(.small, .semibold))
                .foregroundStyle(Theme.textFaint)
            ForEach(plan.changes) { item in
                itemRow(item, plan: plan)
            }
        }
        let reported = plan.reportOnly
        if !reported.isEmpty {
            Text("Not changed")
                .font(Theme.ui(.small, .semibold))
                .foregroundStyle(Theme.textFaint)
                .padding(.top, 4)
            ForEach(reported) { item in
                itemRow(item, plan: plan)
            }
        }
    }

    @ViewBuilder
    private func itemRow(_ item: ProviderMigrationPlan.Item, plan: ProviderMigrationPlan) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: item.isChange ? "checkmark.circle" : "info.circle")
                .foregroundStyle(item.isChange ? Theme.ok : Theme.textDim)
            Text(item.summary(in: plan))
                .font(Theme.ui(.body))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            switch item {
            case .convertSession(let id, _), .keepSession(let id, _):
                Picker("", selection: Binding(
                    get: { choices[id] ?? (item.isChange ? .convert : .keep) },
                    set: { choices[id] = $0; replan() }
                )) {
                    Text("Convert").tag(ProviderMigrationPlan.SessionChoice.convert)
                    Text("Keep").tag(ProviderMigrationPlan.SessionChoice.keep)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 140)
                .disabled(isApplied)
            case .renameWorkspaceSkills(let projectID, let path):
                Button(renamed.contains(projectID) ? String(localized: "Renamed") : String(localized: "Rename…")) {
                    renameSkills(projectID: projectID, root: path)
                }
                .disabled(renamed.contains(projectID))
            default:
                EmptyView()
            }
        }
    }

    private var footer: some View {
        HStack {
            if isApplied {
                Button(String(localized: "Undo Migration"), role: .destructive) { undo() }
                    .accessibilityIdentifier("providerMigration.undo")
            }
            Spacer()
            Button(String(localized: "Close")) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Migrate")) { apply() }
                .buttonStyle(.borderedProminent)
                .disabled(isApplied || (plan?.isEmpty ?? true))
                .accessibilityIdentifier("providerMigration.apply")
        }
    }

    // MARK: - Actions

    private func replan() {
        plan = service.plan(
            migrationID: migrationID, from: from, to: to,
            runningSessionIDs: runningSessionIDs, sessionChoices: choices
        )
    }

    private func apply() {
        guard let plan else { return }
        do {
            try service.apply(plan)
            message = (.ok, String(localized: "Migrated. Undo is here if you want it back."))
            Task { await AgentHookupService.shared.scan() }
        } catch {
            message = (.error, String(localized: "The migration did not complete and was rolled back: \(String(describing: error))"))
        }
        replan()
    }

    private func undo() {
        do {
            try service.undo(migrationID: migrationID)
            message = (.ok, String(localized: "Undone. Uncoil's setup is back as it was."))
            Task { await AgentHookupService.shared.scan() }
        } catch {
            message = (.error, String(localized: "Undo failed: \(String(describing: error))"))
        }
        replan()
    }

    /// The separate, explicit action for a project's own files: moves
    /// `.gemini/skills` to `.agents/skills`, and only when the destination is
    /// free.
    private func renameSkills(projectID: UUID, root: String) {
        let base = URL(fileURLWithPath: root)
        let source = base.appendingPathComponent(".gemini/skills")
        let destination = base.appendingPathComponent(".agents/skills")
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            message = (.warning, String(localized: "\(destination.path) already exists; nothing was moved."))
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try FileManager.default.moveItem(at: source, to: destination)
            renamed.insert(projectID)
        } catch {
            message = (.error, String(localized: "The folder could not be renamed: \(error.localizedDescription)"))
        }
    }
}
