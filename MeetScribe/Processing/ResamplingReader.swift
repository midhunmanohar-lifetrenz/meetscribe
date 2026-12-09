import AVFAudio

/// Reads an audio file as mono Float32 at a chosen sample rate, chunk by chunk,
/// so even multi-hour recordings are processed with a small, fixed amount of memory.
final class ResamplingReader {
    let outputFormat: AVAudioFormat
    let sourceSampleRate: Double
    let sourceFrames: AVAudioFramePosition

    private let file: AVAudioFile
    private let converter: AVAudioConverter?
    private let inputBuffer: AVAudioPCMBuffer
    private var inputExhausted = false
    private var readError: Error?
    private(set) var isFinished = false

    init(url: URL, sampleRate: Double, chunkFrames: AVAudioFrameCount = 8_192) throws {
        file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let inputFormat = file.processingFormat
        sourceSampleRate = inputFormat.sampleRate
        sourceFrames = file.length

        guard let output = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else { throw FinalizerError.unsupportedFormat("mono \(sampleRate) Hz") }
        outputFormat = output

        if abs(inputFormat.sampleRate - sampleRate) < 0.5 && inputFormat.channelCount == 1 {
            converter = nil
        } else {
            guard let made = AVAudioConverter(from: inputFormat, to: output) else {
                throw FinalizerError.unsupportedFormat(inputFormat.description)
            }
            made.downmix = true
            made.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            converter = made
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: chunkFrames) else {
            throw FinalizerError.unsupportedFormat(inputFormat.description)
        }
        inputBuffer = buffer
    }

    /// Fills `buffer` (which must use `outputFormat`) up to its capacity.
    /// Returns the number of frames read; 0 means the end of the file.
    func read(into buffer: AVAudioPCMBuffer) throws -> AVAudioFrameCount {
        buffer.frameLength = 0
        if isFinished { return 0 }

        guard let converter else {
            let remaining = file.length - file.framePosition
            guard remaining > 0 else {
                isFinished = true
                return 0
            }
            let count = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), remaining))
            try file.read(into: buffer, frameCount: count)
            if buffer.frameLength == 0 { isFinished = true }
            return buffer.frameLength
        }

        var conversionError: NSError?
        let status = converter.convert(to: buffer, error: &conversionError) { [self] _, inputStatus in
            if inputExhausted {
                inputStatus.pointee = .endOfStream
                return nil
            }
            let remaining = file.length - file.framePosition
            guard remaining > 0 else {
                inputExhausted = true
                inputStatus.pointee = .endOfStream
                return nil
            }
            do {
                let count = AVAudioFrameCount(min(AVAudioFramePosition(inputBuffer.frameCapacity), remaining))
                try file.read(into: inputBuffer, frameCount: count)
            } catch {
                readError = error
                inputExhausted = true
                inputStatus.pointee = .endOfStream
                return nil
            }
            guard inputBuffer.frameLength > 0 else {
                inputExhausted = true
                inputStatus.pointee = .endOfStream
                return nil
            }
            inputStatus.pointee = .haveData
            return inputBuffer
        }

        if let readError { throw readError }
        switch status {
        case .error:
            throw conversionError ?? FinalizerError.conversionFailed
        case .endOfStream:
            isFinished = true
        case .inputRanDry:
            // Our input block never answers "no data now", so this only happens at the end.
            if inputExhausted { isFinished = true }
        default:
            break
        }
        return buffer.frameLength
    }
}
