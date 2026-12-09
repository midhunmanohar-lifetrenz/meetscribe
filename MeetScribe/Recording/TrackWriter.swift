import AVFAudio
import os

/// Writes one track (system audio or microphone) to a mono 16-bit PCM .caf file.
///
/// * Any incoming format is accepted: buffers are downmixed to mono and, if the
///   device's sample rate changes mid-recording (AirPods connecting, output device
///   switched), resampled to the rate the file was opened with.
/// * Every buffer is placed by its host timestamp relative to the session start,
///   so both tracks share one timeline and gaps become silence (see AudioMath.gapFrames).
/// * While the recording is paused (see PauseClock) buffers are only metered, not
///   written, and later buffers move earlier by the paused time.
/// * Thread safety: `append` is called from one audio thread at a time; `close`,
///   `readMeter` and `currentError` may be called from any thread.
final class TrackWriter: @unchecked Sendable {
    struct Summary: Sendable, Equatable {
        var sampleRate: Double
        var frames: Int64
        var paddedFrames: Int64
        /// Frames skipped from quiet buffers because the device clock ran fast.
        var trimmedFrames: Int64
        var peak: Float
        var buffers: Int
        var droppedBuffers: Int
        var error: String?

        var duration: Double { sampleRate > 0 ? Double(frames) / sampleRate : 0 }
    }

    struct MeterReading: Sendable {
        /// Highest peak since the previous reading (linear, 0...1+).
        var peak: Float
        /// True once any buffer above the silence threshold has been written.
        var hasSound: Bool
        /// Seconds since the last non-silent buffer, nil if there never was one.
        var secondsSinceSound: Double?
        /// Buffers received so far (0 means the device has not delivered anything yet).
        var buffers: Int
        /// Highest peak since recording started. Exactly 0 after many buffers means
        /// digital silence: a missing permission or a dead route, not a quiet room.
        var maxPeak: Float
    }

    private struct MeterState: Sendable {
        var peakSinceLastRead: Float = 0
        var maxPeak: Float = 0
        var hasSound = false
        var lastSoundHostTime: UInt64 = 0
        var buffers = 0
    }

    let kind: TrackKind
    let url: URL
    private let sessionStartHostTime: UInt64
    private let pauses: PauseClock?

    // Guarded by `lock`.
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var monoFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var silence: AVAudioPCMBuffer?
    private var framesWritten: Int64 = 0
    private var paddedFrames: Int64 = 0
    private var trimmedFrames: Int64 = 0
    private var buffersReceived = 0
    private var droppedBuffers = 0
    private var errorDescription: String?
    private var isClosed = false

    private let meter = OSAllocatedUnfairLock(initialState: MeterState())

    init(kind: TrackKind, url: URL, sessionStartHostTime: UInt64, pauses: PauseClock? = nil) {
        self.kind = kind
        self.url = url
        self.sessionStartHostTime = sessionStartHostTime
        self.pauses = pauses
    }

    /// Appends a buffer. `hostTime` is the host time of the buffer's first frame.
    func append(_ buffer: AVAudioPCMBuffer, hostTime: UInt64?) {
        guard buffer.frameLength > 0 else { return }

        // Where the buffer starts in the saved track, in seconds (nil without a
        // timestamp: it then simply follows the previous one).
        var offset: Double?
        if let hostTime {
            let captured = HostClock.seconds(from: sessionStartHostTime, to: hostTime)
            if let pauses {
                // A buffer that starts before a pause but runs into it is dropped whole:
                // nothing captured after Pause is kept (at most one chunk, ~10-100 ms, of
                // the words just before it is lost).
                let length = Double(buffer.frameLength) / max(buffer.format.sampleRate, 1)
                guard let recorded = pauses.recordedTime(captured), pauses.recordedTime(captured + length - 0.0005) != nil else {
                    meter(buffer, at: hostTime)  // captured while paused: not kept
                    return
                }
                offset = recorded
            } else {
                offset = captured
            }
        } else if pauses?.isPaused == true {
            meter(buffer, at: HostClock.now())
            return
        }

        let peak: Float
        do {
            lock.lock()
            defer { lock.unlock() }
            // After a write error (disk full, folder deleted) stop touching the file.
            guard !isClosed, errorDescription == nil else { return }
            buffersReceived += 1

            if file == nil {
                try openFile(sampleRate: buffer.format.sampleRate)
            }
            guard let file, let monoFormat else { return }

            guard let converted = makeMono(buffer, monoFormat: monoFormat) else {
                droppedBuffers += 1
                return
            }
            // A resampler can hold back its first few frames while it primes.
            let pieces = converted.filter { $0.frameLength > 0 }
            guard !pieces.isEmpty else { return }

            var bufferPeak: Float = 0
            for (index, piece) in pieces.enumerated() {
                var mono = piece
                // Only the first piece starts at `offset`; the rest follow it directly.
                if index == 0, let offset {
                    let isFirst = framesWritten == 0
                    if isFirst && offset < 0 {
                        let drop = AudioMath.leadingFramesToDrop(
                            offsetSeconds: offset,
                            sampleRate: monoFormat.sampleRate,
                            frameLength: mono.frameLength
                        )
                        if drop >= mono.frameLength { continue }
                        if drop > 0, let trimmed = AudioMath.dropLeadingFrames(mono, count: drop) {
                            mono = trimmed
                        }
                    } else if isFirst {
                        let gap = AudioMath.gapFrames(
                            offsetSeconds: offset,
                            framesWritten: framesWritten,
                            sampleRate: monoFormat.sampleRate,
                            isFirstBuffer: true
                        )
                        if gap > 0 {
                            try writeSilence(frames: gap, to: file, format: monoFormat)
                        }
                    } else {
                        let alignment = AudioMath.alignment(
                            offsetSeconds: offset,
                            framesWritten: framesWritten,
                            sampleRate: monoFormat.sampleRate,
                            isQuiet: AudioMath.peak(of: mono) < AudioMath.quietPeak
                        )
                        switch alignment {
                        case .none:
                            break
                        case .pad(let frames):
                            try writeSilence(frames: frames, to: file, format: monoFormat)
                        case .drop(let frames):
                            // The device clock runs fast: skip the start of this quiet buffer.
                            let count = AVAudioFrameCount(min(Int64(mono.frameLength), frames))
                            trimmedFrames += Int64(count)
                            if count >= mono.frameLength { continue }
                            if let trimmed = AudioMath.dropLeadingFrames(mono, count: count) {
                                mono = trimmed
                            }
                        }
                    }
                }
                try file.write(from: mono)
                framesWritten += Int64(mono.frameLength)
                bufferPeak = max(bufferPeak, AudioMath.peak(of: mono))
            }
            peak = bufferPeak
        } catch {
            lock.lock()
            if errorDescription == nil {
                errorDescription = error.localizedDescription
            }
            lock.unlock()
            Log.audio.error("\(self.kind.rawValue, privacy: .public) track write failed: \(error.localizedDescription, privacy: .public)")
            return
        }

        updateMeter(peak: peak, at: hostTime ?? HostClock.now())
    }

    /// Meters a buffer that is not written (captured while paused), so the panel's
    /// "no sound for N s" hints stay true after Resume.
    private func meter(_ buffer: AVAudioPCMBuffer, at hostTime: UInt64) {
        updateMeter(peak: AudioMath.peak(of: buffer), at: hostTime)
    }

    private func updateMeter(peak: Float, at hostTime: UInt64) {
        meter.withLock { state in
            state.buffers += 1
            state.peakSinceLastRead = max(state.peakSinceLastRead, peak)
            state.maxPeak = max(state.maxPeak, peak)
            if peak > AudioMath.silenceThreshold {
                state.hasSound = true
                state.lastSoundHostTime = hostTime
            }
        }
    }

    /// Returns the peak since the last call and resets it (for the level meters).
    func readMeter() -> MeterReading {
        let now = HostClock.now()
        return meter.withLock { state in
            let reading = MeterReading(
                peak: state.peakSinceLastRead,
                hasSound: state.hasSound,
                secondsSinceSound: state.hasSound ? HostClock.seconds(from: state.lastSoundHostTime, to: now) : nil,
                buffers: state.buffers,
                maxPeak: state.maxPeak
            )
            state.peakSinceLastRead = 0
            return reading
        }
    }

    var currentError: String? {
        lock.lock()
        defer { lock.unlock() }
        return errorDescription
    }

    /// Stops accepting audio, closes the file and reports what was written.
    /// With `paddingUntil`, a track that stopped receiving audio early (a device that
    /// went quiet, a tap that delivers nothing while nothing plays) is extended with
    /// silence to that host time (less any pauses), so both tracks end together.
    /// Safe to call more than once.
    @discardableResult
    func close(paddingUntil endHostTime: UInt64? = nil) -> Summary {
        lock.lock()
        defer { lock.unlock() }
        if !isClosed {
            isClosed = true
            if let endHostTime, let file, let monoFormat, errorDescription == nil, framesWritten > 0 {
                let captured = HostClock.seconds(from: sessionStartHostTime, to: endHostTime)
                let offset = pauses?.recordedLength(at: captured) ?? captured
                // Exact (no tolerance), so every track ends on the same frame.
                let gap = AudioMath.gapFrames(
                    offsetSeconds: offset,
                    framesWritten: framesWritten,
                    sampleRate: monoFormat.sampleRate,
                    isFirstBuffer: true
                )
                if gap > 0 {
                    do {
                        try writeSilence(frames: gap, to: file, format: monoFormat)
                    } catch {
                        errorDescription = error.localizedDescription
                    }
                }
            }
            if #available(macOS 15.0, *), let file {
                file.close()
            }
            file = nil
            converter = nil
            silence = nil
        }
        let maxPeak = meter.withLock { $0.maxPeak }
        return Summary(
            sampleRate: monoFormat?.sampleRate ?? 0,
            frames: framesWritten,
            paddedFrames: paddedFrames,
            trimmedFrames: trimmedFrames,
            peak: maxPeak,
            buffers: buffersReceived,
            droppedBuffers: droppedBuffers,
            error: errorDescription
        )
    }

    // MARK: - Private (call with `lock` held)

    private func openFile(sampleRate: Double) throws {
        let rate = sampleRate > 0 ? sampleRate : 48_000
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let newFile = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        file = newFile
        monoFormat = newFile.processingFormat
        Log.audio.notice("\(self.kind.rawValue, privacy: .public) track opened at \(rate, privacy: .public) Hz")
    }

    /// Returns the buffer as mono Float32 at the file's rate (possibly split into
    /// several pieces by the resampler), or nil if it cannot be converted.
    private func makeMono(_ buffer: AVAudioPCMBuffer, monoFormat: AVAudioFormat) -> [AVAudioPCMBuffer]? {
        let input = buffer.format
        if input == monoFormat {
            return [buffer]  // already exactly what the file wants (the usual case)
        }
        if input.commonFormat == .pcmFormatFloat32, abs(input.sampleRate - monoFormat.sampleRate) < 0.5 {
            return AudioMath.downmixToMono(buffer, monoFormat: monoFormat).map { [$0] }
        }

        // Different sample rate or sample type: one converter per input format, kept
        // for the whole stream so the resampler's state carries across buffers.
        if converter == nil || converter?.inputFormat != input {
            converter = AVAudioConverter(from: input, to: monoFormat)
            converter?.downmix = true
            if converter == nil {
                Log.audio.error("No converter from \(input.description, privacy: .public)")
            } else {
                Log.audio.notice("\(self.kind.rawValue, privacy: .public) track converting from \(input.description, privacy: .public)")
            }
        }
        guard let converter, input.sampleRate > 0 else { return nil }

        let ratio = monoFormat.sampleRate / input.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64

        // Feed the input exactly once, then collect output until the converter needs
        // more input (.inputRanDry); .haveData means the output buffer filled up first.
        var supplied = false
        var pieces: [AVAudioPCMBuffer] = []
        for _ in 0..<16 {
            guard let output = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: capacity) else { break }
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
                if supplied {
                    // Not end of stream: the converter keeps its state for the next buffer.
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                inputStatus.pointee = .haveData
                return buffer
            }
            if status == .error {
                Log.audio.error("Conversion failed: \(conversionError?.localizedDescription ?? "unknown", privacy: .public)")
                return pieces.isEmpty ? nil : pieces
            }
            if output.frameLength > 0 { pieces.append(output) }
            if status != .haveData { break }
        }
        return pieces
    }

    private func writeSilence(frames: Int64, to file: AVAudioFile, format: AVAudioFormat) throws {
        let chunk = AVAudioFrameCount(max(1, format.sampleRate))  // one second
        if silence == nil || silence!.frameCapacity < chunk {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
                  let data = buffer.floatChannelData?[0] else { return }
            data.initialize(repeating: 0, count: Int(chunk))
            silence = buffer
        }
        guard let silence else { return }

        var remaining = frames
        while remaining > 0 {
            let count = AVAudioFrameCount(min(Int64(chunk), remaining))
            silence.frameLength = count
            try file.write(from: silence)
            remaining -= Int64(count)
        }
        framesWritten += frames
        paddedFrames += frames
        if frames > Int64(format.sampleRate / 2) {
            Log.audio.notice("\(self.kind.rawValue, privacy: .public) track: inserted \(Double(frames) / format.sampleRate, format: .fixed(precision: 2), privacy: .public) s of silence")
        }
    }
}
