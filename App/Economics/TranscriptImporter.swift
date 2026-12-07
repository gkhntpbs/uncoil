import Foundation

/// Finds agents' transcripts and reads what is new in them into the Economics
/// store.
///
/// It runs off the main thread on its own database connection, and reads each
/// file from where it last stopped, so the first pass over months of history
/// is slow once and every later pass costs almost nothing. Nothing leaves the
/// Mac: transcripts are read in place, and only times, folders, model names and
/// token counts are kept — never what was said.
final class TranscriptImporter: @unchecked Sendable {
    struct Source: Equatable {
        var provider: AgentProvider
        /// A provider's config root: `~/.claude`, `~/.codex`, or a profile's.
        var root: URL
        /// The profile directory name; nil for the default root.
        var account: String?
    }

    struct File: Equatable {
        var url: URL
        var provider: AgentProvider
        /// Stable across runs: the path below the config root.
        var key: String
        var countsTime: Bool
        var account: String?
    }

    struct Progress: Equatable {
        var isRunning = false
        var filesDone = 0
        var filesTotal = 0
        var lastFinished: Date?
    }

    private let databaseURL: URL
    private let deviceID: String
    private let appVersion: String
    private let sources: () -> [Source]
    private let queue = DispatchQueue(label: "com.gokhantopbas.uncoil.economics-import", qos: .utility)
    private var running = false
    private let lock = NSLock()
    /// Lines are read in pieces this large, so a 70 MB transcript never sits
    /// in memory whole.
    static let chunkSize = 8 << 20

    /// Called on the main thread.
    var onProgress: @MainActor (Progress) -> Void = { _ in }
    var onError: @MainActor (Error) -> Void = { _ in }

    init(databaseURL: URL, deviceID: String, appVersion: String, sources: @escaping () -> [Source]) {
        self.databaseURL = databaseURL
        self.deviceID = deviceID
        self.appVersion = appVersion
        self.sources = sources
    }

    /// The default config roots plus every account profile's.
    static func defaultSources(profilesRoot: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Source] {
        var result = [
            Source(provider: .claude, root: home.appendingPathComponent(".claude", isDirectory: true)),
            Source(provider: .codex, root: home.appendingPathComponent(".codex", isDirectory: true)),
        ]
        for provider in [AgentProvider.claude, .codex] {
            let base = profilesRoot.appendingPathComponent(provider.rawValue, isDirectory: true)
            let children = (try? FileManager.default.contentsOfDirectory(
                at: base, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            )) ?? []
            for child in children.sorted(by: { $0.path < $1.path })
            where (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                result.append(Source(provider: provider, root: child, account: child.lastPathComponent))
            }
        }
        return result
    }

    /// Starts a pass unless one is already running.
    func run(now: @escaping () -> Date = Date.init) {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()
        queue.async { [self] in
            defer {
                lock.lock()
                running = false
                lock.unlock()
            }
            do {
                try pass(now: now)
            } catch {
                Task { @MainActor [onError] in onError(error) }
            }
        }
    }

    /// One pass over every transcript. Synchronous; the tests call it directly.
    func pass(now: () -> Date) throws {
        let database = try EconomicsDatabase(url: databaseURL, deviceID: deviceID, appVersion: appVersion)
        let files = sources().flatMap(Self.files(in:))
        var cursors = try database.importCursors()
        var progress = Progress(isRunning: true, filesDone: 0, filesTotal: files.count)
        report(progress)
        for file in files {
            let path = file.url.path
            let state = try read(file, from: cursors[path] ?? TranscriptState(), now: now(), database: database)
            cursors[path] = state
            progress.filesDone += 1
            if progress.filesDone % 10 == 0 { report(progress) }
        }
        progress.isRunning = false
        progress.lastFinished = now()
        report(progress)
    }

    private func report(_ progress: Progress) {
        Task { @MainActor [onProgress] in onProgress(progress) }
    }

    // MARK: - Finding transcripts

    static func files(in source: Source) -> [File] {
        let fm = FileManager.default
        var result: [File] = []
        // Symlinks resolved on both sides: an enumerator hands back
        // `/private/var/…` for a root given as `/var/…`.
        let rootPath = source.root.resolvingSymlinksInPath().path
        func key(_ url: URL) -> String {
            let path = url.resolvingSymlinksInPath().path
            guard path.hasPrefix(rootPath) else { return url.lastPathComponent }
            return String(path.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        switch source.provider {
        case .claude:
            let projects = source.root.appendingPathComponent("projects", isDirectory: true)
            for folder in (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? [] {
                for entry in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                    if entry.pathExtension == "jsonl" {
                        result.append(File(url: entry, provider: .claude, key: key(entry), countsTime: true, account: source.account))
                    } else {
                        let subagents = entry.appendingPathComponent("subagents", isDirectory: true)
                        for agent in (try? fm.contentsOfDirectory(at: subagents, includingPropertiesForKeys: nil)) ?? []
                        where agent.pathExtension == "jsonl" {
                            result.append(File(url: agent, provider: .claude, key: key(agent), countsTime: false, account: source.account))
                        }
                    }
                }
            }
        case .codex:
            let sessions = source.root.appendingPathComponent("sessions", isDirectory: true)
            let walker = fm.enumerator(at: sessions, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            while let entry = walker?.nextObject() as? URL {
                guard entry.pathExtension == "jsonl", entry.lastPathComponent.hasPrefix("rollout-") else { continue }
                result.append(File(url: entry, provider: .codex, key: key(entry), countsTime: true, account: source.account))
            }
        default:
            break
        }
        return result.sorted { $0.url.path < $1.url.path }
    }

    // MARK: - Reading one transcript

    /// Reads `file` from `state.offset` to its last complete line, commits
    /// what it found, and returns where it stopped.
    func read(_ file: File, from start: TranscriptState, now: Date, database: EconomicsDatabase) throws -> TranscriptState {
        var state = start
        let size = (try? FileManager.default.attributesOfItem(atPath: file.url.path)[.size] as? NSNumber)?.uint64Value ?? 0
        if size < state.offset {
            // Replaced or truncated: read it again from the top. Stable ids
            // keep anything already imported from counting twice.
            state = TranscriptState()
        }
        let format: TranscriptFormat.Type = file.provider == .codex ? CodexTranscript.self : ClaudeTranscript.self
        var output = TranscriptOutput()
        var committed = start

        if size > state.offset, let handle = try? FileHandle(forReadingFrom: file.url) {
            defer { try? handle.close() }
            try handle.seek(toOffset: state.offset)
            var pending = Data()
            while state.offset + UInt64(pending.count) < size {
                let wanted = min(Self.chunkSize, Int(size - state.offset) - pending.count)
                guard wanted > 0, let chunk = try handle.read(upToCount: wanted), !chunk.isEmpty else { break }
                pending.append(chunk)
                guard let lastNewline = pending.lastIndex(of: 0x0A) else { continue }
                let complete = pending[pending.startIndex...lastNewline]
                for line in complete.split(separator: 0x0A, omittingEmptySubsequences: true) {
                    let text = String(decoding: line, as: UTF8.self)
                    format.consume(Substring(text), key: file.key, countsTime: file.countsTime, state: &state, into: &output)
                }
                state.offset += UInt64(complete.count)
                pending = Data(pending[pending.index(after: lastNewline)...])
                // Commit as we go: a huge first read survives being interrupted.
                state.size = size
                output.stamp(account: file.account)
                try database.commitImport(path: file.url.path, state: state, output: output)
                committed = state
                output = TranscriptOutput()
            }
        }

        format.finish(key: file.key, now: now, state: &state, into: &output)
        state.size = size
        if !output.isEmpty || state != committed {
            output.stamp(account: file.account)
            try database.commitImport(path: file.url.path, state: state, output: output)
        }
        return state
    }
}

/// Which project a folder belongs to: the project whose root is the longest
/// prefix of it, so a worktree inside a project counts for that project.
struct ProjectPathResolver {
    /// Time and tokens from folders that are not one of the user's projects.
    static let outside = UUID(uuidString: "00000000-0000-0000-0000-00000000EC00")!

    private let roots: [(id: UUID, path: String)]
    private var cache: [String: UUID] = [:]

    init(projects: [(id: UUID, path: String)]) {
        roots = projects
            .map { (id: $0.id, path: Self.normalized($0.path)) }
            .filter { !$0.path.isEmpty && $0.path != "/" }
            .sorted { $0.path.count > $1.path.count }
    }

    mutating func project(for cwd: String) -> UUID {
        if let known = cache[cwd] { return known }
        let path = Self.normalized(cwd)
        let found = roots.first { path == $0.path || path.hasPrefix($0.path + "/") }?.id ?? Self.outside
        cache[cwd] = found
        return found
    }

    private static func normalized(_ path: String) -> String {
        var trimmed = (path as NSString).standardizingPath
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed
    }
}

/// Puts the imported history next to what Uncoil measured itself.
enum EconomicsHistory {
    /// Imported work becomes agent spans and prompts become signals, filed
    /// under the project their folder resolves to. Wherever Uncoil measured
    /// the same provider in the same project, the measurement wins: the
    /// imported span is cut around it, so one session is never counted twice.
    static func merge(
        measured: EconomicsActivity,
        imported: [ImportedActivity],
        usage: [TokenUsageRecord],
        resolver: inout ProjectPathResolver
    ) -> EconomicsActivity {
        var result = measured
        var measuredCover: [String: [DateInterval]] = [:]
        for span in measured.spans where span.actor == .agent {
            measuredCover["\(span.projectID)|\(span.provider?.rawValue ?? "")", default: []].append(span.interval)
        }
        for item in imported {
            let project = resolver.project(for: item.cwd)
            switch item.kind {
            case .prompt:
                result.signals.append(HumanSignal(id: item.id, at: item.start, kind: .prompt, projectID: project))
            case .agent:
                let cuts = measuredCover["\(project)|\(item.provider.rawValue)"] ?? []
                let pieces = ActivityCalculator.subtract([DateInterval(start: item.start, end: max(item.start, item.end))], cuts)
                for (index, piece) in pieces.enumerated() {
                    result.spans.append(ActivitySpan(
                        id: index == 0 ? item.id : .stable("\(item.id)|\(index)"),
                        actor: .agent, source: .imported, projectID: project,
                        provider: item.provider, modelID: item.model,
                        state: AgentSessionStatus.running.rawValue,
                        start: piece.start, end: piece.end
                    ))
                }
            }
        }
        result.usage = usage.map { UsageLine(record: $0, projectID: resolver.project(for: $0.cwd)) }
        return result
    }
}

/// A usage record with the project its folder resolved to.
struct UsageLine: Equatable {
    var record: TokenUsageRecord
    var projectID: UUID
    var cost: Decimal? { ModelPricing.cost(record) }
}

/// The importer as the interface sees it: whether a pass is running, how far
/// it got, and a way to ask for one.
@MainActor
final class EconomicsImportStatus: ObservableObject {
    static let shared = EconomicsImportStatus()

    @Published private(set) var progress = TranscriptImporter.Progress()
    /// Bumped when a pass finishes, so open pages re-read.
    @Published private(set) var generation = 0
    private var importer: TranscriptImporter?
    private var timer: Timer?

    /// Every five minutes: a running agent's tokens show up within that.
    static let interval: TimeInterval = 300

    func attach(_ importer: TranscriptImporter) {
        self.importer = importer
        importer.onProgress = { [weak self] progress in
            guard let self else { return }
            let finished = self.progress.isRunning && !progress.isRunning
            self.progress = progress
            if finished { self.generation += 1 }
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    var isAvailable: Bool { importer != nil }

    func refresh() {
        importer?.run()
    }
}
