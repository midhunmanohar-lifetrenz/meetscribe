import XCTest

/// A transcriber that returns canned segments (no Speech framework, no audio decoding).
private struct FakeTranscriber: TrackTranscriber {
    var bySuffix: [String: [RawSegment]] = [:]
    var failure: (any Error)?
    let engineName = "Fake"

    func prepare(language: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        progress(1)
    }

    func transcribe(file: URL, language: String, hints: [String], progress: @escaping @Sendable (Double) -> Void) async throws -> [RawSegment] {
        if let failure { throw failure }
        progress(1)
        return bySuffix.first { file.lastPathComponent.hasPrefix($0.key) }?.value ?? []
    }
}

final class TranscriptTests: XCTestCase {
    private func makeSession(participants: [String]? = nil, tracks: [String] = ["system.m4a", "mic.m4a"]) throws -> (RecordingStore, StoredSession) {
        let store = RecordingStore(root: try TestAudio.tempFolder())
        let started = Date(timeIntervalSince1970: (Date().timeIntervalSince1970).rounded(.down))
        let folder = try store.makeSessionFolder(title: "Lab sync", startedAt: started)
        var metadata = SessionMetadata(title: "Lab sync", startedAt: started, captureSource: "All Mac audio",
                                       microphoneEnabled: true,
                                       tracks: [TrackMetadata(kind: .system), TrackMetadata(kind: .mic)],
                                       appVersion: "test", participants: participants)
        metadata.status = .ready
        metadata.duration = 30
        try store.save(metadata, in: folder)
        for name in tracks {
            try Data([0]).write(to: folder.appendingPathComponent(name))
        }
        return (store, StoredSession(folder: folder, metadata: metadata))
    }

    private let options = TranscribeJob.Options(language: "en_IN", myName: "Midhun", hintWords: ["Vandha"])

    func testJobWritesConversationFilesAndRecordsSuccess() async throws {
        let (store, session) = try makeSession(participants: ["Vandha"])
        let fake = FakeTranscriber(bySuffix: [
            "mic": [RawSegment(start: 0, end: 2, text: "Hi Vanda, shall we start?")],
            "system": [RawSegment(start: 3, end: 5, text: "Yes, QA is ready.")],
        ])

        let updated = await TranscribeJob.run(session, store: store, transcriber: fake, options: options) { _ in }

        XCTAssertEqual(updated.transcript?.status, .ready)
        XCTAssertEqual(updated.transcript?.turns, 2)
        XCTAssertEqual(try store.load(folder: session.folder).transcript?.status, .ready)

        let markdown = try String(contentsOf: session.folder.appendingPathComponent("transcript.md"), encoding: .utf8)
        XCTAssertTrue(markdown.contains("**[00:00] Midhun:** Hi Vandha, shall we start?"), markdown)
        XCTAssertTrue(markdown.contains("**[00:03] Vandha:** Yes, QA is ready."), markdown)

        let reloaded = try XCTUnwrap(StoredSession(folder: session.folder, metadata: store.load(folder: session.folder)).transcriptJSONURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(TranscriptDocument.self, from: Data(contentsOf: reloaded))
        XCTAssertEqual(document.othersName, "Vandha")
        XCTAssertEqual(document.correctedNames, 1)
    }

    func testSeveralParticipantsAreLabelledOthers() async throws {
        let (store, session) = try makeSession(participants: ["Vandha", "Arun"])
        let fake = FakeTranscriber(bySuffix: ["system": [RawSegment(start: 0, end: 1, text: "Hello.")]])
        _ = await TranscribeJob.run(session, store: store, transcriber: fake, options: options) { _ in }
        let markdown = try String(contentsOf: session.folder.appendingPathComponent("transcript.md"), encoding: .utf8)
        XCTAssertTrue(markdown.contains("**[00:00] Others:** Hello."))
        XCTAssertTrue(markdown.contains("Others: Vandha, Arun"))
    }

    func testFailureIsRecorded() async throws {
        let (store, session) = try makeSession()
        let fake = FakeTranscriber(failure: TranscriptionError.unsupportedLanguage("xx_XX"))
        let updated = await TranscribeJob.run(session, store: store, transcriber: fake, options: options) { _ in }
        XCTAssertEqual(updated.transcript?.status, .failed)
        XCTAssertNotNil(updated.transcript?.error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.folder.appendingPathComponent("transcript.md").path))
    }

    func testNoAudioFilesFails() async throws {
        let (store, session) = try makeSession(tracks: [])
        let updated = await TranscribeJob.run(session, store: store, transcriber: FakeTranscriber(), options: options) { _ in }
        XCTAssertEqual(updated.transcript?.status, .failed)
    }

    func testJobKeepsOtherMetadataChanges() async throws {
        let (store, session) = try makeSession()
        // Shared with Claude after the job read its copy: must survive the job's save.
        try store.update(folder: session.folder) { $0.sharedWithClaude = true }
        _ = await TranscribeJob.run(session, store: store, transcriber: FakeTranscriber(), options: options) { _ in }
        XCTAssertEqual(try store.load(folder: session.folder).sharedWithClaude, true)
    }

    func testMarkdownFormatting() {
        let document = TranscriptDocument(
            meetingID: UUID(), title: "Weekly sync", startedAt: Date(), duration: 4_000,
            language: "en_IN", engine: "Apple Speech", myName: "Midhun", othersName: "Others",
            participants: [], turns: [
                TranscriptTurn(role: .me, speaker: "Midhun", start: 3_725, end: 3_730, text: "Late point."),
            ],
            segments: [], removedEchoLines: 2, correctedNames: 0, createdAt: Date()
        )
        let markdown = TranscriptFormatter.markdown(document)
        XCTAssertTrue(markdown.hasPrefix("# Weekly sync\n"))
        XCTAssertTrue(markdown.contains("English (India)"))
        XCTAssertTrue(markdown.contains("**[1:02:05] Midhun:** Late point."))
        XCTAssertTrue(markdown.contains("2 microphone lines"))
        XCTAssertEqual(TranscriptFormatter.timestamp(65, long: false), "01:05")
        XCTAssertEqual(TranscriptFormatter.languageName("mul_IN"), "Mixed Indian languages")
    }

    func testEmptyTranscriptSaysSo() {
        let document = TranscriptDocument(
            meetingID: UUID(), title: "Quiet", startedAt: Date(), duration: 10, language: "en_US",
            engine: "Apple Speech", myName: "Me", othersName: "Others", participants: [], turns: [],
            segments: [], removedEchoLines: 0, correctedNames: 0, createdAt: Date()
        )
        XCTAssertTrue(TranscriptFormatter.markdown(document).contains("No speech was recognised"))
    }

    func testOldSessionFilesStillLoad() throws {
        // A Phase 1 session.json has none of the Phase 2 keys.
        let json = """
        {"appVersion":"0.1.0","captureSource":"All Mac audio","id":"B4F92A08-DDD3-4F76-BDED-6E105D55F5BE",
         "microphoneEnabled":true,"schemaVersion":1,"startedAt":"2026-12-02T07:31:07Z","status":"ready",
         "tappedBundleIDs":[],"title":"Old","tracks":[],"warnings":[]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let metadata = try decoder.decode(SessionMetadata.self, from: Data(json.utf8))
        XCTAssertNil(metadata.transcript)
        XCTAssertFalse(metadata.isSharedWithClaude)
        XCTAssertNil(metadata.participants)
    }

    func testTranscribeURLCommand() {
        XCTAssertEqual(URLCommand(url: URL(string: "meetscribe://transcribe")!), .transcribe(reference: nil, language: nil, force: false, speakers: nil))
        XCTAssertEqual(URLCommand(url: URL(string: "meetscribe://transcribe?id=latest")!), .transcribe(reference: "latest", language: nil, force: false, speakers: nil))
        XCTAssertEqual(
            URLCommand(url: URL(string: "meetscribe://transcribe?id=Weekly%20sync&language=en_US&force=1")!),
            .transcribe(reference: "Weekly sync", language: "en_US", force: true, speakers: nil)
        )
        XCTAssertEqual(URLCommand(url: URL(string: "meetscribe://transcribe?speakers=1")!), .transcribe(reference: nil, language: nil, force: false, speakers: true))
        XCTAssertEqual(URLCommand(url: URL(string: "meetscribe://transcribe?speakers=0")!), .transcribe(reference: nil, language: nil, force: false, speakers: false))
        XCTAssertEqual(URLCommand(url: URL(string: "meetscribe://transcribe?force=no&language=%20")!), .transcribe(reference: nil, language: nil, force: false, speakers: nil))
    }

    func testFailedRerunKeepsPreviousTranscriptAndLanguage() async throws {
        let (store, session) = try makeSession()
        let good = FakeTranscriber(bySuffix: ["system": [RawSegment(start: 0, end: 1, text: "First run.")]])
        _ = await TranscribeJob.run(session, store: store, transcriber: good, options: options) { _ in }

        var hindi = options
        hindi.language = "hi_IN"
        let failing = FakeTranscriber(failure: TranscriptionError.unsupportedLanguage("hi_IN"))
        let updated = await TranscribeJob.run(session, store: store, transcriber: failing, options: hindi) { _ in }

        XCTAssertEqual(updated.transcript?.status, .failed)
        XCTAssertEqual(updated.transcript?.language, "en_IN", "the transcript on disk is still English")
        XCTAssertEqual(updated.transcript?.requestedLanguage, "hi_IN")
        let stored = StoredSession(folder: session.folder, metadata: updated)
        XCTAssertNotNil(stored.transcriptMarkdownURL, "the previous transcript stays readable")
        XCTAssertTrue(try String(contentsOf: XCTUnwrap(stored.transcriptMarkdownURL), encoding: .utf8).contains("First run."))
    }

    func testRerunThatLosesATrackKeepsTheCompleteTranscript() async throws {
        let (store, session) = try makeSession()
        let both = FakeTranscriber(bySuffix: [
            "mic": [RawSegment(start: 0, end: 2, text: "My own line.")],
            "system": [RawSegment(start: 3, end: 5, text: "Their line.")],
        ])
        _ = await TranscribeJob.run(session, store: store, transcriber: both, options: options) { _ in }

        struct MicFails: TrackTranscriber {
            let engineName = "Fake"
            func prepare(language: String, progress: @escaping @Sendable (Double) -> Void) async throws {}
            func transcribe(file: URL, language: String, hints: [String], progress: @escaping @Sendable (Double) -> Void) async throws -> [RawSegment] {
                if file.lastPathComponent.hasPrefix("mic") { throw TranscriptionError.noAudio }
                return [RawSegment(start: 3, end: 5, text: "Their line.")]
            }
        }
        let updated = await TranscribeJob.run(session, store: store, transcriber: MicFails(), options: options) { _ in }
        XCTAssertEqual(updated.transcript?.status, .failed)
        XCTAssertTrue(updated.transcript?.error?.contains("previous transcript was kept") ?? false)
        let markdown = try String(contentsOf: session.folder.appendingPathComponent("transcript.md"), encoding: .utf8)
        XCTAssertTrue(markdown.contains("My own line."), "the complete transcript stays")
    }

    func testJobKeepsChangesMadeWhileItRuns() async throws {
        let (store, session) = try makeSession()
        struct Sharing: TrackTranscriber {
            let store: RecordingStore
            let folder: URL
            let engineName = "Fake"
            func prepare(language: String, progress: @escaping @Sendable (Double) -> Void) async throws {}
            func transcribe(file: URL, language: String, hints: [String], progress: @escaping @Sendable (Double) -> Void) async throws -> [RawSegment] {
                // "Send to Claude" and a name change while the job is running.
                try store.update(folder: folder) {
                    $0.sharedWithClaude = true
                    $0.participants = ["Vandha"]
                }
                return [RawSegment(start: 0, end: 1, text: "Hello.")]
            }
        }
        _ = await TranscribeJob.run(session, store: store, transcriber: Sharing(store: store, folder: session.folder), options: options) { _ in }
        let saved = try store.load(folder: session.folder)
        XCTAssertEqual(saved.sharedWithClaude, true)
        XCTAssertEqual(saved.participants, ["Vandha"])
        XCTAssertEqual(saved.transcript?.status, .ready)
    }

    func testOneUnreadableTrackStillGivesATranscript() async throws {
        struct HalfBroken: TrackTranscriber {
            let engineName = "Fake"
            func prepare(language: String, progress: @escaping @Sendable (Double) -> Void) async throws {}
            func transcribe(file: URL, language: String, hints: [String], progress: @escaping @Sendable (Double) -> Void) async throws -> [RawSegment] {
                if file.lastPathComponent.hasPrefix("mic") { throw TranscriptionError.noAudio }
                return [RawSegment(start: 0, end: 1, text: "Meeting audio works.")]
            }
        }
        let (store, session) = try makeSession()
        let updated = await TranscribeJob.run(session, store: store, transcriber: HalfBroken(), options: options) { _ in }
        XCTAssertEqual(updated.transcript?.status, .ready)
        XCTAssertNotNil(updated.transcript?.note)
        let markdown = try String(contentsOf: session.folder.appendingPathComponent("transcript.md"), encoding: .utf8)
        XCTAssertTrue(markdown.contains("Meeting audio works."))
        XCTAssertTrue(markdown.contains("Microphone could not be transcribed"), markdown)
    }

    func testProgressReportsDownloadThenTranscription() async throws {
        struct Downloading: TrackTranscriber {
            let engineName = "Fake"
            func prepare(language: String, progress: @escaping @Sendable (Double) -> Void) async throws {
                progress(0.5)
                progress(1)
            }
            func transcribe(file: URL, language: String, hints: [String], progress: @escaping @Sendable (Double) -> Void) async throws -> [RawSegment] {
                progress(1)
                return []
            }
        }
        final class Recorder: @unchecked Sendable {
            let lock = NSLock()
            var events: [TranscribeJob.Progress] = []
            func add(_ event: TranscribeJob.Progress) { lock.lock(); events.append(event); lock.unlock() }
        }
        let (store, session) = try makeSession()
        let recorder = Recorder()
        _ = await TranscribeJob.run(session, store: store, transcriber: Downloading(), options: options) { recorder.add($0) }
        XCTAssertEqual(recorder.events.first, .downloading(0.5))
        XCTAssertTrue(recorder.events.contains(.transcribing(0.5)), "\(recorder.events)")
        XCTAssertEqual(recorder.events.last, .transcribing(1))
    }

    func testMeetingNameHelpsTheRecogniser() {
        XCTAssertEqual(TranscribeJob.titleHints("Site Config KFC", known: ["Midhun"]), ["Site Config KFC", "Site", "Config", "KFC"])
        XCTAssertEqual(TranscribeJob.titleHints("QA and HR sync with Vandha", known: ["Vandha"]),
                       ["QA and HR sync with Vandha", "QA", "HR", "sync"])
        XCTAssertEqual(TranscribeJob.titleHints("Meeting", known: []), [], "untitled")
        XCTAssertEqual(TranscribeJob.titleHints("  ", known: []), [])
    }
}
