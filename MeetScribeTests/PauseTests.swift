import AVFAudio
import XCTest

final class PauseTimelineTests: XCTestCase {
    func testNoPausesKeepsTimeAsIs() {
        let timeline = PauseTimeline()
        XCTAssertFalse(timeline.isPaused)
        XCTAssertEqual(timeline.recordedTime(12.5), 12.5)
        XCTAssertEqual(timeline.recordedTime(-0.2), -0.2)
        XCTAssertEqual(timeline.recordedLength(at: 30), 30)
    }

    func testAudioDuringAPauseIsNotKeptAndLaterAudioMovesEarlier() {
        var timeline = PauseTimeline()
        XCTAssertTrue(timeline.pause(at: 10))
        XCTAssertTrue(timeline.isPaused)
        XCTAssertEqual(timeline.recordedTime(9.99), 9.99)
        XCTAssertNil(timeline.recordedTime(10))
        XCTAssertNil(timeline.recordedTime(500), "still paused: nothing after the pause is kept")
        XCTAssertEqual(timeline.recordedLength(at: 25), 10, "the clock stands still while paused")

        XCTAssertTrue(timeline.resume(at: 25))
        XCTAssertFalse(timeline.isPaused)
        XCTAssertNil(timeline.recordedTime(24.9))
        XCTAssertEqual(timeline.recordedTime(25)!, 10, accuracy: 1e-9)
        XCTAssertEqual(timeline.recordedTime(40)!, 25, accuracy: 1e-9)
        XCTAssertEqual(timeline.recordedLength(at: 40), 25, accuracy: 1e-9)
    }

    func testSeveralPauses() {
        var timeline = PauseTimeline()
        timeline.pause(at: 60)
        timeline.resume(at: 90)     // 30 s
        timeline.pause(at: 120)
        timeline.resume(at: 300)    // 180 s
        XCTAssertEqual(timeline.pausedSeconds(until: 1_000), 210, accuracy: 1e-9)
        XCTAssertEqual(timeline.recordedTime(100)!, 70, accuracy: 1e-9)
        XCTAssertNil(timeline.recordedTime(200))
        XCTAssertEqual(timeline.recordedTime(301)!, 91, accuracy: 1e-9)
        XCTAssertEqual(timeline.recordedLength(at: 150), 90, accuracy: 1e-9, "60 s + 30 s recorded; 30 s + 30 s paused so far")
        XCTAssertEqual(timeline.pauses, [PauseInterval(start: 60, end: 90), PauseInterval(start: 120, end: 300)])
    }

    func testPauseAndResumeAreIgnoredTwice() {
        var timeline = PauseTimeline()
        XCTAssertFalse(timeline.resume(at: 5), "not paused")
        XCTAssertTrue(timeline.pause(at: 5))
        XCTAssertFalse(timeline.pause(at: 6), "already paused")
        XCTAssertTrue(timeline.resume(at: 4), "a clock that went back never makes a negative pause")
        XCTAssertEqual(timeline.pauses, [PauseInterval(start: 5, end: 5)])
        XCTAssertTrue(timeline.pause(at: 3), "a pause never starts before the previous one ended")
        XCTAssertEqual(timeline.pauses.last?.start, 5)
    }

    func testPausesSurviveSessionJSON() throws {
        var metadata = SessionMetadata(title: "t", startedAt: Date(), captureSource: "x", microphoneEnabled: false, tracks: [], appVersion: "1")
        metadata.pauses = [PauseInterval(start: 1.5, end: 3), PauseInterval(start: 9, end: nil)]
        let data = try JSONEncoder().encode(metadata)
        let decoded = try JSONDecoder().decode(SessionMetadata.self, from: data)
        XCTAssertEqual(decoded.pauses, metadata.pauses)
        // Older session.json files have no "pauses" key.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["pauses"] = nil
        let old = try JSONDecoder().decode(SessionMetadata.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.pauses)
    }
}

final class TrackWriterPauseTests: XCTestCase {
    /// Feeds 10 ms buffers from `from` to `to` seconds (host time after `start`).
    private func feed(_ writer: TrackWriter, start: UInt64, from: Double, to: Double, amplitude: Float, rate: Double = 48_000, chunk: Double = 0.01) {
        var t = from
        while t < to - 1e-9 {
            let frames = AVAudioFrameCount((min(chunk, to - t) * rate).rounded())
            writer.append(TestAudio.sine(amplitude: amplitude, sampleRate: rate, frames: frames, startFrame: Int(t * rate)),
                          hostTime: TestAudio.hostTime(start, plus: t))
            t += Double(frames) / rate
        }
    }

    func testPausedAudioIsLeftOutAndTheRestFollowsDirectly() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let pauses = PauseClock()
        let url = folder.appendingPathComponent("system.caf")
        let writer = TrackWriter(kind: .system, url: url, sessionStartHostTime: start, pauses: pauses)

        feed(writer, start: start, from: 0, to: 1, amplitude: 0.3)
        pauses.pause(at: 1)
        feed(writer, start: start, from: 1, to: 3, amplitude: 0.9)   // must not be kept
        pauses.resume(at: 3)
        feed(writer, start: start, from: 3, to: 4, amplitude: 0.3)
        let summary = writer.close(paddingUntil: TestAudio.hostTime(start, plus: 4))

        XCTAssertNil(summary.error)
        XCTAssertEqual(Double(summary.frames) / 48_000, 2.0, accuracy: 0.002, "4 s by the clock minus a 2 s pause")
        XCTAssertLessThan(summary.paddedFrames, 100, "no silence inserted for the pause")
        let samples = try TestAudio.samples(of: url)
        XCTAssertLessThan(samples.map(abs).max() ?? 1, 0.31, "nothing captured during the pause is in the file")
    }

    func testStopWhilePausedEndsWhereThePauseBegan() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let pauses = PauseClock()
        let writer = TrackWriter(kind: .system, url: folder.appendingPathComponent("system.caf"), sessionStartHostTime: start, pauses: pauses)

        feed(writer, start: start, from: 0, to: 1.5, amplitude: 0.3)
        pauses.pause(at: 1.5)
        feed(writer, start: start, from: 1.5, to: 2.5, amplitude: 0.9)
        let summary = writer.close(paddingUntil: TestAudio.hostTime(start, plus: 4))
        XCTAssertEqual(Double(summary.frames) / 48_000, 1.5, accuracy: 0.002, "no padding for the paused time")
    }

    func testBothTracksStayAlignedAcrossPauses() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let pauses = PauseClock()
        let system = TrackWriter(kind: .system, url: folder.appendingPathComponent("system.caf"), sessionStartHostTime: start, pauses: pauses)
        let mic = TrackWriter(kind: .mic, url: folder.appendingPathComponent("mic.caf"), sessionStartHostTime: start, pauses: pauses)

        // Different buffer sizes and rates on the two devices, as in real recordings.
        func both(_ from: Double, _ to: Double) {
            feed(system, start: start, from: from, to: to, amplitude: 0.3, rate: 48_000, chunk: 0.01)
            feed(mic, start: start, from: from, to: to, amplitude: 0.3, rate: 44_100, chunk: 0.0116)
        }
        both(0, 2)
        pauses.pause(at: 2)
        both(2, 5)
        pauses.resume(at: 5)
        both(5, 6.5)
        pauses.pause(at: 6.5)
        both(6.5, 7)
        pauses.resume(at: 7)
        both(7, 8)
        let end = TestAudio.hostTime(start, plus: 8)
        let systemSummary = system.close(paddingUntil: end)
        let micSummary = mic.close(paddingUntil: end)

        let systemSeconds = Double(systemSummary.frames) / systemSummary.sampleRate
        let micSeconds = Double(micSummary.frames) / micSummary.sampleRate
        XCTAssertEqual(systemSeconds, 4.5, accuracy: 0.003, "8 s minus 3.5 s of pauses")
        XCTAssertEqual(micSeconds, 4.5, accuracy: 0.003)
        XCTAssertEqual(systemSeconds, micSeconds, accuracy: 0.001, "both tracks end on the same moment")
    }

    func testPausedBuffersStillCountForTheMeter() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let pauses = PauseClock()
        let writer = TrackWriter(kind: .mic, url: folder.appendingPathComponent("mic.caf"), sessionStartHostTime: start, pauses: pauses)
        pauses.pause(at: 0)
        feed(writer, start: start, from: 0, to: 0.5, amplitude: 0.4)
        let reading = writer.readMeter()
        XCTAssertTrue(reading.hasSound, "sound arriving while paused is noticed")
        XCTAssertGreaterThan(reading.buffers, 0)
        XCTAssertEqual(writer.close().frames, 0, "but nothing is written")
    }
}

final class TrackWriterPauseEdgeTests: XCTestCase {
    func testBufferRunningIntoAPauseIsNotKept() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let pauses = PauseClock()
        let url = folder.appendingPathComponent("mic.caf")
        let writer = TrackWriter(kind: .mic, url: url, sessionStartHostTime: start, pauses: pauses)
        for i in 0..<100 {   // 1 s of 10 ms buffers
            writer.append(TestAudio.sine(amplitude: 0.3, sampleRate: 48_000, frames: 480, startFrame: i * 480),
                          hostTime: TestAudio.hostTime(start, plus: Double(i) * 0.01))
        }
        pauses.pause(at: 1.005)   // the next buffer (1.00-1.01 s) straddles it
        writer.append(TestAudio.sine(amplitude: 0.9, sampleRate: 48_000, frames: 480, startFrame: 48_000),
                      hostTime: TestAudio.hostTime(start, plus: 1.0))
        let summary = writer.close()
        XCTAssertEqual(Double(summary.frames) / 48_000, 1.0, accuracy: 0.002)
        XCTAssertLessThan(try TestAudio.samples(of: url).map(abs).max() ?? 1, 0.31)
    }
}
