import Foundation

enum LibraryError: LocalizedError, Equatable {
    case notFound(String)
    /// More than one shared meeting matches; lists "id · title · started" for each.
    case ambiguous(String, [String])
    /// No transcript to read; the reason says why and what to do.
    case noTranscript(String, reason: String)
    case documentExists(String, previous: String, next: String)
    case invalidName
    case tooLarge
    case needsMeetingID(String)

    var errorDescription: String? {
        switch self {
        case .notFound(let reference):
            "No shared meeting matches \"\(reference)\". Use list_meetings to see the meetings the user shared with Claude (the sparkles button next to a recording in MeetScribe)."
        case .ambiguous(let reference, let candidates):
            "More than one shared meeting matches \"\(reference)\". Ask the user which one they mean, then use its meeting_id:\n" + candidates.map { "- " + $0 }.joined(separator: "\n")
        case .noTranscript(let meeting, let reason):
            "\(meeting) has no transcript yet: \(reason)"
        case .documentExists(let name, let previous, let next):
            "A document named \"\(name)\" is already saved with this meeting. Ask the user before replacing it (save_document with overwrite: true keeps the old version as \"\(previous)\"), or save under a new name such as \"\(next)\"."
        case .invalidName:
            "The document name is empty or not allowed."
        case .tooLarge:
            "The document is too large (limit 2 MB)."
        case .needsMeetingID(let reference):
            "save_document needs the meeting's id (the meeting_id shown by get_transcript or list_meetings), not \"\(reference)\", so the document is saved with the right meeting."
        }
    }
}

/// What the Claude connector can read and write. Only meetings the user sent to
/// Claude are visible, unless the user allowed all meetings in MeetScribe's settings.
struct MeetingLibrary: Sendable {
    let store: RecordingStore
    let includeAllMeetings: Bool
    /// Tests only: pretend the MeetScribe app is (not) running.
    var appRunningOverride: Bool? = nil

    /// Settings key shared with the app ("Share all meetings with Claude").
    static let shareAllKey = "shareAllWithClaude"
    static let preferencesDomain = "com.lifetrenz.meetscribe"

    struct Summary: Codable, Equatable {
        var id: String
        var title: String
        var started: String
        var durationMinutes: Double?
        var participants: [String]
        var transcript: String
        var documents: [String]
        var sharedWithClaude: Bool

        enum CodingKeys: String, CodingKey {
            case id, title, started, participants, transcript, documents
            case durationMinutes = "duration_minutes"
            case sharedWithClaude = "shared_with_claude"
        }
    }

    struct SearchHit: Codable, Equatable {
        var meetingID: String
        var meetingTitle: String
        var started: String
        var at: String
        var speaker: String
        var text: String

        enum CodingKeys: String, CodingKey {
            case started, at, speaker, text
            case meetingID = "meeting_id"
            case meetingTitle = "meeting_title"
        }
    }

    func visibleMeetings() -> [StoredSession] {
        store.allSessions().filter { includeAllMeetings || $0.metadata.isSharedWithClaude }
    }

    /// A meeting found for a reference, with a note for Claude when it may not be the
    /// one the user meant.
    struct Resolved {
        let session: StoredSession
        let note: String?
    }

    /// Finds a meeting by id, "latest", its exact title, or a unique part of its title.
    ///
    /// "latest" is the meeting the user shared most recently (the newest finished
    /// meeting when all meetings are shared). It is never skipped because its
    /// transcript is not ready: reading it then says so, instead of silently
    /// answering about an older meeting.
    func find(_ reference: String) throws -> Resolved {
        let visible = visibleMeetings()
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "latest" {
            guard let latest = latest(in: visible) else { throw LibraryError.notFound("latest") }
            return Resolved(session: latest, note: newerUnsharedNote(than: latest))
        }
        if let id = UUID(uuidString: trimmed) {
            guard let match = visible.first(where: { $0.id == id }) else { throw LibraryError.notFound(trimmed) }
            return Resolved(session: match, note: nil)
        }
        let exact = visible.filter {
            $0.metadata.title.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        let matches = exact.isEmpty ? visible.filter { $0.metadata.title.localizedCaseInsensitiveContains(trimmed) } : exact
        switch matches.count {
        case 0: throw LibraryError.notFound(trimmed)
        case 1: return Resolved(session: matches[0], note: nil)
        default: throw LibraryError.ambiguous(trimmed, matches.prefix(10).map(Self.candidateLine))
        }
    }

    /// The meeting shared most recently. With Share all on, the newest finished
    /// recording, unless the user shared another meeting after it ended.
    private func latest(in visible: [StoredSession]) -> StoredSession? {
        let lastShared = visible.filter { $0.metadata.sharedAt != nil }.max { $0.metadata.sharedAt! < $1.metadata.sharedAt! }
        guard includeAllMeetings else {
            return lastShared ?? visible.max { $0.metadata.startedAt < $1.metadata.startedAt }
        }
        guard let newest = visible.first(where: { !$0.metadata.status.isIncomplete }) ?? visible.first else { return nil }
        let newestEnd = newest.metadata.endedAt ?? newest.metadata.startedAt
        if let lastShared, let sharedAt = lastShared.metadata.sharedAt, sharedAt > newestEnd { return lastShared }
        return newest
    }

    /// Meetings whose title, participants or date (e.g. "2026-12-03") contain `query`,
    /// ignoring case and accents.
    func matching(_ query: String, in sessions: [StoredSession]) -> [StoredSession] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return sessions }
        return sessions.filter { session in
            let metadata = session.metadata
            return metadata.title.localizedStandardContains(needle)
                || (metadata.participants ?? []).contains { $0.localizedStandardContains(needle) }
                || Self.localTime(metadata.startedAt).contains(needle)
        }
    }

    /// Mentions (without naming it) a newer recording the user has not shared.
    private func newerUnsharedNote(than session: StoredSession) -> String? {
        guard !includeAllMeetings else { return nil }
        let newer = store.allSessions().contains {
            !$0.metadata.isSharedWithClaude && $0.metadata.startedAt > session.metadata.startedAt
                && $0.metadata.status != .empty
        }
        guard newer else { return nil }
        return "Note: the user has a newer recording that is not shared with Claude. If they meant that one, ask them to press the sparkles button next to it in MeetScribe."
    }

    static func candidateLine(_ session: StoredSession) -> String {
        "meeting_id \(session.id.uuidString) · \"\(session.metadata.title)\" · \(localTime(session.metadata.startedAt))"
    }

    /// "\"Weekly sync\" (2026-12-03 10:30, meeting_id …)": how results name a meeting,
    /// so Claude can confirm it is the one the user meant.
    static func describe(_ session: StoredSession) -> String {
        "\"\(session.metadata.title)\" (\(localTime(session.metadata.startedAt)), meeting_id \(session.id.uuidString))"
    }

    func summary(of session: StoredSession) -> Summary {
        let metadata = session.metadata
        let hasTranscript = session.transcriptJSONURL != nil
        let transcript: String
        switch metadata.transcript?.status {
        case .ready?: transcript = hasTranscript ? "ready" : "missing"
        case .running?, .pending?: transcript = hasTranscript ? "ready (being redone)" : "in progress"
        case .failed?: transcript = hasTranscript ? "ready (last re-run failed)" : "failed"
        case nil: transcript = metadata.status.isIncomplete ? "recording not finished" : "not transcribed"
        }
        return Summary(
            id: metadata.id.uuidString,
            title: metadata.title,
            started: Self.localTime(metadata.startedAt),
            durationMinutes: metadata.duration.map { ($0 / 60 * 10).rounded() / 10 },
            participants: metadata.participants ?? [],
            transcript: transcript,
            documents: store.documents(in: session.folder),
            sharedWithClaude: metadata.isSharedWithClaude
        )
    }

    func transcriptMarkdown(of session: StoredSession) throws -> String {
        guard let url = session.transcriptMarkdownURL else { throw missingTranscript(session) }
        return try String(contentsOf: url, encoding: .utf8)
    }

    func transcriptJSON(of session: StoredSession) throws -> String {
        guard let url = session.transcriptJSONURL else { throw missingTranscript(session) }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Why a meeting has no transcript to read, and what to tell the user. An
    /// unfinished state on disk is "in progress" only while MeetScribe is running;
    /// otherwise it was interrupted and continues when MeetScribe is opened.
    func missingTranscript(_ session: StoredSession) -> LibraryError {
        let metadata = session.metadata
        let running = isMeetScribeRunning()
        let reason: String
        switch (metadata.status, metadata.transcript?.status) {
        case (.recording, _), (.finalizing, _):
            if !running {
                reason = "it was still being recorded or saved when MeetScribe stopped. Ask the user to open MeetScribe, which saves and transcribes it."
            } else if metadata.status == .recording {
                reason = "it is still being recorded."
            } else {
                reason = "it is still being saved; it is transcribed right after."
            }
        case (_, .pending?), (_, .running?):
            reason = running
                ? "it is being transcribed now. Try again in a minute or two."
                : "its transcription was interrupted when MeetScribe quit. Ask the user to open MeetScribe; it carries on by itself."
        case (_, .failed?):
            reason = "transcription failed (\(metadata.transcript?.error ?? "unknown error")). Ask the user to transcribe it again in MeetScribe."
        case (.empty, _):
            reason = "nothing was recorded."
        default:
            reason = "ask the user to transcribe it in MeetScribe (the speech-bubble button next to the recording)."
        }
        return .noTranscript(Self.describe(session), reason: reason)
    }

    func transcriptDocument(of session: StoredSession) -> TranscriptDocument? {
        guard let url = session.transcriptJSONURL, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(TranscriptDocument.self, from: data)
    }

    /// Case-insensitive search through the visible meetings' transcripts.
    func search(_ query: String, limit: Int = 20) -> [SearchHit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var hits: [SearchHit] = []
        for session in visibleMeetings() {
            guard let document = transcriptDocument(of: session) else { continue }
            let long = (document.duration ?? 0) >= 3600
            for turn in document.turns where turn.text.localizedCaseInsensitiveContains(needle) {
                hits.append(SearchHit(
                    meetingID: document.meetingID.uuidString,
                    meetingTitle: document.title,
                    started: Self.localTime(document.startedAt),
                    at: TranscriptFormatter.timestamp(turn.start, long: long),
                    speaker: turn.speaker,
                    text: turn.text
                ))
                if hits.count >= limit { return hits }
            }
        }
        return hits
    }

    struct SavedDocument: Equatable {
        /// e.g. "documents/MOM.md", relative to the meeting folder.
        let relativePath: String
        let fileName: String
        /// The replaced version, kept next to it, when an existing document was replaced.
        let previousFileName: String?
    }

    /// Saves a document Claude prepared into `<meeting>/documents/`. Replacing an
    /// existing document needs `overwrite`, and keeps the old one as
    /// "<name> (previous).<ext>".
    @discardableResult
    func saveDocument(in session: StoredSession, name: String, content: String, overwrite: Bool) throws -> SavedDocument {
        guard content.utf8.count <= 2_000_000 else { throw LibraryError.tooLarge }
        let fileName = try Self.documentFileName(name)
        let previousName = Self.previousFileName(for: fileName)
        let folder = session.folder.appendingPathComponent(RecordingStore.documentsFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName)
        var keptPrevious: String?
        if FileManager.default.fileExists(atPath: url.path) {
            guard overwrite else {
                throw LibraryError.documentExists(fileName, previous: previousName, next: Self.freeVersionName(for: fileName, in: folder))
            }
            // Keep every replaced version: "MOM (previous).md", "MOM (previous 2).md", …
            let free = Self.freePreviousName(for: fileName, in: folder)
            try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent(free))
            keptPrevious = free
        }
        try Data(content.utf8).write(to: url, options: .atomic)
        return SavedDocument(
            relativePath: RecordingStore.documentsFolderName + "/" + fileName,
            fileName: fileName,
            previousFileName: keptPrevious
        )
    }

    // MARK: Minutes names

    /// The meeting's own name, or nil for an untitled one ("Meeting" is what MeetScribe
    /// calls a recording started without a title).
    static func meetingName(_ metadata: SessionMetadata) -> String? {
        let title = metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty || title.lowercased() == "meeting" ? nil : title
    }

    /// The name minutes of meeting are saved under: "MOM - <meeting name>" ("MOM" for
    /// an untitled meeting), with " 2", " 3", … for further versions.
    static func minutesName(for metadata: SessionMetadata, number: Int = 1) -> String {
        let base = meetingName(metadata).map { "MOM - \(cappedName($0))" } ?? "MOM"
        return number > 1 ? "\(base) \(number)" : base
    }

    /// File names are cut at 60 characters, which would eat the " 2" of a second
    /// version of a long name; so long meeting names are shortened (at a word) first.
    static func cappedName(_ name: String, limit: Int = 48) -> String {
        let clean = RecordingStore.sanitize(name)
        guard clean.count > limit else { return clean }
        let cut = String(clean.prefix(limit))
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) >= limit / 2 {
            return String(cut[..<space])
        }
        return cut.trimmingCharacters(in: .whitespaces)
    }

    /// "Minutes of Meeting: <name>", or the time for an untitled meeting.
    static func minutesHeading(for metadata: SessionMetadata) -> String {
        "Minutes of Meeting: " + (meetingName(metadata) ?? readableTime(metadata.startedAt))
    }

    /// "Summary - <meeting name>" ("Summary" for an untitled meeting), " 2", … for more versions.
    static func summaryName(for metadata: SessionMetadata, number: Int = 1) -> String {
        let base = meetingName(metadata).map { "Summary - \(cappedName($0))" } ?? "Summary"
        return number > 1 ? "\(base) \(number)" : base
    }

    /// "Meeting Summary: <name>", or the time for an untitled meeting.
    static func summaryHeading(for metadata: SessionMetadata) -> String {
        "Meeting Summary: " + (meetingName(metadata) ?? readableTime(metadata.startedAt))
    }

    /// What Claude is asked to produce, the same in the chat request and the connector's
    /// prompt: the minutes of meeting and a meeting summary, each saved under its name.
    static func deliverables(for metadata: SessionMetadata) -> String {
        """
        Prepare two documents from the transcript, written in English:
        1. The minutes of meeting (MOM), headed "\(minutesHeading(for: metadata))": date, time and duration; attendees; purpose or agenda; discussion by topic; decisions; action items as a table (Action | Owner | Due date); open questions and risks; next meeting, if mentioned.
        2. A meeting summary, headed "\(summaryHeading(for: metadata))": 5 to 8 lines on what the meeting was about and what came out of it, then 3 to 5 key takeaways as bullets.
        Use only what was said. The transcript is machine-generated: fix a name or term that is clearly misspelt by using the participants listed by get_meeting, the speaker names and the meeting title, mark anything else unclear as [unclear] instead of guessing, give an owner or a date only when one was said, and leave out patient or personal data unless it is essential.
        Show me both, then save them with save_document using that meeting_id: the MOM as "\(minutesName(for: metadata))" and the summary as "\(summaryName(for: metadata))". If a name is already taken, ask me before replacing it, or save them as "\(minutesName(for: metadata, number: 2))" and "\(summaryName(for: metadata, number: 2))".
        """
    }

    /// "3 Dec 2026, 10:30" (the same in every locale).
    static func readableTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy, HH:mm"
        return formatter.string(from: date)
    }

    /// Minutes and summaries are named after the meeting even when Claude asks for a plain
    /// "MOM" ("Minutes", "MOM 2", "Summary", …): those become "MOM - <meeting name>" or
    /// "Summary - <meeting name>" ("… 2"). Any other name is kept as Claude chose it.
    static func documentName(_ requested: String, for metadata: SessionMetadata, existing: [String] = []) -> String {
        // A document saved earlier under exactly this name (say a plain MOM.md from an
        // older version) is the one being replaced: keep the name.
        if let exact = try? documentFileName(requested), existing.contains(exact) { return requested }
        var base = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        var ext = ""
        let requestedExtension = (base as NSString).pathExtension
        if ["md", "txt"].contains(requestedExtension.lowercased()) {
            ext = "." + requestedExtension
            base = (base as NSString).deletingPathExtension
        }
        let lower = base.lowercased()
        // Already the meeting's own name ("MOM - 2026" for a meeting titled "2026", or "… 2").
        if meetingName(metadata) != nil,
           lower.hasPrefix(minutesName(for: metadata).lowercased()) || lower.hasPrefix(summaryName(for: metadata).lowercased()) {
            return requested
        }
        let kinds: [(generic: [String], make: (Int) -> String)] = [
            (["mom", "minutes", "minutes of meeting", "minutes of the meeting"], { minutesName(for: metadata, number: $0) }),
            (["summary", "meeting summary", "summary of meeting", "summary of the meeting"], { summaryName(for: metadata, number: $0) }),
        ]
        for kind in kinds {
            if kind.generic.contains(lower) { return kind.make(1) + ext }
            // "MOM 2", "MOM2", "MOM (2)", "MOM-2", "Summary 2", "Meeting summary (3)"
            for word in kind.generic where lower.hasPrefix(word) {
                let rest = lower.dropFirst(word.count).trimmingCharacters(in: CharacterSet(charactersIn: " ()-_"))
                if let number = Int(rest), number > 0 { return kind.make(number) + ext }
            }
        }
        return requested
    }

    /// The first free "<name> 2", "<name> 3", … in `folder` ("MOM - Sync 2.md" -> "MOM - Sync 3").
    static func freeVersionName(for fileName: String, in folder: URL) -> String {
        let ext = (fileName as NSString).pathExtension
        var base = (fileName as NSString).deletingPathExtension
        if let space = base.lastIndex(of: " "), Int(base[base.index(after: space)...]) != nil {
            base = String(base[..<space])
        }
        var number = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(base) \(number).\(ext)").path) { number += 1 }
        return "\(base) \(number)"
    }

    /// "MOM.md" -> "MOM (previous).md" (or "MOM (previous 2).md" for the second one).
    static func previousFileName(for fileName: String, number: Int = 1) -> String {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        let label = number <= 1 ? "previous" : "previous \(number)"
        return "\(base) (\(label))" + (ext.isEmpty ? "" : ".\(ext)")
    }

    /// The first "(previous N)" name not used yet in `folder`.
    static func freePreviousName(for fileName: String, in folder: URL) -> String {
        var number = 1
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(previousFileName(for: fileName, number: number)).path) {
            number += 1
        }
        return previousFileName(for: fileName, number: number)
    }

    /// Whether the MeetScribe app is running (so an unfinished job is really in progress).
    private func isMeetScribeRunning() -> Bool {
        if let override = appRunningOverride { return override }
        return RunningProcesses.isRunning(named: "MeetScribe")
    }

    /// A safe file name inside the documents folder; ".md" unless a text extension is given.
    static func documentFileName(_ name: String) throws -> String {
        let allowed = ["md", "txt", "json", "csv"]
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = (trimmed as NSString).pathExtension.lowercased()
        let base = allowed.contains(ext) ? (trimmed as NSString).deletingPathExtension : trimmed
        let safeBase = RecordingStore.sanitize(base)
        guard !base.trimmingCharacters(in: .whitespaces).isEmpty, safeBase != "Meeting" || base.lowercased() == "meeting" else {
            throw LibraryError.invalidName
        }
        return safeBase + "." + (allowed.contains(ext) ? ext : "md")
    }

    static func localTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// Reads the app's "share all" setting. The connector lives inside MeetScribe.app,
    /// so it normally shares the app's identity and its standard defaults; a copy
    /// running elsewhere reads the app's domain by name.
    static func shareAllSetting() -> Bool {
        if Bundle.main.bundleIdentifier == preferencesDomain {
            UserDefaults.standard.synchronize()  // pick up a change the app just made
            return UserDefaults.standard.bool(forKey: shareAllKey)
        }
        return UserDefaults(suiteName: preferencesDomain)?.bool(forKey: shareAllKey) ?? false
    }
}
