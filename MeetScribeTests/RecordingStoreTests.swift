import XCTest

final class RecordingStoreTests: XCTestCase {
    func testSanitizeRemovesUnsafeCharacters() {
        XCTAssertEqual(RecordingStore.sanitize("Q4: plan / review?"), "Q4 plan review")
        XCTAssertEqual(RecordingStore.sanitize("  \n "), "Meeting")
        XCTAssertEqual(RecordingStore.sanitize("...hidden"), "hidden")
        XCTAssertEqual(RecordingStore.sanitize(String(repeating: "a", count: 100)).count, 60)
    }

    func testFolderNameHasSortableTimestamp() {
        var components = DateComponents()
        components.year = 2026; components.month = 12; components.day = 2
        components.hour = 14; components.minute = 5; components.second = 9
        let date = Calendar.current.date(from: components)!
        XCTAssertEqual(RecordingStore.folderName(title: "Standup", startedAt: date), "2026-12-02 14-05-09 Standup")
    }

    func testFoldersAreUnique() throws {
        let store = RecordingStore(root: try TestAudio.tempFolder())
        let date = Date()
        let first = try store.makeSessionFolder(title: "Sync", startedAt: date)
        let second = try store.makeSessionFolder(title: "Sync", startedAt: date)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(second.lastPathComponent.hasSuffix("(2)"))
    }

    func testSaveLoadAndListing() throws {
        let store = RecordingStore(root: try TestAudio.tempFolder())
        // session.json stores ISO 8601 dates to the second.
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let older = now.addingTimeInterval(-3_600)
        let newer = now

        var a = SessionMetadata(title: "Older", startedAt: older, captureSource: "All Mac audio",
                                microphoneEnabled: true, tracks: [TrackMetadata(kind: .system)], appVersion: "test")
        a.status = .ready
        let b = SessionMetadata(title: "Newer", startedAt: newer, captureSource: "All Mac audio",
                                microphoneEnabled: false, tracks: [TrackMetadata(kind: .system)], appVersion: "test")

        let folderA = try store.makeSessionFolder(title: a.title, startedAt: older)
        let folderB = try store.makeSessionFolder(title: b.title, startedAt: newer)
        try store.save(a, in: folderA)
        try store.save(b, in: folderB)

        // A folder with broken JSON is skipped, not fatal.
        let broken = try store.makeSessionFolder(title: "Broken", startedAt: newer)
        try Data("{".utf8).write(to: broken.appendingPathComponent(RecordingStore.metadataFileName))

        let all = store.allSessions()
        XCTAssertEqual(all.map(\.metadata.title), ["Newer", "Older"])
        XCTAssertEqual(try store.load(folder: folderA), a)
        XCTAssertEqual(store.incompleteSessions().map(\.metadata.title), ["Newer"])
    }
}
