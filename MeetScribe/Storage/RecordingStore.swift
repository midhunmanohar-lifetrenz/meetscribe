import Foundation

struct StoredSession: Identifiable, Sendable, Equatable {
    let folder: URL
    var metadata: SessionMetadata

    var id: UUID { metadata.id }

    var mixedFileURL: URL? {
        guard let name = metadata.mixedFile else { return nil }
        let url = folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

/// Recording folders live under
/// `~/Library/Application Support/MeetScribe/Recordings/<date time title>/`
/// and each contains `session.json` plus the audio files.
final class RecordingStore: Sendable {
    static let metadataFileName = "session.json"

    let root: URL

    static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent("MeetScribe", isDirectory: true)
            .appendingPathComponent("Recordings", isDirectory: true)
    }

    init(root: URL = RecordingStore.defaultRoot) {
        self.root = root
    }

    func ensureRoot() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Creates a new, uniquely named folder for a recording.
    func makeSessionFolder(title: String, startedAt: Date) throws -> URL {
        try ensureRoot()
        let base = Self.folderName(title: title, startedAt: startedAt)
        var candidate = root.appendingPathComponent(base, isDirectory: true)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(base) (\(counter))", isDirectory: true)
            counter += 1
        }
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
        return candidate
    }

    static func folderName(title: String, startedAt: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return "\(formatter.string(from: startedAt)) \(sanitize(title))"
    }

    /// Makes a meeting title safe to use as a folder name.
    static func sanitize(_ title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        let cleanedScalars = title.unicodeScalars.map { forbidden.contains($0) ? " " : Character($0) }
        var cleaned = String(cleanedScalars)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        // No leading dots (hidden files, "..") even after the spaces between them go.
        while let first = cleaned.first, first == "." || first.isWhitespace {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        if cleaned.count > 60 {
            cleaned = String(cleaned.prefix(60)).trimmingCharacters(in: .whitespaces)
        }
        return cleaned.isEmpty ? "Meeting" : cleaned
    }

    // MARK: - Metadata

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    func save(_ metadata: SessionMetadata, in folder: URL) throws {
        let data = try Self.encoder.encode(metadata)
        try data.write(to: folder.appendingPathComponent(Self.metadataFileName), options: .atomic)
    }

    /// Serialises read-modify-write updates of session.json within this process, so
    /// two writers (say transcription and "Send to Claude") never undo each other.
    private static let updateLock = NSLock()

    /// Loads the folder's current session.json, applies `change` and saves it.
    @discardableResult
    func update(folder: URL, _ change: (inout SessionMetadata) -> Void) throws -> SessionMetadata {
        Self.updateLock.lock()
        defer { Self.updateLock.unlock() }
        var metadata = try load(folder: folder)
        change(&metadata)
        try save(metadata, in: folder)
        return metadata
    }

    /// Documents saved next to a recording (for example minutes written by Claude).
    static let documentsFolderName = "documents"

    func documents(in folder: URL) -> [String] {
        let documentsFolder = folder.appendingPathComponent(Self.documentsFolderName, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: documentsFolder.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted()
    }

    func load(folder: URL) throws -> SessionMetadata {
        let data = try Data(contentsOf: folder.appendingPathComponent(Self.metadataFileName))
        return try Self.decoder.decode(SessionMetadata.self, from: data)
    }

    /// All readable recordings, newest first. Folders without a readable
    /// `session.json` are skipped (and logged) rather than failing the list.
    func allSessions() -> [StoredSession] {
        guard let folders = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var sessions: [StoredSession] = []
        for folder in folders {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            do {
                sessions.append(StoredSession(folder: folder, metadata: try load(folder: folder)))
            } catch {
                Log.store.error("Skipping unreadable recording folder \(folder.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return sessions.sorted { $0.metadata.startedAt > $1.metadata.startedAt }
    }

    /// Recordings whose capture or encoding never finished (crash, forced quit, power loss).
    func incompleteSessions() -> [StoredSession] {
        allSessions().filter { $0.metadata.status.isIncomplete }
    }
}
