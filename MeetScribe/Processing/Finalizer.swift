import AVFAudio
import Foundation

enum FinalizerError: LocalizedError, Equatable {
    case nothingToFinalize([String])
    case unsupportedFormat(String)
    case conversionFailed
    case encoderUnavailable(String)
    case outputInvalid(String)

    var errorDescription: String? {
        switch self {
        case .nothingToFinalize(let reasons):
            reasons.isEmpty ? "No audio was recorded." : "Nothing could be saved. " + reasons.joined(separator: " ")
        case .unsupportedFormat(let format):
            "Unsupported audio format: \(format)"
        case .conversionFailed:
            "Audio conversion failed."
        case .encoderUnavailable(let detail):
            "Could not create the AAC file: \(detail)"
        case .outputInvalid(let file):
            "The saved file \(file) could not be read back."
        }
    }
}

/// Turns the raw .caf tracks of a finished (or crashed) recording into compressed
/// files:
///
///     system.m4a   meeting audio only   (AAC mono)
///     mic.m4a      your microphone only (AAC mono)
///     meeting.m4a  both mixed, for listening
///
/// Finalize never deletes raw audio itself: FinalizeJob first records the outcome in
/// session.json and only then calls `deleteRawFiles`, so a crash at any point leaves a
/// folder that the next launch can finish. Outputs that already exist (from a save
/// that was interrupted after encoding) are reused instead of failing.
enum Finalizer {
    static let mixedFileName = "meeting.m4a"

    struct TrackResult: Sendable, Equatable {
        var finalFile: String
        var sampleRate: Double
        var frames: Int64
        var duration: Double { sampleRate > 0 ? Double(frames) / sampleRate : 0 }
    }

    struct Result: Sendable, Equatable {
        var tracks: [TrackKind: TrackResult]
        var mixedFile: String?
        var duration: Double
        /// Informational, e.g. a track was repaired after a crash.
        var notes: [String]
        /// Anything that makes the save incomplete. Raw audio must then be kept.
        var failures: [String]
        /// Raw files holding audio; delete them (deleteRawFiles) once the session is
        /// recorded as complete.
        var rawFiles: [URL]

        var isComplete: Bool { failures.isEmpty && mixedFile != nil }
    }

    static func finalize(folder: URL) throws -> Result {
        let fileManager = FileManager.default
        var notes: [String] = []
        var failures: [String] = []
        var results: [TrackKind: TrackResult] = [:]
        var mixSources: [URL] = []
        var rawFiles: [URL] = []

        for kind in TrackKind.allCases {
            let raw = folder.appendingPathComponent(kind.rawFileName)
            let output = folder.appendingPathComponent(kind.finalFileName)

            guard fileManager.fileExists(atPath: raw.path) else {
                // Encoded by an earlier, interrupted save: keep using it.
                if let adopted = existingOutput(output) {
                    results[kind] = adopted
                    mixSources.append(output)
                }
                continue
            }

            let length: AVAudioFramePosition
            do {
                if case .repaired = try CAFRepair.repairIfNeeded(url: raw) {
                    notes.append("\(kind.displayName) track was recovered after an unexpected stop.")
                }
                length = try AVAudioFile(forReading: raw).length
            } catch {
                failures.append("\(kind.displayName) track could not be read: \(error.localizedDescription)")
                continue
            }
            guard length > 0 else {
                // Opened but nothing was ever written: nothing to keep.
                try? fileManager.removeItem(at: raw)
                continue
            }
            rawFiles.append(raw)
            do {
                results[kind] = try encode(input: raw, output: output)
                mixSources.append(raw)
            } catch {
                try? fileManager.removeItem(at: output)  // never leave a truncated file behind
                failures.append("\(kind.displayName) track could not be saved: \(error.localizedDescription)")
            }
        }

        guard !results.isEmpty else {
            throw FinalizerError.nothingToFinalize(failures)
        }

        var mixedFile: String?
        let mixedURL = folder.appendingPathComponent(mixedFileName)
        do {
            if rawFiles.isEmpty, mixSources.count == results.count, existingOutput(mixedURL) != nil {
                // Everything was already saved before an interruption, the mix included.
            } else if mixSources.count >= 2 {
                try mix(inputs: mixSources, output: mixedURL)
            } else if let only = results.values.first {
                try? fileManager.removeItem(at: mixedURL)
                try fileManager.copyItem(at: folder.appendingPathComponent(only.finalFile), to: mixedURL)
            }
            try verifyReadable(mixedURL)
            mixedFile = mixedFileName
        } catch {
            try? fileManager.removeItem(at: mixedURL)
            failures.append("The mixed meeting.m4a could not be saved: \(error.localizedDescription)")
        }

        let duration = results.values.map(\.duration).max() ?? 0
        return Result(tracks: results, mixedFile: mixedFile, duration: duration, notes: notes, failures: failures, rawFiles: rawFiles)
    }

    static func deleteRawFiles(_ files: [URL]) {
        for file in files {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// A readable output from an earlier save, described as a TrackResult.
    static func existingOutput(_ url: URL) -> TrackResult? {
        guard FileManager.default.fileExists(atPath: url.path),
              let file = try? AVAudioFile(forReading: url),
              file.length > 0
        else { return nil }
        return TrackResult(finalFile: url.lastPathComponent, sampleRate: file.processingFormat.sampleRate, frames: file.length)
    }

    /// Encodes one raw track to AAC mono, keeping its sample rate when AAC supports it.
    static func encode(input: URL, output: URL) throws -> TrackResult {
        let probe = try AVAudioFile(forReading: input)
        let rate = AudioMath.aacSampleRate(for: probe.processingFormat.sampleRate)
        let reader = try ResamplingReader(url: input, sampleRate: rate)

        var frames: Int64 = 0
        do {
            let writer = try makeAACFile(url: output, sampleRate: rate)
            defer { close(writer) }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: reader.outputFormat, frameCapacity: 16_384) else {
                throw FinalizerError.conversionFailed
            }
            while try reader.read(into: buffer) > 0 {
                try writer.write(from: buffer)
                frames += Int64(buffer.frameLength)
            }
        }
        try verifyReadable(output)
        return TrackResult(finalFile: output.lastPathComponent, sampleRate: rate, frames: frames)
    }

    /// Mixes several raw tracks (all aligned to the same session start) into one AAC file.
    @discardableResult
    static func mix(inputs: [URL], output: URL, sampleRate: Double = 48_000) throws -> Int64 {
        let readers = try inputs.map { try ResamplingReader(url: $0, sampleRate: sampleRate) }
        guard let format = readers.first?.outputFormat else { throw FinalizerError.nothingToFinalize([]) }

        let chunk: AVAudioFrameCount = 16_384
        guard let mixBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
              let mixData = mixBuffer.floatChannelData?[0]
        else { throw FinalizerError.conversionFailed }
        let scratch = try readers.map { _ -> AVAudioPCMBuffer in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
                throw FinalizerError.conversionFailed
            }
            return buffer
        }

        var frames: Int64 = 0
        let writer = try makeAACFile(url: output, sampleRate: sampleRate)
        defer { close(writer) }

        while true {
            mixData.initialize(repeating: 0, count: Int(chunk))
            var longest: AVAudioFrameCount = 0
            for (index, reader) in readers.enumerated() {
                let count = try reader.read(into: scratch[index])
                guard count > 0, let source = scratch[index].floatChannelData?[0] else { continue }
                for frame in 0..<Int(count) {
                    mixData[frame] += source[frame]
                }
                longest = max(longest, count)
            }
            guard longest > 0 else { break }
            for frame in 0..<Int(longest) {
                mixData[frame] = AudioMath.softLimit(mixData[frame])
            }
            mixBuffer.frameLength = longest
            try writer.write(from: mixBuffer)
            frames += Int64(longest)
        }
        return frames
    }

    // MARK: - Helpers

    /// AAC mono writer. Falls back through lower bit rates if the encoder refuses one
    /// for the given sample rate.
    static func makeAACFile(url: URL, sampleRate: Double) throws -> AVAudioFile {
        let bitRates: [Int?] = sampleRate >= 32_000 ? [64_000, 48_000, nil] : [32_000, 24_000, nil]
        var lastError: Error?
        for bitRate in bitRates {
            try? FileManager.default.removeItem(at: url)
            var settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
            ]
            if let bitRate { settings[AVEncoderBitRateKey] = bitRate }
            do {
                return try AVAudioFile(
                    forWriting: url,
                    settings: settings,
                    commonFormat: .pcmFormatFloat32,
                    interleaved: false
                )
            } catch {
                lastError = error
            }
        }
        throw FinalizerError.encoderUnavailable(lastError?.localizedDescription ?? "unknown error")
    }

    static func close(_ file: AVAudioFile) {
        if #available(macOS 15.0, *) {
            file.close()
        }
    }

    static func verifyReadable(_ url: URL) throws {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else {
            throw FinalizerError.outputInvalid(url.lastPathComponent)
        }
    }
}
