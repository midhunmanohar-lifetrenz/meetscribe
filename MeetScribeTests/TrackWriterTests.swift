import AVFAudio
import XCTest

final class TrackWriterTests: XCTestCase {
    func testWritesMono16BitCAFAtFirstBufferRate() throws {
        let folder = try TestAudio.tempFolder()
        let (_, summary) = TestAudio.writeTrack(kind: .system, in: folder, seconds: 1, sampleRate: 44_100, frequency: 440)
        let summaryValue = try XCTUnwrap(summary)
        XCTAssertEqual(summaryValue.sampleRate, 44_100)
        XCTAssertEqual(summaryValue.frames, 44_100)
        XCTAssertNil(summaryValue.error)

        let file = try AVAudioFile(forReading: folder.appendingPathComponent("system.caf"))
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        XCTAssertEqual(file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int, 16)
        XCTAssertEqual(file.length, 44_100)
        XCTAssertEqual(summaryValue.peak, 0.5, accuracy: 0.01)
    }

    func testStereoInputIsDownmixed() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let writer = TrackWriter(kind: .system, url: folder.appendingPathComponent("system.caf"), sessionStartHostTime: start)
        writer.append(TestAudio.sine(channels: 2, frames: 4_800, interleaved: true), hostTime: start)
        writer.append(TestAudio.sine(channels: 2, frames: 4_800, interleaved: false, startFrame: 4_800),
                      hostTime: TestAudio.hostTime(start, plus: 0.1))
        let summary = writer.close()
        XCTAssertEqual(summary.frames, 9_600)
        XCTAssertEqual(summary.paddedFrames, 0)
        XCTAssertEqual(summary.peak, 0.5, accuracy: 0.01)
    }

    func testLateFirstBufferGetsLeadingSilence() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let url = folder.appendingPathComponent("mic.caf")
        let writer = TrackWriter(kind: .mic, url: url, sessionStartHostTime: start)
        writer.append(TestAudio.sine(frames: 4_800), hostTime: TestAudio.hostTime(start, plus: 0.5))
        let summary = writer.close()
        XCTAssertEqual(summary.paddedFrames, 24_000, accuracy: 2)
        XCTAssertEqual(summary.frames, 28_800, accuracy: 2)

        let samples = try TestAudio.samples(of: url)
        XCTAssertEqual(samples[0..<23_990].map(abs).max() ?? 1, 0, "leading half second must be silent")
    }

    func testGapInTheMiddleBecomesSilence() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let writer = TrackWriter(kind: .system, url: folder.appendingPathComponent("system.caf"), sessionStartHostTime: start)
        writer.append(TestAudio.sine(frames: 4_800), hostTime: start)                                // 0.0 - 0.1 s
        writer.append(TestAudio.sine(frames: 4_800), hostTime: TestAudio.hostTime(start, plus: 0.1))  // on time
        writer.append(TestAudio.sine(frames: 4_800), hostTime: TestAudio.hostTime(start, plus: 2.0))  // 1.8 s gap
        let summary = writer.close()
        XCTAssertEqual(summary.paddedFrames, 86_400, accuracy: 2)  // 2.0 s - 0.2 s
        XCTAssertEqual(Double(summary.frames) / 48_000, 2.1, accuracy: 0.001)
    }

    func testSmallJitterIsNotPadded() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let writer = TrackWriter(kind: .system, url: folder.appendingPathComponent("system.caf"), sessionStartHostTime: start)
        writer.append(TestAudio.sine(frames: 4_800), hostTime: start)
        writer.append(TestAudio.sine(frames: 4_800), hostTime: TestAudio.hostTime(start, plus: 0.15))  // 50 ms late
        XCTAssertEqual(writer.close().paddedFrames, 0)
    }

    func testEarlyFirstBufferIsTrimmed() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now() + HostClock.ticks(forSeconds: 1)
        let writer = TrackWriter(kind: .mic, url: folder.appendingPathComponent("mic.caf"), sessionStartHostTime: start)
        // Captured 50 ms before the session started: the first 2,400 frames are dropped.
        writer.append(TestAudio.sine(frames: 4_800), hostTime: start - HostClock.ticks(forSeconds: 0.05))
        XCTAssertEqual(writer.close().frames, 2_400, accuracy: 2)
    }

    func testSampleRateChangeMidRecordingIsResampled() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let writer = TrackWriter(kind: .mic, url: folder.appendingPathComponent("mic.caf"), sessionStartHostTime: start)
        // 1 s at 48 kHz, then the device switches to 24 kHz (Bluetooth headset) for 1 s.
        for i in 0..<10 {
            writer.append(TestAudio.sine(sampleRate: 48_000, frames: 4_800, startFrame: i * 4_800),
                          hostTime: TestAudio.hostTime(start, plus: Double(i) * 0.1))
        }
        for i in 0..<10 {
            writer.append(TestAudio.sine(sampleRate: 24_000, frames: 2_400, startFrame: i * 2_400),
                          hostTime: TestAudio.hostTime(start, plus: 1 + Double(i) * 0.1))
        }
        let summary = writer.close()
        XCTAssertEqual(summary.sampleRate, 48_000)
        XCTAssertEqual(summary.duration, 2.0, accuracy: 0.01)
        XCTAssertEqual(summary.droppedBuffers, 0)
    }

    /// A device clock 1,000 ppm fast delivers 60.00 s of frames in 59.94 s of host time.
    /// In quiet passages the writer trims the excess, so the track stays on time.
    func testFastClockDriftIsCorrectedInQuietPassages() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let writer = TrackWriter(kind: .mic, url: folder.appendingPathComponent("mic.caf"), sessionStartHostTime: start)
        let buffers = 600
        for index in 0..<buffers {
            let host = TestAudio.hostTime(start, plus: Double(index) * 0.0999)
            writer.append(TestAudio.sine(amplitude: 0.001, frames: 4_800, startFrame: index * 4_800), hostTime: host)
        }
        let summary = writer.close()
        let expectedEnd = Double(buffers - 1) * 0.0999 + 0.1
        XCTAssertGreaterThan(summary.trimmedFrames, 0)
        XCTAssertEqual(summary.duration, expectedEnd, accuracy: 0.06)
    }

    func testFastClockDriftIsNotCorrectedDuringSpeech() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let writer = TrackWriter(kind: .mic, url: folder.appendingPathComponent("mic.caf"), sessionStartHostTime: start)
        for index in 0..<600 {
            let host = TestAudio.hostTime(start, plus: Double(index) * 0.0999)
            writer.append(TestAudio.sine(amplitude: 0.5, frames: 4_800, startFrame: index * 4_800), hostTime: host)
        }
        let summary = writer.close()
        XCTAssertEqual(summary.trimmedFrames, 0, "loud audio is never cut")
        XCTAssertEqual(summary.duration, 60, accuracy: 0.001)
    }

    func testCloseIsIdempotentAndLateAppendsAreIgnored() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let writer = TrackWriter(kind: .system, url: folder.appendingPathComponent("system.caf"), sessionStartHostTime: start)
        writer.append(TestAudio.sine(frames: 480), hostTime: start)
        let first = writer.close()
        writer.append(TestAudio.sine(frames: 480), hostTime: TestAudio.hostTime(start, plus: 0.01))
        XCTAssertEqual(writer.close(), first)
        XCTAssertEqual(first.frames, 480)
    }

    func testMeterReportsAndResetsPeak() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let writer = TrackWriter(kind: .system, url: folder.appendingPathComponent("system.caf"), sessionStartHostTime: start)
        XCTAssertFalse(writer.readMeter().hasSound)
        writer.append(TestAudio.sine(amplitude: 0.25, frames: 480), hostTime: start)
        let reading = writer.readMeter()
        XCTAssertEqual(reading.peak, 0.25, accuracy: 0.01)
        XCTAssertTrue(reading.hasSound)
        XCTAssertEqual(reading.buffers, 1)
        XCTAssertEqual(writer.readMeter().peak, 0)
        writer.close()
    }

    func testSilentInputIsNotReportedAsSound() throws {
        let folder = try TestAudio.tempFolder()
        let start = HostClock.now()
        let writer = TrackWriter(kind: .system, url: folder.appendingPathComponent("system.caf"), sessionStartHostTime: start)
        writer.append(TestAudio.sine(amplitude: 0, frames: 4_800), hostTime: start)
        let reading = writer.readMeter()
        XCTAssertFalse(reading.hasSound)
        XCTAssertEqual(reading.buffers, 1)
        XCTAssertEqual(writer.close().peak, 0)
    }

    /// Simulates a crash: the writer is never closed, so the .caf header was never
    /// finalised. The bytes already on disk must still be recoverable.
    func testUnclosedFileCanBeRepairedAndRead() throws {
        let folder = try TestAudio.tempFolder()
        let (writer, _) = TestAudio.writeTrack(kind: .system, in: folder, seconds: 3, sampleRate: 48_000, frequency: 440, close: false)
        defer { writer.close() }

        // Copy the file as it is on disk right now (what a crash would leave behind).
        let crashed = folder.appendingPathComponent("crashed.caf")
        try FileManager.default.copyItem(at: folder.appendingPathComponent("system.caf"), to: crashed)

        let outcome = try CAFRepair.repairIfNeeded(url: crashed)
        let file = try AVAudioFile(forReading: crashed)
        let seconds = Double(file.length) / file.processingFormat.sampleRate
        // Some of the newest audio may still have been in the writer's memory buffer.
        XCTAssertGreaterThan(seconds, 2.0, "outcome: \(outcome)")
        XCTAssertLessThanOrEqual(seconds, 3.0)
    }

    func testRepairLeavesHealthyFilesAlone() throws {
        let folder = try TestAudio.tempFolder()
        TestAudio.writeTrack(kind: .mic, in: folder, seconds: 0.5, sampleRate: 48_000, frequency: 440)
        let url = folder.appendingPathComponent("mic.caf")
        let before = try Data(contentsOf: url)
        XCTAssertEqual(try CAFRepair.repairIfNeeded(url: url), .healthy)
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testRepairFixesUnknownDataSize() throws {
        let folder = try TestAudio.tempFolder()
        TestAudio.writeTrack(kind: .mic, in: folder, seconds: 0.5, sampleRate: 48_000, frequency: 440)
        let url = folder.appendingPathComponent("mic.caf")

        // Overwrite the data chunk size with -1 ("unknown"), as a writer does before closing.
        var data = try Data(contentsOf: url)
        let range = try XCTUnwrap(data.range(of: Data("data".utf8)))
        data.replaceSubrange((range.upperBound)..<(range.upperBound + 8), with: Data(repeating: 0xFF, count: 8))
        try data.write(to: url)

        guard case .repaired = try CAFRepair.repairIfNeeded(url: url) else {
            return XCTFail("expected a repair")
        }
        XCTAssertEqual(try AVAudioFile(forReading: url).length, 24_000)
    }
}

private func XCTAssertEqual(_ value: Int64, _ expected: Int64, accuracy: Int64, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(abs(value - expected), accuracy, "\(value) is not within \(accuracy) of \(expected)", file: file, line: line)
}
