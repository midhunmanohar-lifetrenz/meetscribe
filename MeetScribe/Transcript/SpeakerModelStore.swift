import CryptoKit
import Foundation

/// The speaker models ship inside the app with a list of their SHA-256 hashes
/// (`models.sha256`). They are copied to the app's support folder and checked against the
/// hashes before every use; a missing or damaged copy is replaced from the app, never
/// downloaded.
enum SpeakerModelStore {
    enum Failure: LocalizedError, Equatable {
        case missing, damaged
        var errorDescription: String? {
            switch self {
            case .missing: "the speaker models are missing from the app"
            case .damaged: "the speaker models did not pass their check"
            }
        }
    }

    /// Name of the folder the models live in (inside the app and inside the support folder).
    static let folderName = "speaker-diarization"

    /// Makes `support` hold a verified copy of the bundled models and returns it.
    /// `bundled` is the app's `SpeakerModels` folder.
    @discardableResult
    static func prepare(bundled: URL, support: URL) throws -> URL {
        let fm = FileManager.default
        let manifestURL = bundled.appendingPathComponent("models.sha256")
        guard fm.fileExists(atPath: manifestURL.path),
              fm.fileExists(atPath: bundled.appendingPathComponent(folderName).path)
        else { throw Failure.missing }
        let manifest = try manifest(at: manifestURL)
        if verify(manifest, in: support) { return support }

        try? fm.removeItem(at: support)
        // The support folder itself must exist before the models are copied into it.
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try fm.copyItem(at: bundled.appendingPathComponent(folderName), to: support.appendingPathComponent(folderName))
        guard verify(manifest, in: support) else { throw Failure.damaged }
        return support
    }

    /// Lines "<sha256>  <size>  <path inside the models folder>".
    static func manifest(at url: URL) throws -> [(hash: String, path: String)] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, parts[0].count == 64, !line.hasPrefix("#") else { return nil }
            // The columns are separated by two spaces; the path is what follows them.
            return (String(parts[0]), String(parts[2]).trimmingCharacters(in: .whitespaces))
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
}
