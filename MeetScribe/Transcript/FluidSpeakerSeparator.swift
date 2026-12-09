import AVFAudio
import CryptoKit
import FluidAudio
import Foundation

/// Tells the voices on a track apart with the pyannote speaker models (converted to
/// Core ML by Fluid Inference), entirely on this Mac.
///
/// The models ship inside the app (`SpeakerModels`, 25 files, hashes in
/// `models.sha256`). They are copied to the app's support folder and checked against
/// the hashes before every use; the library is never allowed to download anything
/// (its registry address is pointed at a closed local port), and a damaged copy is
/// replaced from the app, never fetched.
struct FluidSpeakerSeparator: SpeakerSeparating {
    enum Failure: LocalizedError {
        case modelsMissing, modelsDamaged, tooLong, unreadable(String)
        var errorDescription: String? {
            switch self {
            case .modelsMissing: "the speaker models are missing from the app"
            case .modelsDamaged: "the speaker models did not pass their check"
            case .tooLong: "the recording is longer than 4 hours"
            case .unreadable(let why): "the audio could not be read: \(why)"
            }
        }
    }

    static let sampleRate = 16_000.0
    static let maxSeconds = 4.0 * 3600

    func spans(for audioFile: URL) async throws -> [SpeakerSpan] {
        let directory = try await Self.preparedModels()
        let samples = try Self.samples16k(of: audioFile)
        try Task.checkCancellation()

        // Never let the library reach the network, whatever happens.
        ModelRegistry.baseURL = "http://127.0.0.1:9"
        let models = try await OfflineDiarizerModels.load(from: directory)
        let manager = OfflineDiarizerManager()
        manager.initialize(models: models)
        let result = try await manager.process(audio: samples)
        try Task.checkCancellation()

        // Number the voices in the order they first speak.
        var order: [String: Int] = [:]
        var spans: [SpeakerSpan] = []
        for segment in result.segments.sorted(by: { $0.startTimeSeconds < $1.startTimeSeconds }) {
            let number = order[segment.speakerId] ?? { let n = order.count + 1; order[segment.speakerId] = n; return n }()
            spans.append(SpeakerSpan(start: Double(segment.startTimeSeconds), end: Double(segment.endTimeSeconds), speaker: number))
        }
        return spans
    }

    // MARK: Models

    private static let checkedOnce = OSAllocatedChecked()

    /// The folder holding `speaker-diarization/`, verified against the bundled hashes.
    static func preparedModels() async throws -> URL {
        guard let bundled = Bundle.main.resourceURL?.appendingPathComponent("SpeakerModels", isDirectory: true),
              FileManager.default.fileExists(atPath: bundled.appendingPathComponent("models.sha256").path)
        else { throw Failure.modelsMissing }
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("MeetScribe/SpeakerModels", isDirectory: true)
        if checkedOnce.isVerified(support) { return support }

        let manifest = try Self.manifest(at: bundled.appendingPathComponent("models.sha256"))
        if !verify(manifest, in: support) {
            try? FileManager.default.removeItem(at: support)
            try FileManager.default.createDirectory(at: support.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: bundled.appendingPathComponent("speaker-diarization"), to: support.appendingPathComponent("speaker-diarization"))
            guard verify(manifest, in: support) else { throw Failure.modelsDamaged }
        }
        checkedOnce.markVerified(support)
        return support
    }

    /// Lines "<sha256>  <size>  <path inside the models folder>".
    static func manifest(at url: URL) throws -> [(hash: String, path: String)] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, parts[0].count == 64, !line.hasPrefix("#") else { return nil }
            return (String(parts[0]), String(parts[2]))
        }
    }

    static func verify(_ manifest: [(hash: String, path: String)], in folder: URL) -> Bool {
        guard !manifest.isEmpty else { return false }
        for entry in manifest {
            guard sha256(of: folder.appendingPathComponent(entry.path)) == entry.hash else { return false }
        }
        return true
    }

    static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try? handle.read(upToCount: 4 << 20), !data.isEmpty { hasher.update(data: data) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Audio

    /// The track as 16 kHz mono samples.
    static func samples16k(of url: URL) throws -> [Float] {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw Failure.unreadable(error.localizedDescription) }
        guard Double(file.length) / file.processingFormat.sampleRate <= maxSeconds else { throw Failure.tooLong }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1 << 16)
        else { throw Failure.unreadable("unsupported format") }
        var out: [Float] = []
        out.reserveCapacity(Int(Double(file.length) * sampleRate / file.processingFormat.sampleRate) + 1024)
        while file.framePosition < file.length {
            try file.read(into: input, frameCount: 1 << 16)
            if input.frameLength == 0 { break }
            let capacity = AVAudioFrameCount(Double(input.frameLength) * sampleRate / file.processingFormat.sampleRate) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { throw Failure.unreadable("out of memory") }
            var supplied = false
            var error: NSError?
            converter.convert(to: converted, error: &error) { _, status in
                if supplied { status.pointee = .noDataNow; return nil }
                supplied = true
                status.pointee = .haveData
                return input
            }
            if let error { throw Failure.unreadable(error.localizedDescription) }
            if let channel = converted.floatChannelData?[0] {
                out += UnsafeBufferPointer(start: channel, count: Int(converted.frameLength))
            }
        }
        return out
    }
}

/// Remembers which model folder was verified in this run.
private final class OSAllocatedChecked: @unchecked Sendable {
    private let lock = NSLock()
    private var verified: URL?
    func isVerified(_ url: URL) -> Bool { lock.withLock { verified == url } }
    func markVerified(_ url: URL) { lock.withLock { verified = url } }
}
