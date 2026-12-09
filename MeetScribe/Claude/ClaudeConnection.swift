import AppKit
import Foundation

/// Connects MeetScribe's connector (the `meetscribe-mcp` tool inside the app) to
/// the Claude desktop app and to Claude Code.
///
/// * Claude desktop app: adds an entry to
///   ~/Library/Application Support/Claude/claude_desktop_config.json (a backup of the
///   previous file is kept next to it). The Claude app reads it when it starts.
/// * Claude Code: runs `claude mcp add -s user meetscribe -- <tool>`. MeetScribe
///   never edits ~/.claude.json itself: Claude Code rewrites that file all the time.
enum ClaudeConnection {
    typealias Link = ClaudeLink
    typealias Status = ClaudeStatus

    struct ConnectResult: Sendable {
        var desktop = false
        var code = false
        var problems: [String] = []
    }

    /// Defaults keys for when Connect to Claude last changed each registration.
    static let desktopConnectedAtKey = "claudeDesktopConnectedAt"
    static let codeConnectedAtKey = "claudeCodeConnectedAt"
    /// Older single key (before the two above), still read as a fallback.
    static let legacyConnectedAtKey = "claudeConnectedAt"

    static let desktopBundleID = "com.anthropic.claudefordesktop"

    static var toolPath: String? {
        Bundle.main.url(forAuxiliaryExecutable: "meetscribe-mcp")?.path
    }

    static var desktopConfigURL: URL {
        home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }

    static var codeConfigURL: URL {
        home.appendingPathComponent(".claude.json")
    }

    static var desktopAppURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: desktopBundleID)
    }

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    // MARK: - Finding the claude command

    private final class CLICache: @unchecked Sendable {
        let lock = NSLock()
        var cli: URL?
        var path: String?
    }

    private static let cache = CLICache()

    /// The `claude` command-line tool (Claude Code): looked up through the user's shell
    /// as an interactive login shell (as Terminal finds it, so PATH set in ~/.zshrc by
    /// nvm, fnm, asdf or mise counts), then in the usual install places, then the copy of
    /// Claude Code inside the Claude app. A found tool is remembered; "not found" is not,
    /// so a later install is noticed. `refresh` looks again. The lookup runs without
    /// holding the lock, so a status check never waits for a shell.
    static func claudeCLI(refresh: Bool = false) -> URL? {
        cache.lock.lock()
        let known = cache.cli
        cache.lock.unlock()
        if let known, !refresh, FileManager.default.isExecutableFile(atPath: known.path) { return known }

        let shell = loginShellLookup()
        let found = shell.cli ?? fallbackCLI()
        cache.lock.lock()
        cache.cli = found
        if let path = shell.path { cache.path = path }
        cache.lock.unlock()
        return found
    }

    /// PATH for running `claude` (an npm install needs `node` on it).
    private static var runPath: String {
        cache.lock.lock()
        let shellPath = cache.path
        cache.lock.unlock()
        let homePath = home.path
        let fixed = "\(homePath)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        guard let shellPath, !shellPath.isEmpty else { return fixed }
        return shellPath + ":" + fixed
    }

    private static func loginShellLookup() -> (cli: URL?, path: String?) {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        // Markers keep the answer apart from anything the shell's start-up files print.
        let script = "printf '\\n@@MEETSCRIBE_PATH=%s\\n' \"$PATH\"; printf '@@MEETSCRIBE_CLAUDE=%s\\n' \"$(command -v claude 2>/dev/null)\""
        let result = run(URL(fileURLWithPath: shell), ["-ilc", script], path: nil, timeout: 6, mergeErrors: false)
        var path: String?
        var cli: URL?
        for line in result.output.split(separator: "\n").map(String.init) {
            if line.hasPrefix("@@MEETSCRIBE_PATH=") {
                path = String(line.dropFirst("@@MEETSCRIBE_PATH=".count))
            } else if line.hasPrefix("@@MEETSCRIBE_CLAUDE=") {
                let candidate = String(line.dropFirst("@@MEETSCRIBE_CLAUDE=".count))
                if candidate.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: candidate) {
                    cli = URL(fileURLWithPath: candidate)
                }
            }
        }
        return (cli, path)
    }

    private static func fallbackCLI() -> URL? {
        let homePath = home.path
        var candidates = [
            "\(homePath)/.local/bin/claude",
            "\(homePath)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(homePath)/.npm-global/bin/claude",
            "\(homePath)/.bun/bin/claude",
            "\(homePath)/.volta/bin/claude",
            "\(homePath)/.asdf/shims/claude",
            "\(homePath)/.local/share/mise/shims/claude",
            "\(homePath)/Library/pnpm/claude",
        ]
        // Node version managers keep one bin folder per Node version (newest first).
        for manager in [".nvm/versions/node", ".local/share/fnm/node-versions", "Library/Application Support/fnm/node-versions"] {
            let base = home.appendingPathComponent(manager, isDirectory: true)
            let versions = ((try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? [])
                .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            for version in versions {
                candidates.append(base.appendingPathComponent(version).appendingPathComponent("bin/claude").path)
                candidates.append(base.appendingPathComponent(version).appendingPathComponent("installation/bin/claude").path)
            }
        }
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return URL(fileURLWithPath: found)
        }
        return bundledClaudeCode()
    }

    /// The Claude Code that ships inside the Claude app:
    /// ~/Library/Application Support/Claude/claude-code/<version>/<build>/claude.app.
    private static func bundledClaudeCode() -> URL? {
        let base = home.appendingPathComponent("Library/Application Support/Claude/claude-code", isDirectory: true)
        let fm = FileManager.default
        let versions = ((try? fm.contentsOfDirectory(atPath: base.path)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        for version in versions {
            let versionFolder = base.appendingPathComponent(version, isDirectory: true)
            for build in (try? fm.contentsOfDirectory(atPath: versionFolder.path)) ?? [] {
                let binary = versionFolder
                    .appendingPathComponent(build, isDirectory: true)
                    .appendingPathComponent("claude.app/Contents/MacOS/claude")
                if fm.isExecutableFile(atPath: binary.path) { return binary }
            }
        }
        return nil
    }

    // MARK: - Status

    static func status() -> Status {
        let tool = toolPath

        let desktop: Link
        if desktopAppURL == nil {
            desktop = .notInstalled
        } else if let registered = ClaudeConfig.registeredCommand(in: try? Data(contentsOf: desktopConfigURL)) {
            desktop = registered == tool ? .connected : .outdated
        } else {
            desktop = .notConnected
        }

        // User-scope servers live in ~/.claude.json (read only here). A registration
        // counts even when the claude command itself is not found.
        let code: Link
        if let registered = ClaudeConfig.registeredCommand(in: try? Data(contentsOf: codeConfigURL)) {
            code = registered == tool ? .connected : .outdated
        } else {
            code = claudeCLI() == nil ? .notInstalled : .notConnected
        }

        // When each Claude last started the connector: from the heartbeat file, or from
        // a connector Claude is running right now (started by an older MeetScribe that
        // wrote no heartbeat, or before the heartbeat file was cleared).
        let heartbeat = ConnectorHeartbeat.load()
        let running = ConnectorProcesses.running()
        func latest(_ dates: Date?...) -> Date? { dates.compactMap { $0 }.max() }
        return Status(
            desktop: desktop,
            code: code,
            desktopLastSeen: latest(
                ConnectorHeartbeat.lastSeen(code: false, in: heartbeat),
                running.filter { $0.client == .desktop }.map(\.started).max()
            ),
            codeLastSeen: latest(
                ConnectorHeartbeat.lastSeen(code: true, in: heartbeat),
                running.filter { $0.client == .code }.map(\.started).max()
            ),
            desktopConnectedAt: date(desktopConnectedAtKey),
            codeConnectedAt: date(codeConnectedAtKey)
        )
    }

    private static func date(_ key: String) -> Date? {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: key) as? Date ?? defaults.object(forKey: legacyConnectedAtKey) as? Date
    }

    /// Remembers that a registration changed now (the client must load it again).
    static func noteConnected(desktop: Bool, code: Bool, at date: Date = Date()) {
        let defaults = UserDefaults.standard
        if desktop { defaults.set(date, forKey: desktopConnectedAtKey) }
        if code { defaults.set(date, forKey: codeConnectedAtKey) }
    }

    // MARK: - Actions

    /// Opens a new Claude chat with `request` already typed in (the user presses
    /// Return). Falls back to just opening the app. Keep personal data out of
    /// `request`: it travels in a URL.
    static func openNewChat(request: String) {
        if let url = ClaudeRequests.newChatURL(request: request), desktopAppURL != nil, NSWorkspace.shared.open(url) {
            return
        }
        openClaudeApp()
    }

    /// Registers the connector everywhere Claude is installed.
    static func connect() -> ConnectResult {
        var result = ConnectResult()
        guard let tool = toolPath else {
            result.problems.append("The connector tool is missing from MeetScribe.app; reinstall MeetScribe.")
            return result
        }

        let before = status()
        if desktopAppURL != nil && before.desktop == .connected {
            result.desktop = true  // already points at this app: leave the file (and its backup) alone
        } else if desktopAppURL != nil {
            do {
                let url = desktopConfigURL
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let existing = try? Data(contentsOf: url)
                let updated = try ClaudeConfig.addingServer(to: existing, command: tool)
                if let existing, !existing.isEmpty {
                    try existing.write(to: url.appendingPathExtension("meetscribe-backup"), options: .atomic)
                }
                try updated.write(to: url, options: .atomic)
                result.desktop = true
                Log.app.notice("Connected to the Claude desktop app")
            } catch {
                result.problems.append("Claude app: \(error.localizedDescription)")
            }
        }

        if before.code == .connected {
            // Already registered with this app's connector: removing and re-adding it
            // could only lose a working registration if the add failed.
            result.code = true
        } else if let cli = claudeCLI(refresh: true) {
            // Replace any older registration (for example from another copy of the app).
            _ = run(cli, ["mcp", "remove", "-s", "user", ClaudeConfig.serverName], path: runPath, timeout: 30)
            let added = run(cli, ["mcp", "add", "-s", "user", ClaudeConfig.serverName, "--", tool], path: runPath, timeout: 30)
            if added.status == 0 {
                result.code = true
                Log.app.notice("Connected to Claude Code (\(cli.path, privacy: .public))")
            } else {
                let output = added.output.trimmingCharacters(in: .whitespacesAndNewlines)
                result.problems.append("Claude Code: \(output.isEmpty ? "claude mcp add failed" : output)")
            }
        }

        if desktopAppURL == nil && claudeCLI() == nil {
            result.problems.append("Neither the Claude app nor Claude Code was found on this Mac.")
        }
        return result
    }

    static func openClaudeApp() {
        guard let url = desktopAppURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Runs a command and returns its exit status and output (stdout, plus stderr when
    /// `mergeErrors`). Gives up after `timeout` seconds: the command is stopped and
    /// whatever it printed so far is returned, even if a program it started keeps the
    /// output pipe open.
    private static func run(_ executable: URL, _ arguments: [String], path: String?, timeout: TimeInterval, mergeErrors: Bool = true) -> (status: Int32, output: String) {
        final class Collector: @unchecked Sendable {
            let lock = NSLock()
            var data = Data()
            func append(_ chunk: Data) { lock.lock(); data.append(chunk); lock.unlock() }
            var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        if let path { environment["PATH"] = path }
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = mergeErrors ? pipe : FileHandle.nullDevice
        let collector = Collector()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { collector.append(chunk) }
        }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return (-1, error.localizedDescription)
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
        }
        // Collect what is already buffered, then stop reading (a grandchild may still
        // hold the pipe open; we do not wait for it).
        Thread.sleep(forTimeInterval: 0.05)
        pipe.fileHandleForReading.readabilityHandler = nil
        let status = process.isRunning ? -1 : process.terminationStatus
        return (status, collector.text)
    }
}
