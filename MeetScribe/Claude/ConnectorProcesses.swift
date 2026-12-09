import Darwin
import Foundation

/// Finds the MeetScribe connectors that Claude is running right now, and which Claude
/// started each one: the Claude app starts `meetscribe-mcp` through its own helper,
/// Claude Code through its `claude` program (which may itself run inside the Claude
/// app). Together with the heartbeat file this tells "connected and loaded" from
/// "connected, but Claude has not reloaded its connectors yet", also for connectors
/// started by an older MeetScribe that wrote no heartbeat.
enum ConnectorProcesses {
    enum Client: Equatable, Sendable {
        case desktop
        case code
    }

    struct Running: Equatable, Sendable {
        let client: Client
        let started: Date
    }

    static func running(named toolName: String = "meetscribe-mcp") -> [Running] {
        var result: [Running] = []
        for pid in allPIDs() where name(of: pid) == toolName {
            guard let info = bsdInfo(pid) else { continue }
            let started = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
            if let client = client(startedBy: pid_t(info.pbi_ppid)) {
                result.append(Running(client: client, started: started))
            }
        }
        return result
    }

    /// Classifies a launcher by its executable path: Claude Code (`…/claude`, the copy
    /// under `claude-code/`, or the CLI's `claude/versions/<version>`), or the Claude app
    /// (`Claude.app/Contents/MacOS/Claude`).
    /// Walks up the parent chain, since both may start the connector through a helper.
    static func classify(launcherPaths: [String]) -> Client? {
        for path in launcherPaths {
            // The standalone CLI runs from ~/.local/share/claude/versions/<version>.
            if path.contains("/claude-code/") || path.contains("/claude/versions/")
                || (path as NSString).lastPathComponent == "claude" { return .code }
            if path.hasSuffix("/Claude.app/Contents/MacOS/Claude") { return .desktop }
        }
        return nil
    }

    // MARK: - libproc

    private static func client(startedBy parent: pid_t) -> Client? {
        var paths: [String] = []
        var current = parent
        for _ in 0..<6 {
            guard current > 1 else { break }
            if let path = path(of: current) { paths.append(path) }
            guard let info = bsdInfo(current) else { break }
            current = pid_t(info.pbi_ppid)
        }
        return classify(launcherPaths: paths)
    }

    private static func allPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBufferPointer { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count * MemoryLayout<pid_t>.size))
        }
        guard count > 0 else { return [] }
        return Array(pids.prefix(Int(count))).filter { $0 > 0 }
    }

    private static func name(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 64)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) } : nil
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) } : nil
    }

    private static func bsdInfo(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }
}
