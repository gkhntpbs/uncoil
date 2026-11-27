import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Interface Presets — named sets of interface settings: apply one,
/// undo it, save the current setup as one, and move them between Macs as files.
///
/// Not the session presets (roles a child session takes) and not Blueprints:
/// these are about how Uncoil looks, moves and interrupts.
struct InterfacePresetsSettingsPage: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var theme: ThemeStore
    @ObservedObject var store: InterfacePresetStore

    @State private var saving = false
    @State private var renaming: InterfacePreset?
    @State private var reviewing: ImportReview?
    @State private var problem: String?

    init(store: InterfacePresetStore = .shared) {
        self.store = store
    }

    private var bridge: InterfaceSettingsBridge {
        InterfaceSettingsBridge(settings: settings, theme: theme)
    }

    var body: some View {
        let current = bridge.capture()
        let modified = store.isModified(current: current)
        SettingsPage(title: String(localized: "Interface Presets")) {
            currentSection(modified: modified)
            Section {
                ForEach(InterfacePreset.builtIns) { preset in
                    card(preset, modified: modified)
                }
            } header: {
                Text("Built-in")
            }
            Section {
                if store.userPresets.isEmpty {
                    SettingsNote(String(localized: "Presets you save or import appear here."))
                        .settingsID("presets.empty")
                }
                ForEach(store.userPresets) { preset in
                    card(preset, modified: modified)
                }
            } header: {
                Text("Your Presets")
            } footer: {
                SettingsNote(String(localized: "A preset holds interface settings only: theme, attention, notifications, menu bar, sidebar, quick launch, terminal and shortcuts. Accounts, agent locations, launch arguments, permissions, language and per-project notification settings never travel with it."))
            }
        }
        .sheet(isPresented: $saving) {
            InterfacePresetSaveSheet(existingNames: store.presets.map(\.displayName)) { name, description, tags, sections in
                saving = false
                do {
                    try store.createFromCurrent(
                        name: name, description: description, tags: tags,
                        sections: sections, via: bridge
                    )
                } catch let error as InterfacePresetStore.StoreError {
                    problem = error.message
                } catch {
                    problem = error.localizedDescription
                }
            } cancel: {
                saving = false
            }
        }
        .sheet(item: $renaming) { preset in
            InterfacePresetRenameSheet(name: preset.name) { name in
                renaming = nil
                do { try store.rename(id: preset.id, to: name) } catch let error as InterfacePresetStore.StoreError {
                    problem = error.message
                } catch {
                    problem = error.localizedDescription
                }
            } cancel: {
                renaming = nil
            }
        }
        .sheet(item: $reviewing) { review in
            InterfacePresetImportSheet(
                fileName: review.fileName,
                validation: review.validation,
                changes: review.validation.preset.map {
                    InterfacePresetDiff.changes(from: current, to: $0.settings)
                } ?? []
            ) { applyNow in
                reviewing = nil
                importReviewed(review.validation, apply: applyNow)
            } cancel: {
                reviewing = nil
            }
        }
        .alert(
            String(localized: "Interface preset"),
            isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })
        ) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    // MARK: Current

    @ViewBuilder
    private func currentSection(modified: Bool) -> some View {
        Section {
            LabeledContent {
                HStack(spacing: 6) {
                    Text(store.appliedPreset?.displayName ?? String(localized: "None"))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if store.appliedPreset != nil, modified {
                        InterfacePresetBadge(text: String(localized: "Modified"), tint: Theme.warn)
                    }
                }
                .settingsID("presets.applied")
            } label: {
                SettingsLabel(
                    title: String(localized: "In effect"),
                    detail: String(localized: "The last preset applied. Modified: a setting it covers has changed since.")
                )
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { currentActions }
                VStack(alignment: .leading, spacing: 8) { currentActions }
            }
            if let undo = store.undo {
                SettingsNote(String(localized: "Undo puts back the settings “\(undo.presetName)” replaced."))
            }
            if !store.lastReport.skippedLauncherEntries.isEmpty {
                SettingsNote(String(localized: "Quick-launch entries skipped because the agent is not installed: \(store.lastReport.skippedLauncherEntries.map(\.displayName).joined(separator: ", "))."))
                    .settingsID("presets.skipped")
            }
        } header: {
            Text("Current")
        }
    }

    @ViewBuilder
    private var currentActions: some View {
        Button(String(localized: "Save Current as…")) { saving = true }
            .settingsID("presets.saveCurrent")
        Button(String(localized: "Undo Apply")) {
            store.undoLastApply(via: bridge)
        }
        .disabled(store.undo == nil)
        .settingsID("presets.undo")
        Button(String(localized: "Import…")) { chooseImport() }
            .settingsID("presets.import")
    }

    // MARK: Cards

    private func card(_ preset: InterfacePreset, modified: Bool) -> some View {
        let isApplied = store.applied?.presetID == preset.id
        return InterfacePresetCard(
            preset: preset,
            isApplied: isApplied,
            isModified: isApplied && modified,
            apply: { apply(preset) },
            duplicate: { run { try store.duplicate(id: preset.id) } },
            export: { export(preset) },
            rename: preset.isBuiltIn ? nil : { renaming = preset },
            delete: preset.isBuiltIn ? nil : { run { try store.delete(id: preset.id) } }
        )
    }

    private func apply(_ preset: InterfacePreset) {
        run { try store.apply(id: preset.id, via: bridge) }
    }

    private func run(_ body: () throws -> Any) {
        do {
            _ = try body()
        } catch let error as InterfacePresetStore.StoreError {
            problem = error.message
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: Files

    private func export(_ preset: InterfacePreset) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = InterfacePresetFiles.fileName(for: preset)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run { try store.exportData(id: preset.id).write(to: url, options: .atomic) }
    }

    private func chooseImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reviewing = ImportReview(fileName: url.lastPathComponent, validation: InterfacePresetFiles.read(url, store: store))
    }

    private func importReviewed(_ validation: InterfacePresetValidation, apply applyNow: Bool) {
        do {
            let preset = try store.importPreset(validation)
            if applyNow { try store.apply(id: preset.id, via: bridge) }
        } catch let error as InterfacePresetStore.StoreError {
            problem = error.message
        } catch {
            problem = error.localizedDescription
        }
    }

    struct ImportReview: Identifiable {
        let id = UUID()
        var fileName: String
        var validation: InterfacePresetValidation
    }
}

/// Reading and naming preset files.
enum InterfacePresetFiles {
    /// A file name from the preset's name: letters, digits and dashes only.
    static func fileName(for preset: InterfacePreset) -> String {
        let slug = preset.displayName.lowercased()
            .map { $0.isLetter || $0.isNumber ? String($0) : "-" }
            .joined()
            .split(separator: "-")
            .joined(separator: "-")
        return (slug.isEmpty ? "interface-preset" : slug) + ".uncoil-preset.json"
    }

    /// The file's validation, refusing to read a file past the size cap at all.
    @MainActor
    static func read(_ url: URL, store: InterfacePresetStore) -> InterfacePresetValidation {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard size <= InterfacePresetSchema.maximumBytes else {
            return InterfacePresetValidation(
                preset: nil,
                issues: [.init(severity: .error, code: .tooLarge, path: "", detail: "\(size) bytes")]
            )
        }
        guard let data = FileManager.default.contents(atPath: url.path) else {
            return InterfacePresetValidation(
                preset: nil, issues: [.init(severity: .error, code: .notJSON, path: "")]
            )
        }
        return store.review(data)
    }
}

// MARK: - Pieces

struct InterfacePresetBadge: View {
    let text: String
    var tint: Color = Theme.highlight

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

/// One preset: what it is called, what it does, what it touches, and the
/// buttons for it. Apply is the one action shown; the rest sit in a menu so
/// the row never runs out of width.
struct InterfacePresetCard: View {
    let preset: InterfacePreset
    var isApplied = false
    var isModified = false
    var apply: () -> Void = {}
    var duplicate: () -> Void = {}
    var export: () -> Void = {}
    var rename: (() -> Void)?
    var delete: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(preset.displayName)
                        .font(.body.weight(.medium))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if isApplied {
                        HStack(spacing: 4) {
                            InterfacePresetBadge(text: String(localized: "Applied"))
                            if isModified {
                                InterfacePresetBadge(text: String(localized: "Modified"), tint: Theme.warn)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(-1)

                Button(String(localized: "Apply"), action: apply)
                    .disabled(isApplied && !isModified)
                    .fixedSize()
                    .settingsID("presets.apply.\(preset.id)")
                Menu {
                    Button(String(localized: "Duplicate"), action: duplicate)
                    Button(String(localized: "Export…"), action: export)
                    if let rename {
                        Button(String(localized: "Rename…"), action: rename)
                    }
                    if let delete {
                        Divider()
                        Button(String(localized: "Delete"), role: .destructive, action: delete)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(String(localized: "More actions for \(preset.displayName)"))
                .settingsID("presets.more.\(preset.id)")
            }
            if !preset.displayDescription.isEmpty {
                Text(preset.displayDescription)
                    .font(.caption)
                    .foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(preset.settings.sections.map(\.title).joined(separator: " · "))
                .font(.caption2)
                .foregroundStyle(Theme.textFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
        .settingsID("presets.card.\(preset.id)")
    }
}

/// "Save current as…": a name, an optional description and tags, and which
/// sections to keep.
struct InterfacePresetSaveSheet: View {
    let existingNames: [String]
    let save: (_ name: String, _ description: String, _ tags: [String], _ sections: [InterfaceSection]) -> Void
    let cancel: () -> Void

    @State private var name = ""
    @State private var description = ""
    @State private var tags = ""
    @State private var sections = Set(InterfaceSection.allCases)

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var parsedTags: [String] {
        tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private var canSave: Bool {
        !trimmedName.isEmpty && trimmedName.count <= InterfacePresetSchema.maximumNameLength
            && description.count <= InterfacePresetSchema.maximumDescriptionLength
            && parsedTags.count <= InterfacePresetSchema.maximumTags
            && parsedTags.allSatisfy { $0.count <= InterfacePresetSchema.maximumTagLength }
            && !sections.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Current Settings as a Preset")
                .font(.headline)
            SettingsTextField(
                title: String(localized: "Name"),
                detail: String(localized: "Up to 60 characters."),
                text: $name
            )
            .settingsID("presets.save.name")
            SettingsTextField(
                title: String(localized: "Description"),
                detail: String(localized: "Optional, up to 280 characters."),
                text: $description,
                lineLimit: 2...4
            )
            .settingsID("presets.save.description")
            SettingsTextField(
                title: String(localized: "Tags"),
                detail: String(localized: "Optional, separated by commas: at most 8, each up to 24 characters."),
                text: $tags
            )
            .settingsID("presets.save.tags")
            VStack(alignment: .leading, spacing: 6) {
                Text("Include")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(InterfaceSection.allCases) { section in
                        Toggle(section.title, isOn: Binding(
                            get: { sections.contains(section) },
                            set: { if $0 { sections.insert(section) } else { sections.remove(section) } }
                        ))
                        .toggleStyle(.checkbox)
                        .settingsID("presets.save.section.\(section.rawValue)")
                    }
                }
            }
            HStack {
                Spacer()
                Button(String(localized: "Cancel"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "Save")) {
                    save(
                        trimmedName, description.trimmingCharacters(in: .whitespacesAndNewlines),
                        parsedTags, InterfaceSection.allCases.filter(sections.contains)
                    )
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
                .settingsID("presets.save.confirm")
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(Theme.bg)
        .tint(Theme.highlight)
    }
}

struct InterfacePresetRenameSheet: View {
    @State var name: String
    let rename: (String) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename Preset")
                .font(.headline)
            SettingsTextField(title: String(localized: "Name"), text: $name, onSubmit: { rename(name) })
                .settingsID("presets.rename.name")
            HStack {
                Spacer()
                Button(String(localized: "Cancel"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "Rename")) { rename(name) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .settingsID("presets.rename.confirm")
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(Theme.bg)
        .tint(Theme.highlight)
    }
}

/// What an import file holds, what was wrong with it, and what applying it
/// would change — read before anything is kept.
struct InterfacePresetImportSheet: View {
    let fileName: String
    let validation: InterfacePresetValidation
    let changes: [InterfacePresetChange]
    let accept: (_ applyNow: Bool) -> Void
    let cancel: () -> Void

    static let maximumPathsShown = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Import Interface Preset")
                    .font(.headline)
                Text(fileName)
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    summary
                    if !validation.issues.isEmpty { issues }
                    if validation.isAccepted { changeList }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 360)
            HStack(spacing: 8) {
                Spacer()
                Button(String(localized: "Cancel"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "Import")) { accept(false) }
                    .disabled(!validation.isAccepted)
                    .settingsID("presets.import.keep")
                Button(String(localized: "Import and Apply")) { accept(true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!validation.isAccepted)
                    .settingsID("presets.import.apply")
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(Theme.bg)
        .tint(Theme.highlight)
    }

    @ViewBuilder
    private var summary: some View {
        if let preset = validation.preset, validation.isAccepted {
            VStack(alignment: .leading, spacing: 4) {
                Text(preset.name)
                    .font(.body.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                if !preset.description.isEmpty {
                    Text(preset.description)
                        .font(.caption)
                        .foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SettingsStatusLine(
                    level: validation.warnings.isEmpty ? .ok : .warning,
                    text: validation.warnings.isEmpty
                        ? String(localized: "Valid preset.")
                        : String(localized: "Valid. Corrected or ignored: \(validation.warnings.count).")
                )
            }
            .settingsID("presets.import.summary")
        } else {
            SettingsStatusLine(level: .error, text: String(localized: "This file cannot be imported."))
                .settingsID("presets.import.rejected")
        }
    }

    private var issues: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Validation")
                .font(.subheadline.weight(.semibold))
            ForEach(validation.issues.sorted { $0.severity > $1.severity }) { issue in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: issue.severity == .error ? "xmark.octagon" : "exclamationmark.triangle")
                        .foregroundStyle(issue.severity == .error ? Theme.danger : Theme.warn)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(issue.message)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        if !issue.path.isEmpty {
                            Text(issue.path)
                                .font(.caption2.monospaced())
                                .foregroundStyle(Theme.textFaint)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }
        }
        .settingsID("presets.import.issues")
    }

    private var changeList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What Changes")
                .font(.subheadline.weight(.semibold))
            if changes.isEmpty {
                Text("Nothing: your settings already match this preset.")
                    .font(.caption)
                    .foregroundStyle(Theme.textDim)
            }
            ForEach(changes) { change in
                VStack(alignment: .leading, spacing: 1) {
                    Text(String(localized: "\(change.section.title): \(change.paths.count) changed"))
                        .font(.caption.weight(.medium))
                    Text(Self.pathSummary(change.paths))
                        .font(.caption2.monospaced())
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
            }
        }
        .settingsID("presets.import.changes")
    }

    static func pathSummary(_ paths: [String]) -> String {
        let shown = paths.prefix(maximumPathsShown).joined(separator: ", ")
        return paths.count > maximumPathsShown ? shown + ", …" : shown
    }
}
