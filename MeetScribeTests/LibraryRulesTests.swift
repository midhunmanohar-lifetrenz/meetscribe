import XCTest

/// The panel's rules for recordings: transcript state, lists, search, and what
/// "transcribe" means for a recording in each state.
final class LibraryRulesTests: XCTestCase {
    private func metadata(
        title: String = "Weekly sync",
        status: SessionStatus = .ready,
        transcript: TranscriptStatus? = nil,
        minutesAgo: Double = 0,
        participants: [String]? = nil
    ) -> SessionMetadata {
        var metadata = SessionMetadata(
            title: title,
            startedAt: Date(timeIntervalSince1970: 1_800_000_000 - minutesAgo * 60),
            captureSource: "All Mac audio",
            microphoneEnabled: true,
            tracks: [],
            appVersion: "test",
            participants: participants
        )
        metadata.status = status
        if let transcript {
            metadata.transcript = TranscriptInfo(status: transcript, language: "en_IN", error: transcript == .failed ? "boom" : nil)
        }
        return metadata
    }

    private func stored(_ metadata: SessionMetadata) -> StoredSession {
        StoredSession(folder: URL(fileURLWithPath: "/tmp/\(metadata.id.uuidString)"), metadata: metadata)
    }

    func testParseNames() {
        XCTAssertEqual(LibraryRules.parseNames("Vandha, Arun;vandha\n  Priya  ,,"), ["Vandha", "Arun", "Priya"])
        XCTAssertEqual(LibraryRules.parseNames("   "), [])
    }

    func testTranscriptStateFollowsProgressQueueAndFiles() {
        func state(_ m: SessionMetadata, file: Bool = false, progress: TranscribeJob.Progress? = nil, queued: Bool = false, available: Bool = true) -> TranscriptState {
            LibraryRules.transcriptState(metadata: m, hasTranscriptFile: file, progress: progress, queued: queued, transcriptionAvailable: available)
        }
        XCTAssertEqual(state(metadata()), .none)
        XCTAssertEqual(state(metadata(transcript: .ready), file: true), .ready)
        XCTAssertEqual(state(metadata(transcript: .ready), file: false), .none, "files deleted by hand")
        XCTAssertEqual(state(metadata(transcript: .failed)), .failed("boom"))
        XCTAssertEqual(state(metadata(transcript: .failed), file: true), .failed("boom"), "the row shows the kept transcript")
        XCTAssertEqual(state(metadata(), progress: .downloading(0.25)), .downloading(0.25))
        XCTAssertEqual(state(metadata(transcript: .ready), file: true, progress: .transcribing(0.5)), .running(0.5))
        XCTAssertEqual(state(metadata(), queued: true), .queued)
        // Interrupted by a quit: resumed at launch, or shown as it was without Speech.
        XCTAssertEqual(state(metadata(transcript: .running)), .queued)
        XCTAssertEqual(state(metadata(transcript: .running), file: true, available: false), .ready)
        XCTAssertEqual(state(metadata(transcript: .pending), available: false), .none)
        XCTAssertTrue(TranscriptState.queued.isWorking)
        XCTAssertFalse(TranscriptState.failed(nil).isWorking)
    }

    func testRecentKeepsOlderFailedSaves() {
        var all = (0..<9).map { stored(metadata(title: "M\($0)", minutesAgo: Double($0))) }
        all[8].metadata.status = .failed
        let recent = LibraryRules.recent(all)
        XCTAssertEqual(recent.map(\.metadata.title), ["M0", "M1", "M2", "M3", "M4", "M5", "M8"])
        XCTAssertEqual(LibraryRules.recent(Array(all.prefix(3))).count, 3)
    }

    func testSearchByTitleNameAndDate() {
        let all = [
            stored(metadata(title: "Lab release sync", participants: ["Vandha"])),
            stored(metadata(title: "Salary review", minutesAgo: 60 * 24 * 40)),
        ]
        XCTAssertEqual(LibraryRules.search(all, query: "release").map(\.metadata.title), ["Lab release sync"])
        XCTAssertEqual(LibraryRules.search(all, query: "vandha").map(\.metadata.title), ["Lab release sync"])
        XCTAssertEqual(LibraryRules.search(all, query: "  ").count, 2)
        let isoDate = DateFormatter()
        isoDate.locale = Locale(identifier: "en_US_POSIX")
        isoDate.dateFormat = "yyyy-MM-dd"
        let day = isoDate.string(from: all[1].metadata.startedAt)
        XCTAssertEqual(LibraryRules.search(all, query: day).map(\.metadata.title), ["Salary review"])
        XCTAssertTrue(LibraryRules.search(all, query: "nothing like this").isEmpty)
    }

    func testResolveTranscribeReference() {
        let newest = stored(metadata(title: "Standup", status: .recording))
        let sync = stored(metadata(title: "Weekly sync", minutesAgo: 10))
        let syncReview = stored(metadata(title: "Weekly sync review", minutesAgo: 5))
        let all = [newest, syncReview, sync]
        // "latest" is the newest recording whatever its state (it is queued once saved).
        XCTAssertEqual(LibraryRules.resolve(nil, in: all)?.id, newest.id)
        XCTAssertEqual(LibraryRules.resolve("latest", in: all)?.id, newest.id)
        XCTAssertEqual(LibraryRules.resolve(sync.id.uuidString, in: all)?.id, sync.id)
        XCTAssertEqual(LibraryRules.resolve("weekly SYNC", in: all)?.id, sync.id, "an exact title wins")
        XCTAssertEqual(LibraryRules.resolve("weekly", in: all)?.id, syncReview.id, "else the newest containing it")
        XCTAssertNil(LibraryRules.resolve("retro", in: all))
        XCTAssertNil(LibraryRules.resolve(UUID().uuidString, in: all))
    }

    func testTranscribeDecision() {
        func decide(_ m: SessionMetadata, file: Bool = false, saving: Bool = false, queued: Bool = false, force: Bool = false) -> LibraryRules.TranscribeDecision {
            LibraryRules.transcribeDecision(metadata: m, hasTranscriptFile: file, isRecordingOrSaving: saving, isQueuedOrRunning: queued, force: force)
        }
        XCTAssertEqual(decide(metadata()), .transcribe)
        XCTAssertEqual(decide(metadata(), saving: true), .afterSave)
        XCTAssertEqual(decide(metadata(status: .finalizing)), .afterSave)
        XCTAssertEqual(decide(metadata(), queued: true), .alreadyQueued)
        XCTAssertEqual(decide(metadata(transcript: .ready), file: true), .alreadyTranscribed)
        XCTAssertEqual(decide(metadata(transcript: .ready), file: true, force: true), .transcribe)
        XCTAssertEqual(decide(metadata(transcript: .failed)), .transcribe)
        XCTAssertEqual(decide(metadata(status: .empty)), .nothingToTranscribe)
        XCTAssertEqual(decide(metadata(status: .failed)), .transcribe, "a part-saved recording can be transcribed")
    }
}
