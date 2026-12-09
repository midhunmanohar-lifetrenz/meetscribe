import XCTest

/// "Clear…" and how saving merges into session.json.
final class RecordingCleanerTests: XCTestCase {
    private func makeRecording(_ store: RecordingStore, _ title: String, minutesAgo: Double = 0) throws -> StoredSession {
        let started = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - minutesAgo * 60).rounded(.down))
        let folder = try store.makeSessionFolder(title: title, startedAt: started)
        var metadata = SessionMetadata(title: title, startedAt: started, captureSource: "All Mac audio",
                                       microphoneEnabled: true, tracks: [], appVersion: "test")
        metadata.status = .ready
        try store.save(metadata, in: folder)
        return StoredSession(folder: folder, metadata: metadata)
    }

    /// A stand-in for the Trash: moves folders into a separate directory.
    private func fakeTrash() throws -> (URL, (URL) throws -> Void) {
        let bin = try TestAudio.tempFolder()
        return (bin, { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) })
    }

    func testClearsEverythingNotInUseIncludingDamagedFolders() throws {
        let store = RecordingStore(root: try TestAudio.tempFolder())
        let busy = try makeRecording(store, "Being transcribed", minutesAgo: 3)
        _ = try makeRecording(store, "Old one", minutesAgo: 10)
        let locked = try makeRecording(store, "Locked by another copy", minutesAgo: 5)
        let damaged = store.root.appendingPathComponent("2026-01-01 10-00-00 Damaged", isDirectory: true)
        try FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: damaged.appendingPathComponent("session.json"))
        try Data("note".utf8).write(to: store.root.appendingPathComponent("stray file.txt"))

        let lock = try XCTUnwrap(FolderLock(folder: locked.folder))
        defer { lock.release() }
        let (bin, trash) = try fakeTrash()
        let result = RecordingCleaner.clearAll(store: store, isBusy: { $0 == busy.id }, trash: trash)

        XCTAssertEqual(result.moved, 2, "the old one and the damaged folder")
        XCTAssertEqual(result.inUse, 2, "the busy and the locked one")
        XCTAssertEqual(result.failed, 0)
        XCTAssertEqual(Set(store.allSessions().map(\.metadata.title)), ["Being transcribed", "Locked by another copy"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: bin.appendingPathComponent(damaged.lastPathComponent).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.root.appendingPathComponent("stray file.txt").path), "only folders are cleared")
        XCTAssertEqual(result.message, "Moved 2 recordings to the Trash. 2 in use were kept.")
    }

    func testFoldersThatAreNotRecordingsAreLeftAlone() throws {
        let store = RecordingStore(root: try TestAudio.tempFolder())
        _ = try makeRecording(store, "Real one")
        let archive = store.root.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive.appendingPathComponent("2025 meetings"), withIntermediateDirectories: true)
        let audioOnly = store.root.appendingPathComponent("2026-01-02 09-00-00 Crashed", isDirectory: true)
        try FileManager.default.createDirectory(at: audioOnly, withIntermediateDirectories: true)
        try Data([1]).write(to: audioOnly.appendingPathComponent("mic.caf"))
        XCTAssertEqual(RecordingCleaner.candidates(in: store).map(\.lastPathComponent).sorted(),
                       ["2026-01-02 09-00-00 Crashed", store.allSessions()[0].folder.lastPathComponent].sorted())
        let (_, trash) = try fakeTrash()
        let result = RecordingCleaner.clearAll(store: store, isBusy: { _ in false }, trash: trash)
        XCTAssertEqual(result.moved, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path), "the user's own folder stays")
    }

    func testTrashFailuresAreCountedSeparately() throws {
        struct Refused: LocalizedError { var errorDescription: String? { "Permission denied" } }
        let store = RecordingStore(root: try TestAudio.tempFolder())
        _ = try makeRecording(store, "One")
        _ = try makeRecording(store, "Two", minutesAgo: 1)
        let result = RecordingCleaner.clearAll(store: store, isBusy: { _ in false }, trash: { _ in throw Refused() })
        XCTAssertEqual(result.moved, 0)
        XCTAssertEqual(result.inUse, 0)
        XCTAssertEqual(result.failed, 2)
        XCTAssertEqual(result.message, "Moved 0 recordings to the Trash. 2 could not be moved: Permission denied.")
    }

    func testNothingToClear() throws {
        let store = RecordingStore(root: try TestAudio.tempFolder())
        XCTAssertEqual(RecordingCleaner.clearAll(store: store, isBusy: { _ in false }, trash: { _ in }).message, "There were no recordings to clear.")
        let missing = RecordingStore(root: URL(fileURLWithPath: "/nonexistent/MeetScribe"))
        XCTAssertEqual(RecordingCleaner.clearAll(store: missing, isBusy: { _ in false }, trash: { _ in }).moved, 0)
    }

    func testSavingKeepsChangesMadeMeanwhile() throws {
        let store = RecordingStore(root: try TestAudio.tempFolder())
        let recording = try makeRecording(store, "Retro")
        // The user stops sharing and adds a name while the recording is being saved.
        try store.update(folder: recording.folder) {
            $0.sharedWithClaude = false
            $0.participants = ["Vandha"]
            $0.warnings = ["Earlier warning"]
        }
        var owned = recording.metadata
        owned.status = .failed
        owned.duration = 42
        owned.warnings = ["Saving failed"]
        let merged = FinalizeJob.record(owned, in: recording.folder, store: store)
        XCTAssertEqual(merged.status, .failed)
        XCTAssertEqual(merged.duration, 42)
        XCTAssertEqual(merged.participants, ["Vandha"])
        XCTAssertEqual(merged.sharedWithClaude, false)
        XCTAssertEqual(merged.warnings, ["Earlier warning", "Saving failed"])
        XCTAssertEqual(try store.load(folder: recording.folder), merged)

        // A later full save (Retry) clears the earlier save problems.
        try store.update(folder: recording.folder) { $0.saveProblems = ["Microphone track could not be saved"] }
        var retried = owned
        retried.status = .ready
        retried.saveProblems = nil
        XCTAssertNil(FinalizeJob.record(retried, in: recording.folder, store: store).saveProblems)

        // A damaged session.json is simply replaced.
        try Data("{".utf8).write(to: recording.folder.appendingPathComponent("session.json"))
        XCTAssertEqual(FinalizeJob.record(owned, in: recording.folder, store: store), owned)
        XCTAssertEqual(try store.load(folder: recording.folder), owned)
    }
}
