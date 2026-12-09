import Foundation

/// "Clear…": moves every recording folder that is not in use to the Trash.
///
/// It walks the folders under the recordings root directly (not only the readable
/// recordings), so a folder with a damaged session.json is cleared too. A folder is
/// in use when the app says so (recording, saving, transcribing) or when someone
/// holds its lock (for example another copy of MeetScribe).
enum RecordingCleaner {
    struct Result: Equatable, Sendable {
        var moved = 0
        var inUse = 0
        var failed = 0
        var firstError: String?

        var message: String {
            if moved == 0 && inUse == 0 && failed == 0 { return "There were no recordings to clear." }
            var parts = ["Moved \(moved) recording\(moved == 1 ? "" : "s") to the Trash."]
            if inUse > 0 { parts.append("\(inUse) in use \(inUse == 1 ? "was" : "were") kept.") }
            if failed > 0 {
                parts.append("\(failed) could not be moved" + (firstError.map { ": \($0)" } ?? "") + ".")
            }
            return parts.joined(separator: " ")
        }
    }

    /// The folders under the recordings root that are recordings: they hold a
    /// session.json, a recording lock or audio files (even when session.json is
    /// damaged). Other folders, such as one the user made for archiving, are left alone.
    static func candidates(in store: RecordingStore) -> [URL] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: store.root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let audio: Set<String> = ["caf", "m4a", "wav"]
        return folders.filter { folder in
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
            let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
            return names.contains(RecordingStore.metadataFileName)
                || names.contains(FolderLock.fileName)
                || names.contains { audio.contains(($0 as NSString).pathExtension.lowercased()) }
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func clearAll(
        store: RecordingStore,
        isBusy: (UUID) -> Bool,
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) -> Result {
        var result = Result()
        for folder in candidates(in: store) {
            if let metadata = try? store.load(folder: folder), isBusy(metadata.id) {
                result.inUse += 1
                continue
            }
            guard let lock = FolderLock(folder: folder) else {
                result.inUse += 1
                continue
            }
            lock.release()
            do {
                try trash(folder)
                result.moved += 1
                Log.store.notice("Moved \(folder.lastPathComponent, privacy: .public) to the Trash")
            } catch {
                result.failed += 1
                if result.firstError == nil { result.firstError = error.localizedDescription }
            }
        }
        return result
    }
}
