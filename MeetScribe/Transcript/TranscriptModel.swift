import Foundation

/// Who is speaking: the microphone track is the user, the meeting-audio track is
/// everyone else.
enum SpeakerRole: String, Codable, Sendable {
    case me
    case others
}

/// One recognised sentence or phrase, timed from the start of the recording.
struct TranscriptSegment: Codable, Sendable, Equatable {
    var role: SpeakerRole
    var speaker: String
    var start: Double
    var end: Double
    var text: String
}

/// Consecutive segments of one speaker, shown as one paragraph.
struct TranscriptTurn: Codable, Sendable, Equatable {
    var role: SpeakerRole
    var speaker: String
    var start: Double
    var end: Double
    var text: String
}

/// Contents of `transcript.json` (read by the MeetScribe connector for Claude).
struct TranscriptDocument: Codable, Sendable, Equatable {
    var schemaVersion = 1
    var meetingID: UUID
    var title: String
    var startedAt: Date
    var duration: Double?
    /// Locale identifier, e.g. "en_IN".
    var language: String
    var engine: String
    var myName: String
    var othersName: String
    var participants: [String]
    var turns: [TranscriptTurn]
    var segments: [TranscriptSegment]
    var removedEchoLines: Int
    var correctedNames: Int
    var createdAt: Date
    /// Problems that did not stop the transcript (e.g. one track could not be read).
    var notes: [String]? = nil

    var wordCount: Int {
        turns.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
    }
}

enum TranscriptFiles {
    static let markdown = "transcript.md"
    static let json = "transcript.json"
}

extension StoredSession {
    var transcriptStatus: TranscriptStatus? { metadata.transcript?.status }

    /// The transcript, whenever one has been written: it stays readable while a new
    /// run is queued or running and after a new run fails.
    var transcriptMarkdownURL: URL? {
        guard metadata.transcript != nil else { return nil }
        let url = folder.appendingPathComponent(metadata.transcript?.markdownFile ?? TranscriptFiles.markdown)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var transcriptJSONURL: URL? {
        guard metadata.transcript != nil else { return nil }
        let url = folder.appendingPathComponent(metadata.transcript?.jsonFile ?? TranscriptFiles.json)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Audio to transcribe for one track: the saved .m4a, or the raw .caf of a
    /// recording whose save did not finish.
    func audioFile(for kind: TrackKind) -> URL? {
        for name in [kind.finalFileName, kind.rawFileName] {
            let url = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }
}
