import AVFAudio
import XCTest

final class FinalizerTests: XCTestCase {
    private func exists(_ folder: URL, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    func testTwoTracksProduceThreeFilesButKeepRawUntilAsked() throws {
        let folder = try TestAudio.tempFolder()
        TestAudio.writeTrack(kind: .system, in: folder, seconds: 3, sampleRate: 48_000, frequency: 440)
        TestAudio.writeTrack(kind: .mic, in: folder, seconds: 2, sampleRate: 44_100, frequency: 880)

        let result = try Finalizer.finalize(folder: folder)

        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.mixedFile, "meeting.m4a")
        XCTAssertEqual(result.notes, [])
        XCTAssertEqual(result.failures, [])
        XCTAssertEqual(result.tracks[.system]?.sampleRate, 48_000)
        XCTAssertEqual(result.tracks[.mic]?.sampleRate, 44_100)
        XCTAssertEqual(result.duration, 3, accuracy: 0.05)

        XCTAssertEqual(try TestAudio.duration(of: folder.appendingPathComponent("system.m4a")), 3, accuracy: 0.1)
        XCTAssertEqual(try TestAudio.duration(of: folder.appendingPathComponent("mic.m4a")), 2, accuracy: 0.1)
        XCTAssertEqual(try TestAudio.duration(of: folder.appendingPathComponent("meeting.m4a")), 3, accuracy: 0.1)

        // Raw audio is only removed on request (after session.json records success).
        XCTAssertTrue(exists(folder, "system.caf"))
        XCTAssertEqual(result.rawFiles.count, 2)
        Finalizer.deleteRawFiles(result.rawFiles)
        XCTAssertFalse(exists(folder, "system.caf"))
        XCTAssertFalse(exists(folder, "mic.caf"))
    }

    func testMixedFileStaysWithinFullScale() throws {
        let folder = try TestAudio.tempFolder()
        // Two loud tracks: their sum would clip without the limiter.
        TestAudio.writeTrack(kind: .system, in: folder, seconds: 1, sampleRate: 48_000, frequency: 440, amplitude: 0.9)
        TestAudio.writeTrack(kind: .mic, in: folder, seconds: 1, sampleRate: 48_000, frequency: 440, amplitude: 0.9)
        let output = folder.appendingPathComponent("mix.m4a")
        try Finalizer.mix(inputs: [folder.appendingPathComponent("system.caf"), folder.appendingPathComponent("mic.caf")], output: output)
        let peak = try TestAudio.samples(of: output).map(abs).max() ?? 0
        XCTAssertGreaterThan(peak, 0.75)
        XCTAssertLessThan(peak, 1.0)  // limiter ceiling 0.9 leaves room for AAC overshoot
    }

    func testSingleTrackIsCopiedAsMeetingFile() throws {
        let folder = try TestAudio.tempFolder()
        TestAudio.writeTrack(kind: .system, in: folder, seconds: 1, sampleRate: 48_000, frequency: 440)
        let result = try Finalizer.finalize(folder: folder)
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.mixedFile, "meeting.m4a")
        XCTAssertNil(result.tracks[.mic])
        XCTAssertEqual(try TestAudio.duration(of: folder.appendingPathComponent("meeting.m4a")), 1, accuracy: 0.1)
    }

    func testUnusualSampleRateIsResampledForAAC() throws {
        let folder = try TestAudio.tempFolder()
        TestAudio.writeTrack(kind: .mic, in: folder, seconds: 1, sampleRate: 96_000, frequency: 440)
        let result = try Finalizer.finalize(folder: folder)
        XCTAssertEqual(result.tracks[.mic]?.sampleRate, 48_000)
        XCTAssertEqual(try TestAudio.duration(of: folder.appendingPathComponent("mic.m4a")), 1, accuracy: 0.1)
    }

    func testEmptyFolderThrows() throws {
        let folder = try TestAudio.tempFolder()
        XCTAssertThrowsError(try Finalizer.finalize(folder: folder)) { error in
            guard case FinalizerError.nothingToFinalize = error else {
                return XCTFail("unexpected error \(error)")
            }
        }
    }

    func testPartialFailureIsReportedAndKeepsRawAudio() throws {
        let root = try TestAudio.tempFolder()
        let store = RecordingStore(root: root)
        let folder = try store.makeSessionFolder(title: "Partial", startedAt: Date())
        TestAudio.writeTrack(kind: .system, in: folder, seconds: 1, sampleRate: 48_000, frequency: 440)
        // A microphone file that cannot be read.
        try Data(repeating: 0x42, count: 4_096).write(to: folder.appendingPathComponent("mic.caf"))
        let metadata = SessionMetadata(title: "Partial", startedAt: Date(), captureSource: "test",
                                       microphoneEnabled: true,
                                       tracks: [TrackMetadata(kind: .system), TrackMetadata(kind: .mic)],
                                       appVersion: "test")

        let saved = FinalizeJob.run(StoredSession(folder: folder, metadata: metadata), store: store, recovering: false)

        XCTAssertEqual(saved.status, .failed)
        XCTAssertTrue((saved.saveProblems ?? []).contains { $0.contains("Microphone") }, "\(saved.saveProblems ?? [])")
        XCTAssertTrue(exists(folder, "system.m4a"), "what could be saved is saved")
        XCTAssertTrue(exists(folder, "system.caf"), "raw audio is kept for Retry")
        XCTAssertTrue(exists(folder, "mic.caf"))
        XCTAssertEqual(try store.load(folder: folder).status, .failed)
    }

    func testRecoveryAdoptsOutputsWhenRawFilesAreAlreadyGone() throws {
        let root = try TestAudio.tempFolder()
        let store = RecordingStore(root: root)
        let folder = try store.makeSessionFolder(title: "Interrupted", startedAt: Date())
        TestAudio.writeTrack(kind: .system, in: folder, seconds: 2, sampleRate: 48_000, frequency: 440)
        TestAudio.writeTrack(kind: .mic, in: folder, seconds: 2, sampleRate: 48_000, frequency: 660)
        let first = try Finalizer.finalize(folder: folder)
        Finalizer.deleteRawFiles(first.rawFiles)

        // The app died after deleting the raw files but before session.json said "ready".
        var metadata = SessionMetadata(title: "Interrupted", startedAt: Date(), captureSource: "test",
                                       microphoneEnabled: true,
                                       tracks: [TrackMetadata(kind: .system), TrackMetadata(kind: .mic)],
                                       appVersion: "test")
        metadata.status = .finalizing
        try store.save(metadata, in: folder)
        let mixedBefore = try Data(contentsOf: folder.appendingPathComponent("meeting.m4a"))

        let recovered = FinalizeJob.run(StoredSession(folder: folder, metadata: metadata), store: store, recovering: true)

        XCTAssertEqual(recovered.status, .recovered)
        XCTAssertEqual(recovered.mixedFile, "meeting.m4a")
        XCTAssertEqual(recovered.track(.system)?.finalFile, "system.m4a")
        XCTAssertEqual(recovered.track(.mic)?.finalFile, "mic.m4a")
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("meeting.m4a")), mixedBefore, "the existing mix is kept")
    }

    func testRecoveryJobMarksSessionRecoveredAndRemovesRawAfterSaving() throws {
        let root = try TestAudio.tempFolder()
        let store = RecordingStore(root: root)
        let started = Date()
        let folder = try store.makeSessionFolder(title: "Crashed", startedAt: started)
        let metadata = SessionMetadata(title: "Crashed", startedAt: started, captureSource: "All Mac audio",
                                       microphoneEnabled: true,
                                       tracks: [TrackMetadata(kind: .system), TrackMetadata(kind: .mic)],
                                       appVersion: "test")
        try store.save(metadata, in: folder)

        // Unclosed writers = what a crash leaves on disk.
        let (systemWriter, _) = TestAudio.writeTrack(kind: .system, in: folder, seconds: 2, sampleRate: 48_000, frequency: 440, close: false)
        let (micWriter, _) = TestAudio.writeTrack(kind: .mic, in: folder, seconds: 2, sampleRate: 48_000, frequency: 660, close: false)
        let snapshot = try TestAudio.tempFolder("snapshot")
        for name in ["system.caf", "mic.caf", RecordingStore.metadataFileName] {
            try FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: snapshot.appendingPathComponent(name))
        }
        systemWriter.close()
        micWriter.close()

        let recovered = FinalizeJob.run(StoredSession(folder: snapshot, metadata: metadata), store: store, recovering: true)

        XCTAssertEqual(recovered.status, .recovered)
        XCTAssertEqual(recovered.mixedFile, "meeting.m4a")
        XCTAssertGreaterThan(recovered.duration ?? 0, 1.0)
        XCTAssertNotNil(recovered.track(.system)?.finalFile)
        XCTAssertEqual(try store.load(folder: snapshot).status, .recovered)
        XCTAssertFalse(exists(snapshot, "system.caf"))
        XCTAssertFalse(exists(snapshot, "mic.caf"))
    }

    func testLeftoverRawFilesOfCompletedRecordingsAreRemoved() throws {
        let folder = try TestAudio.tempFolder()
        TestAudio.writeTrack(kind: .system, in: folder, seconds: 1, sampleRate: 48_000, frequency: 440)
        _ = try Finalizer.finalize(folder: folder)
        var metadata = SessionMetadata(title: "Done", startedAt: Date(), captureSource: "test",
                                       microphoneEnabled: false, tracks: [TrackMetadata(kind: .system)], appVersion: "test")
        metadata.status = .ready
        FinalizeJob.removeLeftoverRawFiles(StoredSession(folder: folder, metadata: metadata))
        XCTAssertFalse(exists(folder, "system.caf"))
        XCTAssertTrue(exists(folder, "system.m4a"))
    }

    func testFolderLockIsExclusive() throws {
        let folder = try TestAudio.tempFolder()
        let first = try XCTUnwrap(FolderLock(folder: folder))
        XCTAssertNil(FolderLock(folder: folder), "a second lock on the same folder must fail")
        first.release()
        XCTAssertNotNil(FolderLock(folder: folder), "released locks can be taken again")
    }
}
