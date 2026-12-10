import Foundation

/// One stretch of speech by one voice on the meeting-audio track, seconds from the
/// start of the recording. `speaker` counts 1, 2, 3, … in the order the voices first
/// speak.
struct SpeakerSpan: Sendable, Equatable {
    var start: Double
    var end: Double
    var speaker: Int
}

/// Finds out who speaks when in a track (a voice model on the Mac, or a fake in tests).
protocol SpeakerSeparating: Sendable {
    func spans(for audioFile: URL) async throws -> [SpeakerSpan]
}

/// Puts voices on the recognised phrases of the meeting-audio track ("Speaker 1",
/// "Speaker 2", …), splitting a phrase where the voice changes inside it.
enum SpeakerLabeling {
    /// With fewer voices than this nobody needs telling apart: the lines keep the
    /// participant's name (or "Others").
    static let minimumVoices = 2
    /// A word that is further than this from any speech span gets no voice of its own.
    static let tolerance = 0.4
    /// A run of at most this many words between two runs of one voice belongs to it
    /// (the voice model's boundaries are only accurate to a fraction of a second).
    static let blipWords = 2
    /// A recognised phrase the voice model found no speech for (a short reply, a quiet
    /// word) goes to the voice that speaks nearest to it, if within this many seconds.
    static let nearestVoiceSeconds = 4.0

    static func name(_ speaker: Int) -> String { "Speaker \(speaker)" }

    static func voiceCount(_ spans: [SpeakerSpan]) -> Int { Set(spans.map(\.speaker)).count }

    /// The voice that speaks most between `start` and `end`; with no overlap, the nearest
    /// span within `tolerance`.
    static func speaker(from start: Double, to end: Double, in spans: [SpeakerSpan], tolerance: Double = SpeakerLabeling.tolerance) -> Int? {
        var overlap: [Int: Double] = [:]
        for span in spans where span.end > start && span.start < max(end, start + 0.01) {
            overlap[span.speaker, default: 0] += min(span.end, max(end, start + 0.01)) - max(span.start, start)
        }
        if let best = overlap.max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) }) { return best.key }
        let middle = (start + end) / 2
        let near = spans.min { abs(distance($0, middle)) < abs(distance($1, middle)) }
        if let near, abs(distance(near, middle)) <= tolerance { return near.speaker }
        return nil
    }

    private static func distance(_ span: SpeakerSpan, _ time: Double) -> Double {
        time < span.start ? span.start - time : (time > span.end ? time - span.end : 0)
    }

    /// The segments with a voice name each. Segments are returned unchanged (no voice)
    /// when `spans` holds fewer than `minimumVoices` voices.
    static func label(_ segments: [RawSegment], spans: [SpeakerSpan]) -> [RawSegment] {
        guard voiceCount(spans) >= minimumVoices else { return segments }
        var result: [RawSegment] = []
        for segment in segments {
            result += labelled(segment, spans: spans)
        }
        return result
    }

    private static func labelled(_ segment: RawSegment, spans: [SpeakerSpan]) -> [RawSegment] {
        let wholeVoice = speaker(from: segment.start, to: segment.end, in: spans)
            ?? speaker(from: segment.start, to: segment.end, in: spans, tolerance: nearestVoiceSeconds)
        guard segment.words.count >= 2 else {
            var single = segment
            single.speaker = wholeVoice.map(name)
            return [single]
        }

        // A voice for every word; a word without one follows the word before it.
        var voices: [Int?] = segment.words.map { speaker(from: $0.start, to: $0.end, in: spans) }
        var previous = voices.first(where: { $0 != nil }) ?? wholeVoice
        for i in voices.indices {
            if voices[i] == nil { voices[i] = previous } else { previous = voices[i] }
        }

        // Runs of one voice.
        var runs: [(voice: Int?, range: Range<Int>)] = []
        for i in voices.indices {
            if let last = runs.last, last.voice == voices[i] {
                runs[runs.count - 1].range = last.range.lowerBound..<(i + 1)
            } else {
                runs.append((voices[i], i..<(i + 1)))
            }
        }
        // A short run between two runs of one voice is that voice (boundary jitter).
        var i = 1
        while i < runs.count - 1 {
            if runs[i - 1].voice == runs[i + 1].voice, runs[i].range.count <= blipWords {
                runs[i - 1].range = runs[i - 1].range.lowerBound..<runs[i + 1].range.upperBound
                runs.removeSubrange(i...(i + 1))
            } else {
                i += 1
            }
        }
        guard runs.count > 1 else {
            var single = segment
            single.speaker = (runs.first?.voice ?? wholeVoice).map(name)
            return [single]
        }
        return runs.map { run in
            let words = Array(segment.words[run.range])
            return RawSegment(
                start: words.first?.start ?? segment.start,
                end: words.last?.end ?? segment.end,
                text: words.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " "),
                words: words,
                speaker: run.voice.map(name)
            )
        }
    }
}
