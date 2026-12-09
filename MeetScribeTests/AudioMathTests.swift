import AVFAudio
import XCTest

final class AudioMathTests: XCTestCase {
    func testFirstBufferIsPlacedExactly() {
        XCTAssertEqual(AudioMath.gapFrames(offsetSeconds: 0.05, framesWritten: 0, sampleRate: 48_000, isFirstBuffer: true), 2_400)
        XCTAssertEqual(AudioMath.gapFrames(offsetSeconds: 0, framesWritten: 0, sampleRate: 48_000, isFirstBuffer: true), 0)
        XCTAssertEqual(AudioMath.gapFrames(offsetSeconds: -0.1, framesWritten: 0, sampleRate: 48_000, isFirstBuffer: true), 0)
    }

    func testLaterBuffersOnlyPaddedBeyondTolerance() {
        // 150 ms late: jitter, no padding.
        XCTAssertEqual(AudioMath.gapFrames(offsetSeconds: 1.15, framesWritten: 48_000, sampleRate: 48_000, isFirstBuffer: false), 0)
        // 2 s late: pad exactly the gap.
        XCTAssertEqual(AudioMath.gapFrames(offsetSeconds: 3, framesWritten: 48_000, sampleRate: 48_000, isFirstBuffer: false), 96_000)
        // Ahead of schedule (clock drift): never negative.
        XCTAssertEqual(AudioMath.gapFrames(offsetSeconds: 0.5, framesWritten: 48_000, sampleRate: 48_000, isFirstBuffer: false), 0)
    }

    func testGapIsCappedAndRejectsNonsense() {
        let capped = AudioMath.gapFrames(offsetSeconds: 100_000, framesWritten: 0, sampleRate: 1_000, isFirstBuffer: false, maxGapSeconds: 10)
        XCTAssertEqual(capped, 10_000)
        XCTAssertEqual(AudioMath.gapFrames(offsetSeconds: .nan, framesWritten: 0, sampleRate: 48_000, isFirstBuffer: true), 0)
        XCTAssertEqual(AudioMath.gapFrames(offsetSeconds: 1, framesWritten: 0, sampleRate: 0, isFirstBuffer: true), 0)
    }

    func testAlignmentFillsRealGapsEvenDuringSpeech() {
        // 0.5 s late while loud: a real interruption, pad now.
        XCTAssertEqual(AudioMath.alignment(offsetSeconds: 1.5, framesWritten: 48_000, sampleRate: 48_000, isQuiet: false), .pad(24_000))
    }

    func testAlignmentEvensSlowDriftOnlyWhenQuiet() {
        // 80 ms late: not during speech, but yes in a pause.
        XCTAssertEqual(AudioMath.alignment(offsetSeconds: 1.08, framesWritten: 48_000, sampleRate: 48_000, isQuiet: false), .none)
        XCTAssertEqual(AudioMath.alignment(offsetSeconds: 1.08, framesWritten: 48_000, sampleRate: 48_000, isQuiet: true), .pad(3_840))
        // 30 ms is within tolerance either way.
        XCTAssertEqual(AudioMath.alignment(offsetSeconds: 1.03, framesWritten: 48_000, sampleRate: 48_000, isQuiet: true), .none)
    }

    func testAlignmentDropsFastDriftOnlyWhenQuiet() {
        // 80 ms early (device clock fast): trim a quiet buffer, never speech.
        XCTAssertEqual(AudioMath.alignment(offsetSeconds: 0.92, framesWritten: 48_000, sampleRate: 48_000, isQuiet: false), .none)
        XCTAssertEqual(AudioMath.alignment(offsetSeconds: 0.92, framesWritten: 48_000, sampleRate: 48_000, isQuiet: true), .drop(3_840))
        // An implausible 1.5 s lead is corrected even during sound.
        XCTAssertEqual(AudioMath.alignment(offsetSeconds: 1.0, framesWritten: 120_000, sampleRate: 48_000, isQuiet: false), .drop(72_000))
    }

    func testLeadingFramesToDrop() {
        XCTAssertEqual(AudioMath.leadingFramesToDrop(offsetSeconds: -0.01, sampleRate: 48_000, frameLength: 1_024), 480)
        XCTAssertEqual(AudioMath.leadingFramesToDrop(offsetSeconds: -1, sampleRate: 48_000, frameLength: 1_024), 1_024)
        XCTAssertEqual(AudioMath.leadingFramesToDrop(offsetSeconds: 0.5, sampleRate: 48_000, frameLength: 1_024), 0)
    }

    func testSoftLimit() {
        XCTAssertEqual(AudioMath.softLimit(0.5), 0.5)
        XCTAssertEqual(AudioMath.softLimit(-0.7), -0.7)
        XCTAssertLessThanOrEqual(AudioMath.softLimit(5), 0.9)
        XCTAssertGreaterThanOrEqual(AudioMath.softLimit(-5), -0.9)
        // Continuous at the knee and monotonic above it.
        XCTAssertEqual(AudioMath.softLimit(0.70001), 0.70001, accuracy: 0.0001)
        XCTAssertLessThan(AudioMath.softLimit(1.0), AudioMath.softLimit(1.2))
    }

    func testMeterLevelAndAACRates() {
        XCTAssertEqual(AudioMath.meterLevel(peak: 1), 1)
        XCTAssertEqual(AudioMath.meterLevel(peak: 0), 0)
        XCTAssertEqual(AudioMath.meterLevel(peak: 0.001), 0, accuracy: 0.0001)  // -60 dB
        XCTAssertEqual(AudioMath.aacSampleRate(for: 44_100), 44_100)
        XCTAssertEqual(AudioMath.aacSampleRate(for: 24_000), 24_000)
        XCTAssertEqual(AudioMath.aacSampleRate(for: 96_000), 48_000)
        XCTAssertEqual(AudioMath.aacSampleRate(for: 88_200), 48_000)
    }

    func testDownmixStereoNonInterleavedAverages() throws {
        let buffer = TestAudio.sine(amplitude: 0.5, channels: 2, frames: 480)
        // Make the right channel silent: the mono result must be half the left channel.
        let right = buffer.floatChannelData![1]
        for i in 0..<480 { right[i] = 0 }
        let mono = try XCTUnwrap(AudioMath.downmixToMono(buffer, monoFormat: monoFormat(48_000)))
        XCTAssertEqual(mono.frameLength, 480)
        XCTAssertEqual(mono.floatChannelData![0][100], buffer.floatChannelData![0][100] / 2, accuracy: 1e-6)
    }

    func testDownmixInterleaved() throws {
        let buffer = TestAudio.sine(amplitude: 0.5, channels: 2, frames: 480, interleaved: true)
        let mono = try XCTUnwrap(AudioMath.downmixToMono(buffer, monoFormat: monoFormat(48_000)))
        let expected = TestAudio.sine(amplitude: 0.5, frames: 480)
        XCTAssertEqual(mono.floatChannelData![0][123], expected.floatChannelData![0][123], accuracy: 1e-6)
    }

    func testDownmixMultichannelUsesFirstInput() throws {
        let buffer = TestAudio.sine(amplitude: 0.5, channels: 8, frames: 480)
        for channel in 1..<8 {
            for i in 0..<480 { buffer.floatChannelData![channel][i] = 0 }
        }
        let mono = try XCTUnwrap(AudioMath.downmixToMono(buffer, monoFormat: monoFormat(48_000)))
        XCTAssertEqual(AudioMath.peak(of: mono), AudioMath.peak(of: buffer), accuracy: 1e-6)
    }

    func testDownmixRefusesRateMismatch() {
        let buffer = TestAudio.sine(sampleRate: 44_100, frames: 441)
        XCTAssertNil(AudioMath.downmixToMono(buffer, monoFormat: monoFormat(48_000)))
    }

    func testDropLeadingFrames() throws {
        let buffer = TestAudio.sine(frames: 100)
        let trimmed = try XCTUnwrap(AudioMath.dropLeadingFrames(buffer, count: 40))
        XCTAssertEqual(trimmed.frameLength, 60)
        XCTAssertEqual(trimmed.floatChannelData![0][0], buffer.floatChannelData![0][40])
        XCTAssertNil(AudioMath.dropLeadingFrames(buffer, count: 100))
    }

    private func monoFormat(_ rate: Double) -> AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    }
}
