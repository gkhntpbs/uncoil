import Foundation

/// Recognises the question Claude Code asks the first time it runs in a
/// folder — "is this a project you trust?" — on the screen the usage probe
/// reads.
///
/// Pure, and deliberately strict, because a match makes the probe press a
/// key. One marker is never enough on its own: the word "trust" can appear in
/// a welcome tip or a release note, and answering a question nobody asked is
/// how a monitor starts doing things on its own. A match needs two markers, or
/// one marker and an answer line ("Yes, I trust this folder", "No, exit").
///
/// Everything is compared with whitespace removed. A TUI places words with
/// cursor movements rather than spaces, so the gap between "Quick" and
/// "safety" may arrive as an escape, as one space, or as nothing at all once
/// the escapes are stripped; squeezing both sides makes the three the same.
///
/// The CLI words this dialog in its own UI language, not Uncoil's. Wording in
/// another language is not recognised, by design: the probe then never answers
/// it, and the Fix flow — the user answering in a real terminal — is the way
/// out.
enum ClaudeTrustPrompt {
    struct Detection: Equatable {
        enum Option: Equatable {
            /// "Yes, I trust this folder" / the legacy "Yes, proceed".
            case affirmative
            /// "No, exit".
            case negative
        }

        /// The option the dialog's cursor (`❯` or `>`) is on, when it can be
        /// told. Nil means it cannot, and the probe must not guess.
        var focused: Option?

        /// The dialog says trusting the folder would load configuration —
        /// pre-approved tool permissions, settings, MCP servers — found in it or
        /// above it. The CLI then also focuses "No" by default. The probe never
        /// overrides that: it is exactly the case trust must not be given blind.
        var carriesWarning: Bool = false

        /// The answers in the order the dialog lists them, from its most
        /// recent full drawing. Claude Code 2.1.332 lists "No, exit" first.
        var options: [Option] = []

        var affirmativeIsFocused: Bool { focused == .affirmative }

        /// Arrow presses from the focused option to the affirmative one:
        /// positive is down, negative up, nil when either position is unknown.
        var stepsToAffirmative: Int? {
            guard let focused,
                  let from = options.firstIndex(of: focused),
                  let to = options.firstIndex(of: .affirmative) else { return nil }
            return to - from
        }
    }

    /// Phrases only the trust dialog uses, current wording first.
    static let markers = [
        "quick safety check",
        "trust this folder",
        "one you trust",
        "accessing workspace",
        // Wording before Claude Code 2.1.
        "trust the files",
        "do you trust",
    ]

    /// Answer lines. Matched as whole options, never as loose words.
    static let affirmativeOptions = ["yes, i trust this folder", "yes, proceed"]
    static let negativeOptions = ["no, exit"]

    /// Phrases the dialog adds when the folder, or one above it, holds
    /// configuration that trusting it would load (seen in Claude Code 2.1.332:
    /// "This folder pre-approves 1 tool permission in
    /// .claude/settings.local.json … Trusting this folder loads …").
    static let warningMarkers = [
        "pre-approves",
        "trusting this folder loads",
        "apply without asking",
        "settings.local.json",
        "settings.json",
        ".mcp.json",
        "mcp server",
    ]

    /// Shown under Claude Code's input box once it is ready to take a command.
    /// Seeing one means there is no trust question to wait for.
    static let promptReadyMarkers = ["? for shortcuts", "/help for help"]

    static func detect(_ screen: String) -> Detection? {
        let text = squeezed(screen)
        guard !text.isEmpty else { return nil }

        let markerCount = markers.map(squeezed).filter { text.contains($0) }.count
        let hasOption = (affirmativeOptions + negativeOptions).map(squeezed).contains { text.contains($0) }
        guard markerCount >= 2 || (markerCount >= 1 && hasOption) else { return nil }

        return Detection(
            focused: focusedOption(in: text),
            carriesWarning: warningMarkers.map(squeezed).contains { text.contains($0) },
            options: optionOrder(in: text)
        )
    }

    /// Whether the CLI's own prompt has been drawn.
    static func promptIsReady(_ screen: String) -> Bool {
        let text = squeezed(screen)
        return promptReadyMarkers.map(squeezed).contains { text.contains($0) }
    }

    /// The option the last-drawn cursor points at.
    ///
    /// The last one, because a TUI redraws the dialog as the cursor moves and
    /// the screen this sees holds every frame.
    private static func focusedOption(in text: String) -> Detection.Option? {
        let options = (affirmativeOptions + negativeOptions).map(squeezed)
            .map(NSRegularExpression.escapedPattern(for:))
            .joined(separator: "|")
        // `❯ Yes, I trust this folder`, `> 1. Yes, proceed`.
        guard let regex = try? NSRegularExpression(pattern: "(?:❯|›|>)(?:[0-9]+\\.)?(\(options))") else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let last = regex.matches(in: text, range: range).last,
              let optionRange = Range(last.range(at: 1), in: text) else { return nil }
        let option = String(text[optionRange])
        if affirmativeOptions.map(squeezed).contains(option) { return .affirmative }
        if negativeOptions.map(squeezed).contains(option) { return .negative }
        return nil
    }

    /// The order of the answers in the last full drawing of the dialog — the
    /// text after the last line that opens it.
    private static func optionOrder(in text: String) -> [Detection.Option] {
        let openers = ["quick safety check", "do you trust", "accessing workspace"].map(squeezed)
        let start = openers.compactMap { text.range(of: $0, options: .backwards)?.lowerBound }.max()
            ?? text.startIndex
        let frame = text[start...]
        var found: [(String.Index, Detection.Option)] = []
        for option in affirmativeOptions.map(squeezed) {
            if let range = frame.range(of: option) { found.append((range.lowerBound, .affirmative)) }
        }
        for option in negativeOptions.map(squeezed) {
            if let range = frame.range(of: option) { found.append((range.lowerBound, .negative)) }
        }
        var order: [Detection.Option] = []
        for (_, option) in found.sorted(by: { $0.0 < $1.0 }) where !order.contains(option) {
            order.append(option)
        }
        return order
    }

    /// ANSI stripped, lower-cased, every whitespace character removed.
    static func squeezed(_ raw: String) -> String {
        let stripped = ClaudeUsagePanelParser.strippingANSI(raw).lowercased()
        return String(stripped.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0)
        }.map(Character.init))
    }
}

/// Checks that the folder the probe would tell Claude to trust holds nothing
/// that trusting it could act on.
///
/// Answering "yes, I trust this folder" is safe only because the folder is
/// Uncoil's own and empty but for the README the probe wrote. If anything has
/// appeared there — project instructions, an MCP config, settings, a git
/// checkout — or in a folder above it up to Uncoil's data directory, the
/// answer would extend trust to something Uncoil did not put there, so the
/// probe refuses and asks the user instead.
enum ProbeDirectoryAudit {
    enum Result: Equatable {
        case pristine
        case notPristine(String)

        var isPristine: Bool { self == .pristine }
    }

    /// What may live in the probe folder. `.DS_Store` because Finder writes one
    /// the moment someone looks inside.
    static let allowedEntries: Set<String> = ["README.md", ".DS_Store"]

    /// Files Claude Code reads from a trusted folder or its parents.
    static let forbiddenNames = [".claude", ".mcp.json", "CLAUDE.md", "CLAUDE.local.md", ".git"]

    /// - Parameters:
    ///   - directory: the probe's working directory.
    ///   - boundary: the highest folder to check, inclusive — Uncoil's data
    ///     directory. Nil checks the probe folder alone.
    static func audit(
        _ directory: URL, boundary: URL?, fileManager: FileManager = .default
    ) -> Result {
        let path = directory.standardizedFileURL.path
        if isSymlink(path, fileManager: fileManager) {
            return .notPristine("\(directory.lastPathComponent) is a symbolic link")
        }
        guard let entries = try? fileManager.contentsOfDirectory(atPath: path) else {
            return .notPristine("\(directory.lastPathComponent) cannot be listed")
        }
        let unexpected = entries.filter { !allowedEntries.contains($0) }.sorted()
        if !unexpected.isEmpty {
            return .notPristine("unexpected item(s) in the probe folder: \(unexpected.joined(separator: ", "))")
        }

        guard let boundary else { return .pristine }
        let limit = boundary.standardizedFileURL.path
        var current = directory.standardizedFileURL.deletingLastPathComponent()
        // Only walk up when the boundary really is above the probe folder; a
        // boundary elsewhere would otherwise walk to `/`.
        guard path.hasPrefix(limit.hasSuffix("/") ? limit : limit + "/") else { return .pristine }
        while true {
            for name in forbiddenNames {
                let candidate = current.appendingPathComponent(name).path
                if (try? fileManager.attributesOfItem(atPath: candidate)) != nil {
                    return .notPristine("\(name) found in \(current.lastPathComponent)")
                }
            }
            if current.path == limit || current.path == "/" { break }
            current = current.deletingLastPathComponent()
        }
        return .pristine
    }

    private static func isSymlink(_ path: String, fileManager: FileManager) -> Bool {
        let type = (try? fileManager.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
        return type == .typeSymbolicLink
    }
}
