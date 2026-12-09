import Darwin
import Foundation

/// Whether a process with a given name is running (for the connector, which has no
/// AppKit: is the MeetScribe app running, so that a "being transcribed" status is real?).
enum RunningProcesses {
    static func isRunning(named name: String) -> Bool {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBufferPointer { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count * MemoryLayout<pid_t>.size))
        }
        guard count > 0 else { return false }
        var buffer = [CChar](repeating: 0, count: 64)
        for pid in pids.prefix(Int(count)) where pid > 0 {
            guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
            let processName = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            if processName == name { return true }
        }
        return false
    }
}
