import Foundation
import OSLog

/// Keeps a log file you can open: `~/Library/Logs/MeetScribe/MeetScribe.log`.
///
/// The app writes its events to the macOS unified log (see `Log`). This copies this
/// app's own entries into a plain text file every few seconds, when the app quits and
/// when asked, so the log survives restarts. The file holds when things happened and
/// what MeetScribe did (recording started/stopped, transcription steps, errors, speaker
/// separation results); never transcript text. Recording folder names are in it, and
/// they contain the meeting title. It is limited to about 1 MB plus one older file.
final class AppLogFile: @unchecked Sendable {
    static let shared = AppLogFile()

    static let maxBytes = 1_000_000

    static var url: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/MeetScribe/MeetScribe.log")
    }

    private let queue = DispatchQueue(label: "com.lifetrenz.meetscribe.logfile")
    private var copiedUpTo = Date.distantPast
    private var timer: DispatchSourceTimer?

    /// Starts copying (call once at launch).
    func start() {
        queue.async { [self] in
            copyNewEntries()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 10, repeating: 10)
            timer.setEventHandler { [weak self] in self?.copyNewEntries() }
            timer.resume()
            self.timer = timer
        }
    }

    /// Copies everything logged so far, then returns (so the file is complete).
    func flush() {
        queue.sync { copyNewEntries() }
    }

    private func copyNewEntries() {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
              let entries = try? store.getEntries(
                at: store.position(date: copiedUpTo),
                matching: NSPredicate(format: "subsystem == %@", Log.subsystem))
        else { return }
        var text = ""
        var newest = copiedUpTo
        for case let entry as OSLogEntryLog in entries where entry.date > copiedUpTo && entry.level != .debug {
            text += Self.line(for: entry)
            newest = max(newest, entry.date)
        }
        guard !text.isEmpty else { return }
        Self.append(text, to: Self.url)
        copiedUpTo = newest
    }

    static func line(for entry: OSLogEntryLog) -> String {
        let level: String
        switch entry.level {
        case .error: level = "ERROR"
        case .fault: level = "FAULT"
        case .info: level = "info "
        default: level = "info "
        }
        return "\(timestamp(entry.date)) \(level) [\(entry.category)] \(entry.composedMessage)\n"
    }

    static func timestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }

    /// Appends to the file, first moving a file that has grown past `maxBytes` aside
    /// (replacing the previous older one).
    static func append(_ text: String, to url: URL, maxBytes: Int = AppLogFile.maxBytes) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size >= maxBytes {
            let older = url.deletingPathExtension().appendingPathExtension("1.log")
            try? fm.removeItem(at: older)
            try? fm.moveItem(at: url, to: older)
        }
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
    }
}
