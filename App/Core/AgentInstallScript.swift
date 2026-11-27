import CryptoKit
import Foundation

/// A vendor's remote install script — `curl -fsSL <url> | bash` — and the one
/// way Uncoil will ever run it.
///
/// The project's rule for remote install scripts, applied literally: each run
/// needs the user's explicit approval, shows the exact command and where it
/// comes from, and happens visibly in a terminal — never headless, never in
/// the background, never as a side effect of another button. And not as a
/// blind pipe either: the script is downloaded to a file first, its size and
/// SHA-256 are shown, and the file that was shown is the file that runs.
struct AgentInstallScript: Equatable, Sendable {
    let provider: AgentProvider
    let url: URL

    /// The vendor's documented one-liner, exactly as published.
    var documentedCommand: String { "curl -fsSL \(url.absoluteString) | bash" }

    /// The host the script comes from, shown as its origin.
    var origin: String { url.host ?? url.absoluteString }

    /// Antigravity CLI's documented installer, which puts `agy` into
    /// `~/.local/bin`.
    static let antigravity = AgentInstallScript(
        provider: .antigravity,
        url: URL(string: "https://antigravity.google/cli/install.sh")!
    )

    /// The install script for a provider, when installing it means one.
    static func script(for provider: AgentProvider) -> AgentInstallScript? {
        switch provider {
        case .antigravity: .antigravity
        case .claude, .codex, .gemini, .opencode, .grok, .hermes, .cursor, .terminal, .uncoil: nil
        }
    }
}

/// The script as downloaded, before anyone has agreed to run it.
struct DownloadedInstallScript: Equatable, Sendable {
    let script: AgentInstallScript
    let fileURL: URL
    let sha256: String
    let size: Int

    static func digest(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The user's "Run" on one particular download.
///
/// The only way to make one is `AgentInstallScriptRunner.approve(_:)`, which
/// only the confirmation sheet's Run button calls. It names the digest that
/// was on screen, so an approval cannot be carried over to a different file.
struct AgentInstallApproval: Equatable, Sendable {
    let script: AgentInstallScript
    let sha256: String
    fileprivate init(script: AgentInstallScript, sha256: String) {
        self.script = script
        self.sha256 = sha256
    }
}

enum AgentInstallScriptRunner {
    enum Failure: Error, Equatable {
        case notHTTPS
        case downloadFailed(String)
        case empty
        case tooLarge(Int)
    }

    /// Install scripts are a few kilobytes; anything past this is not one.
    static let maximumSize = 1_024 * 1_024

    /// The approval token. Called from the confirmation sheet's Run button
    /// and nowhere else.
    static func approve(_ downloaded: DownloadedInstallScript) -> AgentInstallApproval {
        AgentInstallApproval(script: downloaded.script, sha256: downloaded.sha256)
    }

    /// The command the visible terminal runs, or nil — and nothing runs —
    /// unless the approval names this download and the file on disk still
    /// hashes to what was shown.
    static func command(
        for downloaded: DownloadedInstallScript,
        approval: AgentInstallApproval?,
        readFile: (URL) -> Data? = { FileManager.default.contents(atPath: $0.path) }
    ) -> String? {
        guard let approval,
              approval.script == downloaded.script,
              approval.sha256 == downloaded.sha256,
              let data = readFile(downloaded.fileURL),
              DownloadedInstallScript.digest(of: data) == downloaded.sha256
        else { return nil }
        let quoted = "'" + downloaded.fileURL.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "/bin/bash \(quoted)"
    }

    /// Downloads the script into `directory` (Uncoil's own, never the
    /// project). Writes a file and nothing else; runs nothing.
    static func download(
        _ script: AgentInstallScript,
        into directory: URL,
        fetch: (URL) async throws -> Data = { url in
            let (data, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw Failure.downloadFailed("HTTP \(http.statusCode)")
            }
            return data
        }
    ) async throws -> DownloadedInstallScript {
        guard script.url.scheme == "https" else { throw Failure.notHTTPS }
        let data: Data
        do {
            data = try await fetch(script.url)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.downloadFailed(error.localizedDescription)
        }
        guard !data.isEmpty else { throw Failure.empty }
        guard data.count <= maximumSize else { throw Failure.tooLarge(data.count) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("\(script.provider.rawValue)-install.sh")
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return DownloadedInstallScript(
            script: script,
            fileURL: file,
            sha256: DownloadedInstallScript.digest(of: data),
            size: data.count
        )
    }

    /// Where downloads go: under Uncoil's data directory.
    static func downloadDirectory(dataDirectory: URL = ProjectStore.defaultDirectory()) -> URL {
        dataDirectory.appendingPathComponent("install-scripts", isDirectory: true)
    }
}
