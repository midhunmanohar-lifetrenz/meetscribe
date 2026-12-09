import Foundation

/// The two tracks of a recording. They are kept separate so that Phase 2
/// (transcription) can label the microphone as "me" and the system audio as "them".
enum TrackKind: String, Codable, Sendable, CaseIterable {
    case system
    case mic

    /// Uncompressed PCM written while recording (crash tolerant, deleted after finalising).
    var rawFileName: String { "\(rawValue).caf" }
    /// Compressed AAC written when the recording is finalised.
    var finalFileName: String { "\(rawValue).m4a" }

    var displayName: String {
        switch self {
        case .system: "Meeting audio"
        case .mic: "Microphone"
        }
    }
}

enum SessionStatus: String, Codable, Sendable {
    /// Capture in progress. Seen on disk after a crash or forced quit.
    case recording
    /// Encoding in progress. Seen on disk if the app died while saving.
    case finalizing
    /// Final .m4a files are written.
    case ready
    /// Final files were rebuilt on a later launch from the raw .caf files.
    case recovered
    /// Finalising failed; the raw .caf files are kept for a retry.
    case failed
    /// Stopped before any audio arrived: there is nothing to save or retry.
    case empty

    var isIncomplete: Bool { self == .recording || self == .finalizing }
}

struct TrackMetadata: Codable, Sendable, Equatable {
    var kind: TrackKind
    var rawFile: String
    var finalFile: String?
    /// Sample rate of the raw .caf (0 until the first buffer arrives).
    var sampleRate: Double
    /// Frames in the raw .caf, including inserted silence.
    var frames: Int64
    /// Frames of silence inserted to keep the track aligned with wall-clock time
    /// (for example while no audio device was delivering buffers).
    var paddedFrames: Int64
    /// Highest absolute sample value seen (0 = completely silent track).
    var peak: Float
    /// Device or source name, for diagnostics.
    var source: String?

    var duration: Double { sampleRate > 0 ? Double(frames) / sampleRate : 0 }

    init(kind: TrackKind, source: String? = nil) {
        self.kind = kind
        self.rawFile = kind.rawFileName
        self.finalFile = nil
        self.sampleRate = 0
        self.frames = 0
        self.paddedFrames = 0
        self.peak = 0
        self.source = source
    }
}

enum TranscriptStatus: String, Codable, Sendable {
    /// Waiting in the transcription queue.
    case pending
    /// Being transcribed (also seen on disk if the app stopped mid-way).
    case running
    case ready
    case failed
}

/// What session.json records about a recording's transcript.
struct TranscriptInfo: Codable, Sendable, Equatable {
    var status: TranscriptStatus
    /// Locale identifier of the transcript on disk, e.g. "en_IN" (before the first
    /// successful run: the language asked for).
    var language: String
    /// Language of a run that is queued, running or failed; nil once a run succeeds.
    /// Kept apart from `language` so a failed re-run in another language does not
    /// mislabel the transcript that is still on disk.
    var requestedLanguage: String?
    var engine: String?
    var markdownFile: String?
    var jsonFile: String?
    var updatedAt: Date?
    var error: String?
    var turns: Int?
    var words: Int?
    /// Microphone lines dropped or trimmed because they repeated the meeting audio (speakers).
    var removedEchoLines: Int?
    /// A problem that did not stop the transcript (e.g. one track could not be read).
    var note: String?
}

/// One pause of a recording, in seconds from its start (`end` is nil while paused).
struct PauseInterval: Codable, Sendable, Equatable {
    var start: Double
    var end: Double?
}

/// Contents of `session.json` inside every recording folder. Later phases add
/// fields here, so new fields are optional and readers tolerate missing keys.
struct SessionMetadata: Codable, Sendable, Equatable, Identifiable {
    var schemaVersion: Int = 1
    var id: UUID
    var title: String
    var startedAt: Date
    var endedAt: Date?
    var status: SessionStatus
    /// Human readable description of what was captured, e.g. "All system audio".
    var captureSource: String
    var tappedBundleIDs: [String]
    var microphoneEnabled: Bool
    var tracks: [TrackMetadata]
    /// Mixed file (meeting + microphone) for listening, relative to the folder.
    var mixedFile: String?
    /// Length of the recording in seconds once finalised.
    var duration: Double?
    var warnings: [String]
    var appVersion: String

    // Added in Phase 2. Optional, so session.json files written before them still load.

    /// Names of the other participants, as typed by the user (used to label the
    /// meeting audio in a 1-to-1 call and as spelling hints for the transcriber).
    var participants: [String]?
    var transcript: TranscriptInfo?
    /// The user clicked "Send to Claude": the MeetScribe connector may show this
    /// meeting to Claude.
    var sharedWithClaude: Bool?
    var sharedAt: Date?
    /// Why the last save was incomplete; replaced by every save, cleared by a full one
    /// (kept apart from `warnings`, which describe the recording itself).
    var saveProblems: [String]?
    /// Transcript language chosen when the recording started (locale identifier, e.g.
    /// "en_IN" or "mul_IN"); the first transcript uses it.
    var language: String?
    /// Times the recording was paused, in seconds from `startedAt`. The saved audio
    /// leaves these parts out, so `duration` is shorter than `endedAt - startedAt` (not for a recovered
    /// recording, whose `endedAt` is worked out from the audio that was saved).
    var pauses: [PauseInterval]?

    var isSharedWithClaude: Bool { sharedWithClaude == true }

    init(
        id: UUID = UUID(),
        title: String,
        startedAt: Date,
        captureSource: String,
        tappedBundleIDs: [String] = [],
        microphoneEnabled: Bool,
        tracks: [TrackMetadata],
        appVersion: String,
        participants: [String]? = nil
    ) {
        self.participants = participants
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = nil
        self.status = .recording
        self.captureSource = captureSource
        self.tappedBundleIDs = tappedBundleIDs
        self.microphoneEnabled = microphoneEnabled
        self.tracks = tracks
        self.mixedFile = nil
        self.duration = nil
        self.warnings = []
        self.appVersion = appVersion
    }

    func track(_ kind: TrackKind) -> TrackMetadata? {
        tracks.first { $0.kind == kind }
    }

    mutating func updateTrack(_ kind: TrackKind, _ change: (inout TrackMetadata) -> Void) {
        guard let index = tracks.firstIndex(where: { $0.kind == kind }) else { return }
        change(&tracks[index])
    }
}
