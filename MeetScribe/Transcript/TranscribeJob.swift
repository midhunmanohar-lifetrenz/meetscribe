import Foundation

/// A speech-to-text engine for one audio track.
protocol TrackTranscriber: Sendable {
    var engineName: String { get }
    /// Makes sure the speech model for `language` is on this Mac (it may download it,
    /// reporting 0...1).
    func prepare(language: String, progress: @escaping @Sendable (Double) -> Void) async throws
    func transcribe(file: URL, language: String, hints: [String], progress: @escaping @Sendable (Double) -> Void) async throws -> [RawSegment]
}

enum TranscriptionError: LocalizedError {
    case unavailable
    case unsupportedLanguage(String)
    case noAudio
    /// A re-run lost a track that the existing transcript has.
    case trackFailed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "Transcription needs macOS 26 or later."
        case .unsupportedLanguage(let language): "\(TranscriptFormatter.languageName(language)) is not supported for transcription on this Mac."
        case .noAudio: "This recording has no audio files to transcribe."
        case .trackFailed(let problem): problem
        }
    }
}

/// Transcribes both tracks of a recording and writes `transcript.md` (conversation)
/// and `transcript.json` (for the Claude connector), recording the outcome in
/// session.json. The caller holds the folder's lock for the whole run.
///
/// A transcript that already exists stays available (and on disk) while a new run is
/// queued or running, and when a new run fails: it is replaced only by a successful run.
enum TranscribeJob {
    struct Options: Sendable {
        /// Locale identifier, e.g. "en_IN".
        var language: String
        /// Label for the user's own lines.
        var myName: String
        /// Names and terms to help the recogniser, e.g. ["Lifetrenz", "LIS"].
        var hintWords: [String]
        /// Tell the voices on the meeting-audio track apart ("Speaker 1", "Speaker 2").
        /// Needs a separator passed to `run`; off by default (experimental).
        var separateSpeakers = false
    }

    enum Progress: Sendable, Equatable {
        /// Downloading the speech model for the language (first use only).
        case downloading(Double)
        case transcribing(Double)
    }

    static func run(
        _ stored: StoredSession,
        store: RecordingStore,
        transcriber: any TrackTranscriber,
        options: Options,
        separator: (any SpeakerSeparating)? = nil,
        progress: @escaping @Sendable (Progress) -> Void
    ) async -> SessionMetadata {
        let folder = stored.folder
        let metadata = (try? store.load(folder: folder)) ?? stored.metadata
        let hadTranscript = StoredSession(folder: folder, metadata: metadata).transcriptMarkdownURL != nil
        let participants = (metadata.participants ?? []).filter { !$0.isEmpty }
        let othersName = participants.count == 1 ? participants[0] : "Others"
        let startedAt = Date()
        Log.store.notice("Transcribing \(folder.lastPathComponent, privacy: .public) (\(options.language, privacy: .public), speakers \(options.separateSpeakers ? "on" : "off", privacy: .public))")

        // Keep the file names and language of an earlier transcript: it stays readable
        // meanwhile and is described correctly if this run fails.
        var info = metadata.transcript ?? TranscriptInfo(status: .running, language: options.language)
        info.status = .running
        info.requestedLanguage = options.language
        info.error = nil
        let runningInfo = info
        _ = try? store.update(folder: folder) { $0.transcript = runningInfo }

        do {
            try await transcriber.prepare(language: options.language) { progress(.downloading($0)) }

            let session = StoredSession(folder: folder, metadata: metadata)
            let tracks: [(TrackKind, URL)] = [TrackKind.system, .mic].compactMap { kind in
                session.audioFile(for: kind).map { (kind, $0) }
            }
            guard !tracks.isEmpty else { throw TranscriptionError.noAudio }

            // The user's name and the participants first: their spelling wins.
            let names = ConversationBuilder.canonicalNames([options.myName] + participants + options.hintWords)
            // The recogniser also gets the meeting's name ("Site Config KFC"): its terms
            // are likely to be spoken. Only as a hint, not for correcting names.
            let recogniserHints = names + Self.titleHints(metadata.title, known: names)
            var results: [TrackKind: [RawSegment]] = [:]
            var trackProblems: [String] = []
            var firstError: Error?
            for (index, (kind, url)) in tracks.enumerated() {
                try Task.checkCancellation()
                let base = Double(index) / Double(tracks.count)
                let span = 1 / Double(tracks.count)
                do {
                    results[kind] = try await transcriber.transcribe(file: url, language: options.language, hints: recogniserHints) { fraction in
                        progress(.transcribing(base + span * min(max(fraction, 0), 1)))
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // One damaged track must not cost the transcript of the other.
                    firstError = firstError ?? error
                    trackProblems.append("\(kind.displayName) could not be transcribed: \(error.localizedDescription)")
                }
            }
            try Task.checkCancellation()
            if results.isEmpty, let firstError { throw firstError }
            // A complete transcript is never replaced by a one-sided one.
            if hadTranscript, !trackProblems.isEmpty {
                throw TranscriptionError.trackFailed(trackProblems.joined(separator: " ") + " The previous transcript was kept.")
            }

            // Experimental: tell the voices on the meeting-audio track apart. Any failure
            // leaves the transcript as it would have been, with a note saying why.
            var speakerNotes: [String] = []
            if options.separateSpeakers, let separator,
               let systemFile = tracks.first(where: { $0.0 == .system })?.1,
               let systemLines = results[.system], !systemLines.isEmpty {
                do {
                    let separationStart = Date()
                    let spans = try await separator.spans(for: systemFile)
                    try Task.checkCancellation()
                    let voices = SpeakerLabeling.voiceCount(spans)
                    Log.store.notice("Speaker separation: \(voices, privacy: .public) voice(s) in \(spans.count, privacy: .public) stretches, \(String(format: "%.1f", Date().timeIntervalSince(separationStart)), privacy: .public) s")
                    results[.system] = SpeakerLabeling.label(systemLines, spans: spans)
                    if voices >= SpeakerLabeling.minimumVoices {
                        speakerNotes.append("Speakers on the meeting side were told apart by their voices (\(voices) found, experimental) and are numbered in the order they first speak; their names are not known, and short replies may be given to the wrong speaker.")
                    } else {
                        speakerNotes.append("Speaker separation found one voice on the meeting side, so its lines keep the usual name.")
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    speakerNotes.append("Speakers could not be told apart (\(error.localizedDescription)); the meeting side is shown under one name.")
                    Log.store.error("Speaker separation failed: \(error.localizedDescription, privacy: .public)")
                }
            }

            let built = ConversationBuilder.build(
                me: results[.mic] ?? [],
                others: results[.system] ?? [],
                myName: options.myName,
                othersName: othersName,
                knownNames: names
            )
            let document = TranscriptDocument(
                meetingID: metadata.id,
                title: metadata.title,
                startedAt: metadata.startedAt,
                duration: metadata.duration ?? built.segments.map(\.end).max(),
                language: options.language,
                engine: transcriber.engineName,
                myName: options.myName,
                othersName: othersName,
                participants: participants,
                turns: built.turns,
                segments: built.segments,
                removedEchoLines: built.removedEchoLines,
                correctedNames: built.correctedNames,
                createdAt: Date(),
                notes: (trackProblems + speakerNotes).isEmpty ? nil : trackProblems + speakerNotes
            )
            try write(document, to: folder)

            info.status = .ready
            info.language = options.language
            info.requestedLanguage = nil
            info.engine = transcriber.engineName
            info.markdownFile = TranscriptFiles.markdown
            info.jsonFile = TranscriptFiles.json
            info.turns = document.turns.count
            info.words = document.wordCount
            info.removedEchoLines = document.removedEchoLines
            info.error = nil
            info.note = trackProblems.isEmpty ? nil : trackProblems.joined(separator: " ")
            Log.store.notice("Transcribed \(folder.lastPathComponent, privacy: .public): \(document.turns.count, privacy: .public) turns, \(document.removedEchoLines, privacy: .public) echo lines removed, \(String(format: "%.0f", Date().timeIntervalSince(startedAt)), privacy: .public) s")
        } catch is CancellationError {
            // The app is quitting: leave "running" so the next launch finishes the job.
            info.status = .running
            info.error = nil
        } catch {
            info.status = .failed
            info.error = error.localizedDescription
            Log.store.error("Transcribing \(folder.lastPathComponent, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }

        info.updatedAt = Date()
        let finalInfo = info
        let updated = try? store.update(folder: folder) { $0.transcript = finalInfo }
        progress(.transcribing(1))
        var fallback = metadata
        fallback.transcript = finalInfo
        return updated ?? fallback
    }

    /// Terms from the meeting's name for the recogniser: the name itself and its words
    /// ("Site Config KFC" → "Site Config KFC", "Site", "Config", "KFC"), minus names it
    /// already has. Nothing for an untitled recording ("Meeting").
    static func titleHints(_ title: String, known: [String]) -> [String] {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "meeting" else { return [] }
        let skip: Set<String> = ["the", "and", "for", "with", "from", "meeting"]
        var seen = Set(known.map { $0.lowercased() })
        var hints: [String] = []
        let words = trimmed.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        for candidate in [trimmed] + words {
            let isTerm = candidate.count >= 3 || (candidate.count == 2 && candidate == candidate.uppercased())
            guard isTerm, !skip.contains(candidate.lowercased()) else { continue }
            if seen.insert(candidate.lowercased()).inserted { hints.append(candidate) }
        }
        return hints
    }

    static func write(_ document: TranscriptDocument, to folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(document).write(to: folder.appendingPathComponent(TranscriptFiles.json), options: .atomic)
        try Data(TranscriptFormatter.markdown(document).utf8).write(to: folder.appendingPathComponent(TranscriptFiles.markdown), options: .atomic)
    }
}
