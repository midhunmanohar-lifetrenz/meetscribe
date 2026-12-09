import AVFAudio
import CoreMedia
import Foundation
import Speech

/// On-device transcription with Apple's SpeechAnalyzer / SpeechTranscriber
/// (macOS 26+). Nothing leaves the Mac; no speech-recognition permission prompt is
/// needed for this API. Each recognised phrase comes back with its time range.
@available(macOS 26.0, *)
struct AppleSpeechTranscriber: TrackTranscriber {
    let engineName = "Apple Speech"

    /// Languages offered in Settings, in display order; filtered by what this Mac supports.
    /// Offered in the panel, when this Mac's recogniser supports them. "Mixed Indian
    /// languages" comes right after English: many meetings mix the two.
    static let preferredLanguages = [
        "en_IN", "en_US", "en_GB", "mul_IN",
        "ml_IN", "hi_IN", "ta_IN", "te_IN", "kn_IN", "mr_IN", "bn_IN", "gu_IN",
    ]

    static func availableLanguages() async -> [(identifier: String, installed: Bool)] {
        let supported = Set(await SpeechTranscriber.supportedLocales.map(\.identifier))
        let installed = Set(await SpeechTranscriber.installedLocales.map(\.identifier))
        return preferredLanguages
            .filter { supported.contains($0) }
            .map { ($0, installed.contains($0)) }
    }

    private func locale(for language: String) async throws -> Locale {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
            throw TranscriptionError.unsupportedLanguage(language)
        }
        return locale
    }

    func prepare(language: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        let locale = try await locale(for: language)
        let module = SpeechTranscriber(locale: locale, preset: .transcription)
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) else {
            progress(1)
            return
        }
        // Keep this language's model once it is downloaded.
        _ = try? await AssetInventory.reserve(locale: locale)
        let observation = request.progress.observe(\.fractionCompleted) { value, _ in
            progress(value.fractionCompleted)
        }
        defer { observation.invalidate() }
        Log.store.notice("Downloading the speech model for \(language, privacy: .public)")
        try await request.downloadAndInstall()
        progress(1)
    }

    func transcribe(
        file: URL,
        language: String,
        hints: [String],
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [RawSegment] {
        let locale = try await locale(for: language)
        let audioFile = try AVAudioFile(forReading: file)
        guard audioFile.length > 0 else { return [] }
        let duration = Double(audioFile.length) / audioFile.processingFormat.sampleRate

        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange]
        )
        let context = AnalysisContext()
        if !hints.isEmpty {
            context.contextualStrings[.general] = hints
        }

        // Collect results while the analyzer works through the file.
        let collector = Task { () throws -> [RawSegment] in
            var segments: [RawSegment] = []
            for try await result in transcriber.results {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                let start = result.range.start.seconds
                let end = CMTimeRangeGetEnd(result.range).seconds
                guard !text.isEmpty, start.isFinite else { continue }
                // Per-word timings (used to tell speaker echo from real replies).
                var words: [RawWord] = []
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let word = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    let wordStart = range.start.seconds
                    let wordEnd = CMTimeRangeGetEnd(range).seconds
                    guard !word.isEmpty, wordStart.isFinite else { continue }
                    words.append(RawWord(text: word, start: wordStart, end: wordEnd.isFinite ? max(wordEnd, wordStart) : wordStart))
                }
                segments.append(RawSegment(start: start, end: end.isFinite ? max(end, start) : start, text: text, words: words))
                if duration > 0, end.isFinite {
                    progress(min(1, end / duration))
                }
            }
            return segments
        }

        let analyzer: SpeechAnalyzer
        do {
            analyzer = try await SpeechAnalyzer(
                inputAudioFile: audioFile,
                modules: [transcriber],
                analysisContext: context,
                finishAfterFile: true
            )
        } catch {
            collector.cancel()
            throw error
        }

        let segments = try await withTaskCancellationHandler {
            try await collector.value
        } onCancel: {
            collector.cancel()
        }
        withExtendedLifetime(analyzer) {}
        progress(1)
        return segments
    }
}
