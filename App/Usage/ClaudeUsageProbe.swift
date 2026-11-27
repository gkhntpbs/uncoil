import Foundation

/// Asks the installed `claude` CLI for its usage panel, in a pseudo-terminal.
///
/// A PTY rather than a pipe because the panel is a TUI: with pipes on its
/// standard streams the CLI takes itself to be non-interactive and prints
/// nothing worth parsing. This is the route Uncoil takes first — the CLI reads
/// its own login, so nobody is asked for a credential — and it is deliberately
/// hemmed in:
///
/// - **No tools.** `--allowed-tools ""` means the probe cannot read a file,
///   run a command or reach the network on the user's behalf. A monitor should
///   not be capable of doing work.
/// - **A dedicated working directory**, fixed rather than random. Claude keeps
///   history per project directory, so a fresh temporary path each refresh
///   would leave a trail of one-line projects in the user's history. One known
///   directory leaves one entry, and it is named so that whoever finds it can
///   tell what made it.
/// - **Bounded on every axis** — a deadline for the panel, a cap on how much
///   output is kept, and a kill on the way out through every exit.
final class ClaudeUsageProbe {
    struct Configuration {
        var executable: String
        var workingDirectory: URL
        /// `CLAUDE_CONFIG_DIR` for the account being asked about.
        var configDirectory: URL?
        /// How long to wait for the panel before giving up.
        var timeout: TimeInterval = 25
        /// Read after the last byte arrives before deciding the panel is done.
        var quietPeriod: TimeInterval = 1.2
        var maxBytes = 512 * 1024
        /// Also ask `/status`.
        ///
        /// Off, because nothing reads it: the panel `/usage` draws already
        /// carries both windows, and the account line it would add is not
        /// parsed. It cost eight seconds of a twenty-eight second probe to
        /// collect something nobody looked at.
        var includeStatus = false
        /// The highest folder checked for project files before the trust
        /// question is answered — Uncoil's data directory. Nil means the probe
        /// folder's parent.
        var trustBoundary: URL?
    }

    private let configuration: Configuration

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    /// Runs the probe and returns everything the CLI drew. Blocking.
    func run() throws -> String {
        try Self.prepareWorkingDirectory(configuration.workingDirectory)

        var master: Int32 = -1
        var slave: Int32 = -1
        var size = winsize(ws_row: 40, ws_col: 120, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &size) == 0 else {
            throw UsageFetchError(.processFailed, detail: "could not open a pty")
        }
        let slavePath = String(cString: ttyname(slave))

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        posix_spawn_file_actions_addopen(&fileActions, 0, slavePath, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&fileActions, 0, 1)
        posix_spawn_file_actions_adddup2(&fileActions, 0, 2)
        posix_spawn_file_actions_addclose(&fileActions, master)
        posix_spawn_file_actions_addclose(&fileActions, slave)
        posix_spawn_file_actions_addchdir_np(&fileActions, configuration.workingDirectory.path)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        let arguments = [configuration.executable, "--allowed-tools", ""]
        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment().map { strdup($0) } + [nil]

        var pid: pid_t = 0
        let status = posix_spawn(&pid, configuration.executable, &fileActions, &attr, argv, envp)

        argv.forEach { free($0) }
        envp.forEach { free($0) }
        posix_spawn_file_actions_destroy(&fileActions)
        posix_spawnattr_destroy(&attr)
        close(slave)

        guard status == 0 else {
            close(master)
            throw UsageFetchError(
                .processFailed,
                detail: "claude did not start: \(String(cString: strerror(status))) (\(configuration.executable))"
            )
        }
        defer { terminate(pid: pid, master: master) }

        return try converse(master: master)
    }

    // MARK: - Conversation

    private func converse(master: Int32) throws -> String {
        let terminal = PTYProbeTerminal(master: master, maxBytes: configuration.maxBytes)
        let boundary = configuration.trustBoundary
            ?? configuration.workingDirectory.deletingLastPathComponent()
        let directory = configuration.workingDirectory
        return try Self.converse(
            on: terminal,
            timeout: configuration.timeout,
            quietPeriod: configuration.quietPeriod,
            includeStatus: configuration.includeStatus,
            auditFolder: { ProbeDirectoryAudit.audit(directory, boundary: boundary) }
        )
    }

    /// How long the first read waits for either the trust question or the
    /// CLI's prompt before typing anyway. Only reached when neither is
    /// recognised; a recognised prompt ends the wait at once.
    static let firstScreenTimeout: TimeInterval = 6
    /// How long one answer to the trust question is given to take effect
    /// before it is sent once more.
    static let trustAnswerTimeout: TimeInterval = 1.2
    /// How long a recognised trust dialog is given to finish drawing.
    static let trustDrawTimeout: TimeInterval = 2

    /// Sends the commands and reads until the panel is there and has stopped
    /// changing.
    ///
    /// The quiet period is what makes this reliable without knowing the CLI's
    /// layout: a TUI redraws as it settles, so the first frame containing
    /// "Current session" is often incomplete. Waiting for the drawing to stop
    /// costs a second and is the difference between reading a panel and reading
    /// half of one.
    ///
    /// Static and terminal-agnostic so the whole script — the trust question
    /// included — can be driven by a fake terminal and a fake clock.
    static func converse(
        on terminal: ProbeTerminal,
        timeout: TimeInterval,
        quietPeriod: TimeInterval,
        includeStatus: Bool = false,
        auditFolder: () -> ProbeDirectoryAudit.Result,
        now: () -> Date = Date.init
    ) throws -> String {
        let deadline = now().addingTimeInterval(timeout)
        func settle(until limit: Date) {
            _ = terminal.read(until: { _ in false }, deadline: min(limit, now().addingTimeInterval(quietPeriod)))
        }

        // Let the CLI draw its prompt before typing into it; a slash command
        // sent before the input exists is swallowed. A first run in this
        // folder asks whether to trust it instead, and `/usage` typed into that
        // question is how the probe used to time out. The wait ends on either.
        _ = terminal.read(until: { text in
            ClaudeTrustPrompt.detect(text) != nil || ClaudeTrustPrompt.promptIsReady(text)
        }, deadline: min(deadline, now().addingTimeInterval(firstScreenTimeout)))

        var answeredTrust = false
        if ClaudeTrustPrompt.detect(terminal.output) != nil {
            // Recognised from its first lines; the options, the cursor and any
            // warning are drawn after. Judge the finished dialog, not the start
            // of one.
            _ = terminal.read(until: { ClaudeTrustPrompt.detect($0)?.focused != nil },
                              deadline: min(deadline, now().addingTimeInterval(trustDrawTimeout)))
            _ = terminal.read(until: { _ in false }, deadline: min(deadline, now().addingTimeInterval(0.4)))
            let detection = ClaudeTrustPrompt.detect(terminal.output) ?? .init()
            try answerTrust(detection, on: terminal, auditFolder: auditFolder, deadline: deadline, now: now)
            answeredTrust = true
        } else if ClaudeTrustPrompt.promptIsReady(terminal.output) {
            // The prompt is drawn; a short pause lets the input box finish
            // settling without spending the six seconds this used to cost.
            _ = terminal.read(until: { _ in false }, deadline: min(deadline, now().addingTimeInterval(0.3)))
        }

        terminal.write("/usage\r")
        var sawPanel = false
        // One retry: a slow first start can still swallow the first command.
        let firstTry = min(deadline, now().addingTimeInterval(10))
        sawPanel = terminal.read(until: { ClaudeUsagePanelParser.panelIsPresent($0) }, deadline: firstTry)
        if !sawPanel, now() < deadline {
            terminal.write("\u{1b}")
            terminal.write("/usage\r")
            sawPanel = terminal.read(until: { ClaudeUsagePanelParser.panelIsPresent($0) }, deadline: deadline)
        }
        if !sawPanel {
            // A trust question that arrived after the first read: never
            // answered blind, reported as what it is.
            if !answeredTrust, ClaudeTrustPrompt.detect(terminal.output) != nil {
                throw UsageFetchError(.workspaceTrustRequired, detail: "the trust question appeared late; open the probe folder once and answer it")
            }
            // What the CLI was showing instead is the whole diagnosis — a login
            // prompt, an update notice, an error. Logged (redacted), not shown.
            let tail = String(ClaudeUsagePanelParser.strippingANSI(terminal.output)
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .suffix(12)
                .joined(separator: " | ")
                .suffix(900))
            AppLog.log(.usage, "claude probe: no panel\(answeredTrust ? " (answered the trust prompt)" : ""); screen ended with: \(tail)")
        }

        if sawPanel {
            settle(until: deadline)
        }

        if includeStatus, now() < deadline {
            terminal.write("/status\r")
            let statusDeadline = min(deadline, now().addingTimeInterval(8))
            _ = terminal.read(until: { text in
                text.lowercased().contains("account") || text.lowercased().contains("login")
            }, deadline: statusDeadline)
            settle(until: statusDeadline)
        }

        let text = terminal.output
        guard !text.isEmpty else {
            throw UsageFetchError(.timedOut, detail: "claude produced no output")
        }
        return text
    }

    /// Answers the trust question "yes" — only when that is safe and certain.
    ///
    /// Safe: the folder holds nothing but the probe's README, so trusting it
    /// trusts nothing. Certain: the option the cursor is on can be read, and it
    /// is the affirmative one by the time Return is pressed. Anything less and
    /// the question is left for the user, because a keypress sent on a guess
    /// is a keypress into whatever the CLI happens to be asking.
    private static func answerTrust(
        _ detection: ClaudeTrustPrompt.Detection,
        on terminal: ProbeTerminal,
        auditFolder: () -> ProbeDirectoryAudit.Result,
        deadline: Date,
        now: () -> Date
    ) throws {
        if case .notPristine(let reason) = auditFolder() {
            throw UsageFetchError(.workspaceTrustRequired, detail: "probe folder is not pristine (\(reason)); not answering the trust question")
        }
        if detection.carriesWarning {
            throw UsageFetchError(.workspaceTrustRequired, detail: "the trust question warns about configuration it would load; not answering it")
        }
        guard let focused = detection.focused, detection.options.contains(.affirmative) else {
            throw UsageFetchError(.workspaceTrustRequired, detail: "could not tell which trust option is selected")
        }
        if focused != .affirmative {
            // The CLI redraws only the cursor glyph when it moves — no option
            // text — so the move is planned from the drawn order and each step
            // confirmed by its echo. A step that lands wrong can only land on
            // "No, exit", which closes the CLI without granting anything.
            guard let steps = detection.stepsToAffirmative, steps != 0, abs(steps) <= 3 else {
                throw UsageFetchError(.workspaceTrustRequired, detail: "could not tell where the trust option is")
            }
            let key = steps > 0 ? "\u{1b}[B" : "\u{1b}[A"
            for _ in 0..<abs(steps) {
                let mark = terminal.output.utf8.count
                terminal.write(key)
                let echoed = terminal.read(until: { text in
                    let drawn = Self.output(text, since: mark)
                    // Not ">": terminal queries such as `ESC[>0q` carry one.
                    return drawn.contains("❯") || drawn.contains("›")
                }, deadline: min(deadline, now().addingTimeInterval(trustAnswerTimeout)))
                guard echoed else {
                    throw UsageFetchError(.workspaceTrustRequired, detail: "could not move to the trust option")
                }
            }
        }

        // Once, and once more: a dialog that has only just opened can refuse
        // input for a moment, and Return sent into that is simply lost.
        for _ in 0..<2 {
            let mark = terminal.output.utf8.count
            terminal.write("\r")
            let ready = terminal.read(until: { text in
                ClaudeTrustPrompt.promptIsReady(Self.output(text, since: mark))
            }, deadline: min(deadline, now().addingTimeInterval(trustAnswerTimeout)))
            let after = Self.output(terminal.output, since: mark)
            let visible = !ClaudeUsagePanelParser.strippingANSI(after)
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if ready || (visible && ClaudeTrustPrompt.detect(after) == nil) {
                // Answered. Give the CLI a moment to draw its prompt.
                _ = terminal.read(until: { text in
                    ClaudeTrustPrompt.promptIsReady(Self.output(text, since: mark))
                }, deadline: min(deadline, now().addingTimeInterval(4)))
                return
            }
        }
        throw UsageFetchError(.workspaceTrustRequired, detail: "the trust question did not accept the answer")
    }

    /// The part of `text` that arrived after `mark` bytes.
    private static func output(_ text: String, since mark: Int) -> String {
        String(decoding: Array(text.utf8.dropFirst(mark)), as: UTF8.self)
    }

    // MARK: - Teardown

    /// The CLI is asked to leave, then made to.
    ///
    /// A TUI holding a PTY does not always exit on SIGTERM, and a probe that
    /// leaked one process per refresh would be worse than no probe: the leak
    /// would be invisible, and each copy holds a terminal open.
    private func terminate(pid: pid_t, master: Int32) {
        PTYProbeTerminal.write(master: master, text: "\u{0003}")           // ^C
        PTYProbeTerminal.write(master: master, text: "/exit\r")
        let deadline = Date().addingTimeInterval(1.5)
        var status: Int32 = 0
        while Date() < deadline {
            if waitpid(pid, &status, WNOHANG) == pid { close(master); return }
            usleep(50_000)
        }
        kill(pid, SIGTERM)
        let hardDeadline = Date().addingTimeInterval(1)
        while Date() < hardDeadline {
            if waitpid(pid, &status, WNOHANG) == pid { close(master); return }
            usleep(50_000)
        }
        kill(pid, SIGKILL)
        _ = waitpid(pid, &status, 0)
        close(master)
    }

    // MARK: - Environment

    /// A scrubbed environment plus the two things the CLI needs.
    ///
    /// `TERM` matters: without it the CLI cannot decide how to draw, and the
    /// panel this probe exists to read is the thing that does not appear.
    private func environment() -> [String] {
        var values: [String: String] = [:]
        let parent = ProcessInfo.processInfo.environment
        for key in ["HOME", "LANG", "TMPDIR", "SHELL", "USER", "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY",
                    "https_proxy", "http_proxy", "no_proxy"] {
            if let value = parent[key] { values[key] = value }
        }
        values["PATH"] = Self.probePATH(executable: configuration.executable)
        values["TERM"] = "xterm-256color"
        // Colour is stripped before parsing anyway, and asking for none makes
        // the text that survives closer to what a person reads.
        values["NO_COLOR"] = "1"
        if let directory = configuration.configDirectory {
            values["CLAUDE_CONFIG_DIR"] = directory.path
        }
        return values.map { "\($0.key)=\($0.value)" }
    }

    /// The PATH a probe runs with: the CLI's own folder first (an npm or nvm
    /// install keeps `node` beside `claude`), then the login shell's PATH, then
    /// the app's own.
    ///
    /// A Finder-launched app gets launchd's `/usr/bin:/bin:/usr/sbin:/sbin`.
    /// A `claude` that is a `#!/usr/bin/env node` script cannot start under
    /// that — which never showed on a Mac with the native build, and was the
    /// whole failure on one with the npm package.
    static func probePATH(executable: String) -> String {
        var directories: [String] = []
        func add(_ directory: String) {
            if !directory.isEmpty, !directories.contains(directory) { directories.append(directory) }
        }
        add((executable as NSString).deletingLastPathComponent)
        let resolved = (executable as NSString).resolvingSymlinksInPath
        add((resolved as NSString).deletingLastPathComponent)
        SettingsStore.interactivePATH.forEach(add)
        BinarySearchPath.directories().forEach(add)
        (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init).forEach(add)
        ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].forEach(add)
        return directories.joined(separator: ":")
    }

    /// Claude's trust question, in any wording `ClaudeTrustPrompt` knows.
    static func asksForTrust(_ text: String) -> Bool {
        ClaudeTrustPrompt.detect(text) != nil
    }

    /// Creates the probe folder with its README, if either is missing. Also
    /// used by the Fix flow, which opens `claude` in the same folder.
    static func prepareWorkingDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("README.md")
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let text = """
        # Uncoil usage probe

        Uncoil runs `claude` here, with every tool disabled, to read the panel
        `/usage` prints. It is a fixed directory rather than a fresh temporary
        one so that the CLI's own per-project history collects a single entry
        instead of one per reading.

        Nothing here is yours and nothing reads your projects. Deleting it is
        safe; it is created again the next time usage is read this way.
        """
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - Terminal

/// The two things a screen-reading probe does with a terminal: read until it
/// sees something, and type.
///
/// A protocol so the conversation — when to wait, when to answer, when to
/// give up — can be tested against a scripted screen instead of a real CLI,
/// and so the next probe that reads a TUI (Antigravity's `/usage`) is built on
/// the same pieces rather than repeating the trust-dialog bug. Deliberately not
/// `@MainActor`: probes block, and they run off the main actor.
protocol ProbeTerminal: AnyObject {
    /// Everything read so far.
    var output: String { get }

    /// Reads until `isDone` accepts the accumulated output, the deadline
    /// passes, or the terminal closes. Returns whether `isDone` accepted it.
    func read(until isDone: (String) -> Bool, deadline: Date) -> Bool

    func write(_ text: String)
}

/// A `ProbeTerminal` over the master side of a pseudo-terminal.
final class PTYProbeTerminal: ProbeTerminal {
    private let master: Int32
    private let maxBytes: Int
    private var collected = Data()

    init(master: Int32, maxBytes: Int) {
        self.master = master
        self.maxBytes = maxBytes
    }

    var output: String { String(decoding: collected, as: UTF8.self) }

    func read(until isDone: (String) -> Bool, deadline: Date) -> Bool {
        if isDone(output) { return true }
        var buffer = [UInt8](repeating: 0, count: 8192)
        while Date() < deadline {
            var readSet = fd_set()
            fdZero(&readSet)
            fdSet(master, &readSet)
            var timeout = timeval(tv_sec: 0, tv_usec: 200_000)
            let ready = select(master + 1, &readSet, nil, nil, &timeout)
            if ready <= 0 { continue }

            let count = Darwin.read(master, &buffer, buffer.count)
            // 0 is the child closing the terminal, -1 an error; either way
            // there is nothing more coming.
            guard count > 0 else { return false }
            if collected.count < maxBytes {
                collected.append(contentsOf: buffer[0..<count])
            }
            if isDone(output) { return true }
        }
        return false
    }

    func write(_ text: String) {
        Self.write(master: master, text: text)
    }

    static func write(master: Int32, text: String) {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBufferPointer { pointer in
            Darwin.write(master, pointer.baseAddress, pointer.count)
        }
    }
}

// MARK: - select() helpers

/// `fd_set` is a C bitfield with no Swift-visible API, so the two operations
/// this file needs are written out rather than reached for.
func fdZero(_ set: inout fd_set) {
    withUnsafeMutableBytes(of: &set) { raw in
        for index in raw.indices { raw[index] = 0 }
    }
}

func fdSet(_ fd: Int32, _ set: inout fd_set) {
    // An `fd_set` holds exactly FD_SETSIZE bits and no more. A descriptor above
    // that is not representable, and writing its bit anyway would run off the
    // end of the struct and corrupt whatever followed it — a process that has
    // been open long enough to reach fd 1024 is precisely the one that cannot
    // afford that.
    guard fd >= 0, fd < Int32(FD_SETSIZE) else { return }
    let intOffset = Int(fd) / 32
    let bitOffset = UInt32(Int(fd) % 32)
    withUnsafeMutableBytes(of: &set.fds_bits) { raw in
        guard let base = raw.baseAddress?.assumingMemoryBound(to: Int32.self) else { return }
        // Shifted as unsigned and reinterpreted, not converted. Bit 31 is the
        // sign bit: `Int32(1 << 31)` is 2_147_483_648, one past `Int32.max`,
        // and the conversion traps rather than wrapping. The bitfield wants
        // that bit set, not that number, so the pattern is what is written.
        base[intOffset] |= Int32(bitPattern: UInt32(1) << bitOffset)
    }
}

extension ClaudeUsagePanelParser {
    /// Whether the drawn text already holds a readable panel.
    ///
    /// Either label is enough. Waiting for both would time out on an account
    /// that has only one of them, and a partial panel read is better than no
    /// panel read as long as nothing is invented to fill the gap — which is
    /// exactly what the parser refuses to do.
    static func panelIsPresent(_ text: String) -> Bool {
        let lowered = strippingANSI(text).lowercased()
        return (sessionLabels + weekLabels).contains { lowered.contains($0) }
    }
}
