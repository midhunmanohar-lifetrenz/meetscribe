import Accelerate
import AVFAudio

/// Small, pure audio helpers (unit tested).
enum AudioMath {
    /// Peak below this (about -66 dBFS) counts as silence.
    static let silenceThreshold: Float = 0.0005

    /// Sample rates Apple's AAC encoder accepts. Anything else is resampled to 48 kHz.
    static let aacSampleRates: [Double] = [8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000]

    /// How many frames of silence to write before a buffer that the hardware stamped
    /// `offsetSeconds` after the session start, when `framesWritten` frames are already
    /// in the file. Keeps every track aligned with wall-clock time, so the system and
    /// microphone tracks line up and a device that stops delivering audio for a while
    /// (output device switched, Mac busy) leaves a silent gap instead of shifting
    /// everything after it.
    ///
    /// - The first buffer is placed exactly (any positive offset is padded).
    /// - Later buffers are only padded when they are more than `toleranceSeconds` late,
    ///   so normal scheduling jitter and slow clock drift never insert tiny dropouts.
    static func gapFrames(
        offsetSeconds: Double,
        framesWritten: Int64,
        sampleRate: Double,
        isFirstBuffer: Bool,
        toleranceSeconds: Double = 0.2,
        maxGapSeconds: Double = 8 * 3600
    ) -> Int64 {
        guard offsetSeconds.isFinite, sampleRate > 0, offsetSeconds > 0 else { return 0 }
        let expected = Int64((offsetSeconds * sampleRate).rounded())
        let gap = expected - framesWritten
        let tolerance = isFirstBuffer ? 0 : Int64(toleranceSeconds * sampleRate)
        guard gap > tolerance else { return 0 }
        return min(gap, Int64(maxGapSeconds * sampleRate))
    }

    enum Alignment: Equatable {
        case none
        /// Write this many frames of silence before the buffer.
        case pad(Int64)
        /// Drop this many frames from the start of the buffer (it is quiet).
        case drop(Int64)
    }

    /// Quiet enough (peak below about -40 dBFS) to drop or stretch without anyone
    /// noticing.
    static let quietPeak: Float = 0.01

    /// Keeps a track on the host-time timeline when its device clock runs a little
    /// slow or fast (tens of ppm: up to ~1 s over a few hours).
    ///
    /// * A late buffer after a real interruption (> `gapTolerance`) is preceded by
    ///   silence at once.
    /// * Slow drift (late by more than `quietTolerance`) is evened out with silence
    ///   only while the buffer is quiet, so no extra pause appears mid-sentence.
    /// * Fast drift (early by more than `quietTolerance`) is evened out by dropping the
    ///   start of a quiet buffer; only an implausible lead (> `dropTolerance`) is
    ///   dropped from audible audio.
    static func alignment(
        offsetSeconds: Double,
        framesWritten: Int64,
        sampleRate: Double,
        isQuiet: Bool,
        gapTolerance: Double = 0.2,
        quietTolerance: Double = 0.05,
        dropTolerance: Double = 1.0,
        maxGapSeconds: Double = 8 * 3600
    ) -> Alignment {
        guard offsetSeconds.isFinite, sampleRate > 0 else { return .none }
        let expected = Int64((offsetSeconds * sampleRate).rounded())
        let late = expected - framesWritten
        if late > 0 {
            let limit = isQuiet ? min(quietTolerance, gapTolerance) : gapTolerance
            guard late > Int64(limit * sampleRate) else { return .none }
            return .pad(min(late, Int64(maxGapSeconds * sampleRate)))
        }
        let early = -late
        let limit = isQuiet ? quietTolerance : dropTolerance
        guard early > Int64(limit * sampleRate) else { return .none }
        return .drop(early)
    }

    /// Frames to drop from the start of the first buffer when it was captured before
    /// the session start (negative offset).
    static func leadingFramesToDrop(offsetSeconds: Double, sampleRate: Double, frameLength: AVAudioFrameCount) -> AVAudioFrameCount {
        guard offsetSeconds.isFinite, offsetSeconds < 0, sampleRate > 0 else { return 0 }
        let frames = (-offsetSeconds * sampleRate).rounded()
        return AVAudioFrameCount(min(Double(frameLength), frames))
    }

    /// Soft limiter used when summing tracks: transparent below `knee`, then bends
    /// smoothly towards ±`ceiling` instead of hard clipping. The ceiling sits below
    /// full scale because AAC encoding overshoots peaks by a few percent.
    static func softLimit(_ x: Float, knee: Float = 0.7, ceiling: Float = 0.9) -> Float {
        let magnitude = abs(x)
        guard magnitude > knee else { return x }
        let range = ceiling - knee
        let limited = knee + range * tanh((magnitude - knee) / range)
        return x < 0 ? -limited : limited
    }

    /// Absolute peak of channel 0 of a Float32 buffer.
    static func peak(of buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        var result: Float = 0
        if buffer.format.isInterleaved {
            vDSP_maxmgv(data[0], vDSP_Stride(buffer.stride), &result, vDSP_Length(buffer.frameLength))
        } else {
            vDSP_maxmgv(data[0], 1, &result, vDSP_Length(buffer.frameLength))
        }
        return result
    }

    /// Maps a linear peak to 0...1 for a meter covering -60 dBFS ... 0 dBFS.
    static func meterLevel(peak: Float) -> Float {
        guard peak > 0 else { return 0 }
        let db = 20 * log10(peak)
        return max(0, min(1, (db + 60) / 60))
    }

    static func aacSampleRate(for rate: Double) -> Double {
        if let match = aacSampleRates.first(where: { abs($0 - rate) < 1 }) { return match }
        return 48_000
    }

    /// Converts a Float32 buffer (any channel count, interleaved or not) to a new mono
    /// Float32 non-interleaved buffer in `monoFormat` (which must have the same sample rate).
    ///
    /// One or two channels are averaged (meeting audio is usually the same signal on
    /// both sides). With more than two channels (multi-input audio interfaces, where
    /// the microphone is normally on input 1) only the first channel is used, because
    /// averaging eight mostly-silent inputs would bury the voice.
    static func downmixToMono(_ buffer: AVAudioPCMBuffer, monoFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        let format = buffer.format
        guard format.commonFormat == .pcmFormatFloat32,
              abs(format.sampleRate - monoFormat.sampleRate) < 0.5,
              monoFormat.channelCount == 1,
              let source = buffer.floatChannelData,
              let output = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: max(buffer.frameLength, 1)),
              let destination = output.floatChannelData?[0]
        else { return nil }

        let frames = Int(buffer.frameLength)
        let channels = Int(format.channelCount)
        output.frameLength = buffer.frameLength
        guard frames > 0, channels > 0 else { return output }

        let channelsToMix = channels <= 2 ? channels : 1

        if format.isInterleaved {
            let data = source[0]
            let stride = buffer.stride
            let scale = 1 / Float(channelsToMix)
            for frame in 0..<frames {
                var sum: Float = 0
                let base = frame * stride
                for channel in 0..<channelsToMix {
                    sum += data[base + channel]
                }
                destination[frame] = sum * scale
            }
        } else {
            destination.update(from: source[0], count: frames)
            if channelsToMix > 1 {
                for channel in 1..<channelsToMix {
                    vDSP_vadd(destination, 1, source[channel], 1, destination, 1, vDSP_Length(frames))
                }
                var scale = 1 / Float(channelsToMix)
                vDSP_vsmul(destination, 1, &scale, destination, 1, vDSP_Length(frames))
            }
        }
        return output
    }

    /// Copy of a non-interleaved Float32 buffer without its first `count` frames.
    static func dropLeadingFrames(_ buffer: AVAudioPCMBuffer, count: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard count < buffer.frameLength,
              !buffer.format.isInterleaved,
              let source = buffer.floatChannelData,
              let output = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength - count),
              let destination = output.floatChannelData
        else { return nil }
        let remaining = Int(buffer.frameLength - count)
        for channel in 0..<Int(buffer.format.channelCount) {
            destination[channel].update(from: source[channel] + Int(count), count: remaining)
        }
        output.frameLength = AVAudioFrameCount(remaining)
        return output
    }
}
