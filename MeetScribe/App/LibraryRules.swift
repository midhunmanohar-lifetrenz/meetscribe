import Foundation

/// What a recording row shows about its transcript.
enum TranscriptState: Equatable, Sendable {
    case none
    case queued
    /// Downloading the speech model for the language (first use of a language only).
    case downloading(Double)
    case running(Double)
    case ready
    case failed(String?)

    var isWorking: Bool {
        switch self {
        case .queued, .downloading, .running: true
        case .none, .ready, .failed: false
        }
    }
}

/// The app's decisions about recordings, free of UI and system calls so the unit
/// tests can check them. AppModel supplies the live state.
enum LibraryRules {
    /// How many recordings the panel lists before "Show all".
    static let recentCount = 6

    /// "Vandha, Arun" -> ["Vandha", "Arun"] (trimmed, no duplicates).
    static func parseNames(_ text: String) -> [String] {
        var seen = Set<String>()
        return text
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func transcriptState(
        metadata: SessionMetadata,
        hasTranscriptFile: Bool,
        progress: TranscribeJob.Progress?,
        queued: Bool,
        transcriptionAvailable: Bool
    ) -> TranscriptState {
        switch progress {
        case .downloading(let fraction)?: return .downloading(fraction)
        case .transcribing(let fraction)?: return .running(fraction)
        case nil: break
        }
        if queued { return .queued }
        switch metadata.transcript?.status {
        case .ready?:
            return hasTranscriptFile ? .ready : .none
        case .failed?:
            return .failed(metadata.transcript?.error)
        case .running?, .pending?:
            // Interrupted by a quit; it is queued again at launch when transcription works.
            if transcriptionAvailable { return .queued }
            return hasTranscriptFile ? .ready : .none
        case nil:
            return .none
        }
    }

    /// The newest recordings, plus any older one whose save failed (so its Retry
    /// button stays reachable).
    static func recent(_ all: [StoredSession], count: Int = recentCount) -> [StoredSession] {
        Array(all.prefix(count)) + all.dropFirst(count).filter { $0.metadata.status == .failed }
    }

    /// Recordings whose title (or date, e.g. "3 Dec" or "2026-12-03") contains `query`.
    static func search(_ all: [StoredSession], query: String) -> [StoredSession] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return all }
        return all.filter { stored in
            let metadata = stored.metadata
            if metadata.title.localizedCaseInsensitiveContains(needle) { return true }
            if (metadata.participants ?? []).contains(where: { $0.localizedCaseInsensitiveContains(needle) }) { return true }
            return dateTexts(metadata.startedAt).contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }

    private static func dateTexts(_ date: Date) -> [String] {
        let iso = DateFormatter()
        iso.locale = Locale(identifier: "en_US_POSIX")
        iso.dateFormat = "yyyy-MM-dd"
        let short = DateFormatter()
        short.locale = Locale(identifier: "en_US_POSIX")
        short.dateFormat = "d MMM yyyy"
        return [iso.string(from: date), short.string(from: date), date.formatted(date: .abbreviated, time: .omitted)]
    }

    /// The recording a `meetscribe://transcribe` command means: nil or "latest" is the
    /// newest recording whatever its state, then an id, then an exact title, then the
    /// newest title containing the text.
    static func resolve(_ reference: String?, in sessions: [StoredSession]) -> StoredSession? {
        let trimmed = reference?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed.lowercased() == "latest" { return sessions.first }
        if let id = UUID(uuidString: trimmed) { return sessions.first { $0.id == id } }
        if let exact = sessions.first(where: { $0.metadata.title.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
            return exact
        }
        return sessions.first { $0.metadata.title.localizedCaseInsensitiveContains(trimmed) }
    }

    /// What to do when asked to transcribe a recording.
    enum TranscribeDecision: Equatable, Sendable {
        case transcribe
        /// Still recording or saving: transcribe once it is saved.
        case afterSave
        case alreadyQueued
        /// Has a transcript; pass force (or a language) to redo it.
        case alreadyTranscribed
        /// Stopped before any audio arrived, or saving failed without audio.
        case nothingToTranscribe
    }

    static func transcribeDecision(
        metadata: SessionMetadata,
        hasTranscriptFile: Bool,
        isRecordingOrSaving: Bool,
        isQueuedOrRunning: Bool,
        force: Bool
    ) -> TranscribeDecision {
        if isQueuedOrRunning { return .alreadyQueued }
        if isRecordingOrSaving || metadata.status.isIncomplete { return .afterSave }
        if metadata.status == .empty { return .nothingToTranscribe }
        if hasTranscriptFile && !force { return .alreadyTranscribed }
        return .transcribe
    }
}
