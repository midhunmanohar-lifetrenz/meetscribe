import XCTest

private struct FakeSeparator: SpeakerSeparating {
    var result: [SpeakerSpan] = []
    var failure: (any Error)?
    func spans(for audioFile: URL) async throws -> [SpeakerSpan] {
        if let failure { throw failure }
        return result
    }
}

private func words(_ text: String, from start: Double) -> [RawWord] {
    text.split(separator: " ").enumerated().map {
        RawWord(text: String($0.element), start: start + Double($0.offset) * 0.5, end: start + Double($0.offset) * 0.5 + 0.4)
    }
}

final class SpeakerLabelingTests: XCTestCase {
    private let two = [SpeakerSpan(start: 0, end: 5, speaker: 1), SpeakerSpan(start: 5, end: 10, speaker: 2)]

    func testSegmentGetsTheVoiceThatSpeaksMost() {
        let out = SpeakerLabeling.label([RawSegment(start: 0.5, end: 4, text: "Hello there")], spans: two)
        XCTAssertEqual(out.map(\.speaker), ["Speaker 1"])
    }

    func testOneVoiceLeavesSegmentsUnlabelled() {
        let spans = [SpeakerSpan(start: 0, end: 10, speaker: 1)]
        let out = SpeakerLabeling.label([RawSegment(start: 1, end: 2, text: "Hi")], spans: spans)
        XCTAssertNil(out[0].speaker)
    }

    func testSegmentIsSplitWhereTheVoiceChanges() {
        let w = words("one two three four five six seven eight", from: 2)   // 2.0 … 5.9
        let seg = RawSegment(start: 2, end: 6, text: "one two three four five six seven eight", words: w)
        let out = SpeakerLabeling.label([seg], spans: two)
        XCTAssertEqual(out.map(\.speaker), ["Speaker 1", "Speaker 2"])
        XCTAssertEqual(out[0].text, "one two three four five six")
        XCTAssertEqual(out[1].text, "seven eight")
    }

    func testShortBlipInsideOneVoiceIsAbsorbed() {
        let spans = [SpeakerSpan(start: 0, end: 2, speaker: 1), SpeakerSpan(start: 2, end: 2.6, speaker: 2), SpeakerSpan(start: 2.6, end: 8, speaker: 1),
                     SpeakerSpan(start: 8, end: 12, speaker: 2)]
        let w = words("a b c d e f g h", from: 0)   // blip words around 2.0–2.5
        let out = SpeakerLabeling.label([RawSegment(start: 0, end: 4, text: "a b c d e f g h", words: w)], spans: spans)
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].speaker, "Speaker 1")
    }

    func testBuilderKeepsVoicesInSeparateTurns() {
        let a = RawSegment(start: 0, end: 1, text: "Hello", speaker: "Speaker 1")
        let b = RawSegment(start: 1.2, end: 2, text: "Hi", speaker: "Speaker 2")
        let result = ConversationBuilder.build(me: [], others: [a, b], myName: "Me", othersName: "Others")
        XCTAssertEqual(result.turns.map(\.speaker), ["Speaker 1", "Speaker 2"])
    }

    func testUnlabelledSegmentsKeepTheOthersName() {
        let a = RawSegment(start: 0, end: 1, text: "Hello")
        let result = ConversationBuilder.build(me: [], others: [a], myName: "Me", othersName: "Vandha")
        XCTAssertEqual(result.turns.map(\.speaker), ["Vandha"])
    }

    // MARK: Job

    private func session() throws -> (RecordingStore, StoredSession) {
        let store = RecordingStore(root: try TestAudio.tempFolder())
        let started = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let folder = try store.makeSessionFolder(title: "Sync", startedAt: started)
        var metadata = SessionMetadata(title: "Sync", startedAt: started, captureSource: "All Mac audio", microphoneEnabled: false,
                                       tracks: [TrackMetadata(kind: .system)], appVersion: "test")
        metadata.status = .ready
        metadata.duration = 20
        try store.save(metadata, in: folder)
        try Data([0]).write(to: folder.appendingPathComponent("system.m4a"))
        return (store, StoredSession(folder: folder, metadata: metadata))
    }

    private struct Canned: TrackTranscriber {
        let engineName = "Fake"
        func prepare(language: String, progress: @escaping @Sendable (Double) -> Void) async throws {}
        func transcribe(file: URL, language: String, hints: [String], progress: @escaping @Sendable (Double) -> Void) async throws -> [RawSegment] {
            [RawSegment(start: 1, end: 3, text: "First point."), RawSegment(start: 6, end: 8, text: "Second point.")]
        }
    }

    func testJobLabelsSpeakersWhenEnabled() async throws {
        let (store, s) = try session()
        var options = TranscribeJob.Options(language: "en_IN", myName: "Me", hintWords: [])
        options.separateSpeakers = true
        _ = await TranscribeJob.run(s, store: store, transcriber: Canned(), options: options, separator: FakeSeparator(result: two)) { _ in }
        let md = try String(contentsOf: s.folder.appendingPathComponent("transcript.md"), encoding: .utf8)
        XCTAssertTrue(md.contains("Speaker 1:** First point."), md)
        XCTAssertTrue(md.contains("Speaker 2:** Second point."), md)
        XCTAssertTrue(md.contains("Speakers: Me (me), Speaker 1, Speaker 2"), md)
    }

    func testJobIgnoresSeparatorWhenOff() async throws {
        let (store, s) = try session()
        let options = TranscribeJob.Options(language: "en_IN", myName: "Me", hintWords: [])
        _ = await TranscribeJob.run(s, store: store, transcriber: Canned(), options: options, separator: FakeSeparator(result: two)) { _ in }
        let md = try String(contentsOf: s.folder.appendingPathComponent("transcript.md"), encoding: .utf8)
        XCTAssertFalse(md.contains("Speaker 1"), md)
    }

    func testSeparatorFailureKeepsTranscriptWithNote() async throws {
        let (store, s) = try session()
        var options = TranscribeJob.Options(language: "en_IN", myName: "Me", hintWords: [])
        options.separateSpeakers = true
        struct Boom: LocalizedError { var errorDescription: String? { "boom" } }
        let updated = await TranscribeJob.run(s, store: store, transcriber: Canned(), options: options, separator: FakeSeparator(failure: Boom())) { _ in }
        XCTAssertEqual(updated.transcript?.status, .ready)
        let md = try String(contentsOf: s.folder.appendingPathComponent("transcript.md"), encoding: .utf8)
        XCTAssertTrue(md.contains("Speakers could not be told apart (boom)"), md)
        XCTAssertTrue(md.contains("Others:** First point.") || md.contains("Others:**"), md)
    }
}

final class SpeakerLabelingNearestTests: XCTestCase {
    func testPhraseWithNoSpeechAroundItJoinsTheNearestVoice() {
        let spans = [SpeakerSpan(start: 0, end: 5, speaker: 1), SpeakerSpan(start: 20, end: 25, speaker: 2)]
        let out = SpeakerLabeling.label([RawSegment(start: 6.5, end: 7.5, text: "Okay")], spans: spans)
        XCTAssertEqual(out.first?.speaker, "Speaker 1")
    }

    func testPhraseFarFromAnySpeechStaysUnlabelled() {
        let spans = [SpeakerSpan(start: 0, end: 5, speaker: 1), SpeakerSpan(start: 40, end: 45, speaker: 2)]
        let out = SpeakerLabeling.label([RawSegment(start: 20, end: 21, text: "Hello")], spans: spans)
        XCTAssertNil(out.first?.speaker)
    }
}
