import Foundation

/// One recognised word with its time range (from the recogniser's per-word timings).
struct RawWord: Sendable, Equatable {
    var text: String
    var start: Double
    var end: Double
}

/// A recognised phrase from one track, timed from the start of the recording.
struct RawSegment: Sendable, Equatable {
    var start: Double
    var end: Double
    var text: String
    /// Per-word timings; empty when the engine did not provide them.
    var words: [RawWord]
    /// Who said it, when voices were told apart ("Speaker 2"); nil: the track's own name.
    var speaker: String?

    init(start: Double, end: Double, text: String, words: [RawWord] = [], speaker: String? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.words = words
        self.speaker = speaker
    }
}

/// Turns the two separately transcribed tracks into one conversation.
///
/// 1. Echo removal. On speakers (no headphones) the microphone also hears the other
///    side, so the mic transcript repeats words that are in the meeting audio. A mic
///    word is echo only when the same word is in the meeting audio at practically the
///    same moment (an acoustic echo arrives within milliseconds) and its neighbours are
///    echo too; a reply or read-back a second later is never touched. Echo words are
///    removed from the mic line; a line that was nothing but echo is dropped.
/// 2. Name correction. A name-like word one letter away from a known name ("Vanda" vs
///    "Vandha") gets the known spelling, conservatively (see `correctNames`).
/// 3. Merging by time and grouping consecutive lines of one speaker into turns.
enum ConversationBuilder {
    struct Result: Equatable {
        var segments: [TranscriptSegment]
        var turns: [TranscriptTurn]
        /// Microphone lines that were dropped or trimmed as echo.
        var removedEchoLines: Int
        var correctedNames: Int
    }

    /// Echo timing: a mic word may start this much before (clock jitter) or after
    /// (acoustic and device delay) the same word in the meeting audio.
    static let echoLead = 0.15
    static let echoLag = 0.5

    static func build(
        me: [RawSegment],
        others: [RawSegment],
        myName: String,
        othersName: String,
        knownNames: [String] = [],
        turnGap: Double = 2.5,
        maxTurnLength: Double = 60
    ) -> Result {
        let othersClean = others.filter { !normalizedWords($0.text).isEmpty }
        let index = EchoIndex(othersClean)

        var changed = 0
        var meKept: [RawSegment] = []
        for segment in me where !normalizedWords(segment.text).isEmpty {
            switch removeEcho(from: segment, others: othersClean, index: index) {
            case .unchanged:
                meKept.append(segment)
            case .trimmed(let remaining):
                meKept.append(remaining)
                changed += 1
            case .dropped:
                changed += 1
            }
        }

        let names = canonicalNames(knownNames)
        var corrections = 0
        func corrected(_ text: String) -> String {
            let (fixed, count) = correctNames(in: text, knownNames: names)
            corrections += count
            return fixed
        }

        var segments = meKept.map {
            TranscriptSegment(role: .me, speaker: myName, start: $0.start, end: $0.end, text: corrected(clean($0.text)))
        }
        segments += othersClean.map {
            TranscriptSegment(role: .others, speaker: $0.speaker ?? othersName, start: $0.start, end: $0.end, text: corrected(clean($0.text)))
        }
        segments.sort { lhs, rhs in
            lhs.start != rhs.start ? lhs.start < rhs.start : (lhs.role == .others && rhs.role == .me)
        }

        var turns: [TranscriptTurn] = []
        for segment in segments {
            if var last = turns.last,
               last.role == segment.role,
               last.speaker == segment.speaker,
               segment.start - last.end <= turnGap,
               segment.end - last.start <= maxTurnLength {
                last.text += " " + segment.text
                last.end = max(last.end, segment.end)
                turns[turns.count - 1] = last
            } else {
                turns.append(TranscriptTurn(role: segment.role, speaker: segment.speaker, start: segment.start, end: segment.end, text: segment.text))
            }
        }
        return Result(segments: segments, turns: turns, removedEchoLines: changed, correctedNames: corrections)
    }

    // MARK: - Echo removal

    enum EchoOutcome: Equatable {
        case unchanged
        case trimmed(RawSegment)
        case dropped
    }

    /// Meeting-audio words sorted by start time, for fast lookups.
    struct EchoIndex {
        let words: [(word: String, start: Double)]

        init(_ segments: [RawSegment]) {
            words = segments
                .flatMap { $0.words }
                .compactMap { word in
                    ConversationBuilder.normalizedWords(word.text).first.map { ($0, word.start) }
                }
                .sorted { $0.start < $1.start }
        }

        var isEmpty: Bool { words.isEmpty }

        /// True when `word` occurs in the meeting audio within the echo window of `start`.
        func contains(_ word: String, near start: Double) -> Bool {
            delay(of: word, at: start) != nil
        }

        /// How long after the same word in the meeting audio the microphone heard it
        /// (negative: slightly before, clock jitter), or nil when the meeting audio has no
        /// such word within the echo window. With several candidates, the closest one.
        func delay(of word: String, at start: Double) -> Double? {
            // First index with start >= start - echoLag (binary search).
            var low = 0, high = words.count
            let from = start - ConversationBuilder.echoLag
            while low < high {
                let mid = (low + high) / 2
                if words[mid].start < from { low = mid + 1 } else { high = mid }
            }
            var best: Double?
            var i = low
            while i < words.count, words[i].start <= start + ConversationBuilder.echoLead {
                if ConversationBuilder.sameWord(words[i].word, word) {
                    let delay = start - words[i].start
                    if best.map({ abs(delay) < abs($0) }) ?? true { best = delay }
                }
                i += 1
            }
            return best
        }
    }

    /// The same word for echo purposes: equal, or one a short extension of the other
    /// ("finish"/"finished", "label"/"labels"), as the two recognisers may differ. A
    /// negation is never the same word ("would"/"wouldn't").
    static func sameWord(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        if long.hasSuffix("n't") || long == short + "nt" { return false }
        return short.count >= 4 && long.count - short.count <= 3 && long.hasPrefix(short)
    }

    /// Short function words: matching on these alone is weak evidence of echo, since
    /// both sides say them all the time.
    static let weakWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "but", "by", "do", "for", "he", "her", "his", "i", "if",
        "in", "is", "it", "its", "it's", "me", "my", "no", "not", "of", "ok", "okay", "on", "or", "our",
        "she", "so", "that", "the", "them", "then", "they", "this", "to", "up", "us", "was", "we", "were",
        "what", "yes", "you", "your",
        // Words of agreement and courtesy: both sides often say them together, so they
        // are weak evidence of an echo.
        "fine", "good", "great", "right", "sure", "yeah", "yep", "alright", "correct", "agreed",
        "thanks", "thank", "sorry", "hello", "hi", "bye", "please",
    ]

    /// Removes the echo words from one microphone line.
    ///
    /// Matched words (the same word in the meeting audio within the echo window) form
    /// runs, at most one word apart (the echo is often misheard: "bar code labels" may
    /// come back as "bar record labels"). A run is echo only with timing evidence: a
    /// real echo arrives with a steady delay, so its words' delays agree, while words
    /// that coincide by chance when both sides talk at once do not. A run of two needs
    /// a word that is not a short function word. Everything inside an echo run (the
    /// misheard words too) is removed; a line that was only echo is dropped.
    static func removeEcho(from segment: RawSegment, others: [RawSegment], index: EchoIndex) -> EchoOutcome {
        guard !segment.words.isEmpty, !index.isEmpty else {
            // No word timings (older engine output): whole-segment check with real overlap.
            return isEchoSegment(segment, of: others) ? .dropped : .unchanged
        }
        let content = segment.words.filter { !normalizedWords($0.text).isEmpty }
        let norms = content.map { normalizedWords($0.text)[0] }
        let delays = content.indices.map { index.delay(of: norms[$0], at: content[$0].start) }

        var isEcho = [Bool](repeating: false, count: content.count)
        if content.count <= 2 {
            if !delays.isEmpty && delays.allSatisfy({ $0 != nil }) {
                isEcho = [Bool](repeating: true, count: content.count)
            }
        } else {
            var runs: [[Int]] = []
            for i in content.indices where delays[i] != nil {
                if let last = runs.last?.last, i - last <= 2 {
                    runs[runs.count - 1].append(i)
                } else {
                    runs.append([i])
                }
            }
            for run in runs where isEchoRun(run, norms: norms, delays: delays) {
                for i in run.first!...run.last! { isEcho[i] = true }
            }
        }

        let echoWords = content.indices.filter { isEcho[$0] }.map { content[$0] }
        guard !echoWords.isEmpty else { return .unchanged }
        let keptWords = content.indices.filter { !isEcho[$0] }.map { content[$0] }
        // A lone word left between echo words is far more likely misheard echo than
        // speech; a word before the first or after the last echo word may be the
        // user's own ("Yes." just before the other side carries on).
        let firstEchoStart = echoWords.map(\.start).min() ?? 0
        let lastEchoEnd = echoWords.map(\.end).max() ?? 0
        if keptWords.isEmpty
            || (keptWords.count == 1 && echoWords.count >= 3
                && keptWords[0].start > firstEchoStart && keptWords[0].start < lastEchoEnd) {
            return .dropped
        }
        let text = keptWords.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        return .trimmed(RawSegment(
            start: keptWords.first?.start ?? segment.start,
            end: keptWords.last?.end ?? segment.end,
            text: text,
            words: keptWords
        ))
    }

    /// Echo evidence for a run of matched words: their delays agree (allowing for the
    /// recognisers' timing jitter), and a run of two has a word that is not a function
    /// word.
    static func isEchoRun(_ run: [Int], norms: [String], delays: [Double?]) -> Bool {
        let values = run.compactMap { delays[$0] }.sorted()
        guard values.count >= 2 else { return false }
        // Ignore the outermost tenth on each side in long runs (a word timed oddly).
        let trim = values.count >= 5 ? max(1, values.count / 10) : 0
        let core = values[trim..<(values.count - trim)]
        let spread = (core.last ?? 0) - (core.first ?? 0)
        if values.count == 2 {
            return spread <= 0.15 && run.contains { !weakWords.contains(norms[$0]) }
        }
        // Three or four short function words in step ("okay that is fine" said by both
        // sides) are as likely a real agreement as an echo: keep them unless the run is
        // long or has a content word.
        guard spread <= 0.2 else { return false }
        return values.count >= 5 || run.contains { !weakWords.contains(norms[$0]) }
    }

    /// Whole-segment fallback when no word timings exist: the mic segment must really
    /// overlap a meeting-audio segment in time and repeat most of its words.
    static func isEchoSegment(_ segment: RawSegment, of others: [RawSegment], tolerance: Double = 0.3) -> Bool {
        let words = normalizedWords(segment.text)
        guard !words.isEmpty else { return true }
        let overlapping = others.filter {
            $0.start <= segment.end + tolerance && $0.end >= segment.start - tolerance
        }
        guard !overlapping.isEmpty else { return false }
        if words.count <= 2 {
            return overlapping.contains { other in
                abs(other.start - segment.start) <= 0.5 && Set(words).isSubset(of: Set(normalizedWords(other.text)))
            }
        }
        let otherWords = overlapping.flatMap { normalizedWords($0.text) }
        return Double(longestCommonSubsequence(words, otherWords)) / Double(words.count) >= 0.6
    }

    static func normalizedWords(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'") })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { !$0.isEmpty }
    }

    static func longestCommonSubsequence(_ a: [String], _ b: [String]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var previous = [Int](repeating: 0, count: b.count + 1)
        var current = previous
        for wordA in a {
            for (j, wordB) in b.enumerated() {
                current[j + 1] = wordA == wordB ? previous[j] + 1 : max(previous[j + 1], current[j])
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    // MARK: - Names

    /// Known names, one spelling each (the first occurrence wins, so pass the user's
    /// name and participants before hint words), single words only.
    static func canonicalNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.contains(" ") && seen.insert($0.lowercased()).inserted }
    }

    /// Common words that a name correction must never touch, even when capitalised.
    static let protectedWords: Set<String> = [
        "about", "after", "again", "agree", "agreed", "also", "always", "another", "anything", "around",
        "because", "before", "being", "better", "between", "both", "bring", "build", "call", "came",
        "cannot", "case", "check", "client", "close", "come", "could", "date", "days", "demo", "doctor",
        "does", "doing", "done", "down", "each", "else", "even", "evening", "every", "fine", "finish",
        "finished", "first", "fixed", "friday", "from", "give", "going", "good", "great", "have", "having",
        "hello", "help", "here", "hour", "hours", "into", "issue", "issues", "just", "know", "label",
        "labels", "last", "later", "like", "little", "look", "make", "many", "march", "maybe", "means",
        "might", "minute", "minutes", "module", "monday", "more", "morning", "most", "much", "must",
        "need", "never", "next", "nice", "night", "none", "note", "nothing", "nurse", "okay", "once",
        "only", "other", "over", "patient", "patients", "plan", "please", "point", "printer", "ready",
        "release", "report", "review", "right", "said", "same", "sample", "samples", "saturday",
        "screen", "second", "seems", "seen", "send", "server", "shall", "share", "shared", "should",
        "show", "since", "some", "something", "sorry", "sounds", "start", "started", "still", "such",
        "sunday", "sure", "take", "team", "test", "testing", "tests", "than", "thank", "thanks", "that",
        "their", "them", "then", "there", "these", "they", "thing", "things", "think", "this", "those",
        "though", "three", "through", "thursday", "today", "together", "tomorrow", "took", "true",
        "tuesday", "under", "until", "update", "updates", "very", "want", "wednesday", "week", "weekend",
        "well", "were", "what", "when", "where", "which", "while", "will", "with", "without", "work",
        "would", "yeah", "year", "years", "yesterday", "your",
    ]

    /// Replaces a word with a known name when all of these hold, and returns the new
    /// text and the number of replacements:
    /// * the word is capitalised, at least 4 letters, not a known name already and not
    ///   a protected common word;
    /// * it is a proper-noun position: mid-sentence, or sentence-initial and directly
    ///   followed by a comma, question mark, exclamation mark or colon ("Vanda, can…");
    /// * it differs from exactly one known name (of 5+ letters) only by a missing or an
    ///   extra "h", the typical slip with Indian names ("Vanda" -> "Vandha", "Midun" ->
    ///   "Midhun"). Any other difference may be another person ("Deepak" is not
    ///   "Deepa", "Arun" is not "Arjun"), so it is left as heard.
    static func correctNames(in text: String, knownNames: [String]) -> (String, Int) {
        let names = canonicalNames(knownNames)
        guard !names.isEmpty else { return (text, 0) }
        let exact = Set(names.map { $0.lowercased() })
        let candidates = names.filter { $0.count >= 5 }

        let characters = Array(text)
        var output = ""
        var count = 0
        var index = 0
        while index < characters.count {
            guard characters[index].isLetter else {
                output.append(characters[index])
                index += 1
                continue
            }
            var end = index
            while end < characters.count, characters[end].isLetter { end += 1 }
            let word = String(characters[index..<end])
            let next = end < characters.count ? characters[end] : nil
            let sentenceInitial = isSentenceStart(characters, before: index)
            if let replacement = nameMatch(
                for: word,
                exact: exact,
                candidates: candidates,
                properNounPosition: !sentenceInitial || [",", "?", "!", ":"].contains(next)
            ) {
                output += replacement
                count += 1
            } else {
                output += word
            }
            index = end
        }
        return (output, count)
    }

    private static func isSentenceStart(_ characters: [Character], before index: Int) -> Bool {
        var i = index - 1
        while i >= 0, characters[i] == " " || characters[i] == "\"" || characters[i] == "'" { i -= 1 }
        return i < 0 || [".", "!", "?", "\n"].contains(characters[i])
    }

    private static func nameMatch(for word: String, exact: Set<String>, candidates: [String], properNounPosition: Bool) -> String? {
        guard properNounPosition, let first = word.first, first.isUppercase, word.count >= 4 else { return nil }
        let lower = word.lowercased()
        guard !exact.contains(lower), !protectedWords.contains(lower) else { return nil }
        let matches = candidates.filter { differsOnlyByH(lower, $0.lowercased()) }
        return matches.count == 1 ? matches[0] : nil
    }

    /// True when one word is the other with one "h" added (anywhere but first).
    static func differsOnlyByH(_ a: String, _ b: String) -> Bool {
        let (short, long) = a.count < b.count ? (Array(a), Array(b)) : (Array(b), Array(a))
        guard long.count == short.count + 1, short.first == long.first else { return false }
        for i in 1..<long.count where long[i] == "h" {
            var removed = long
            removed.remove(at: i)
            if removed == short { return true }
        }
        return false
    }

    /// Levenshtein distance. Stops early once every path exceeds `limit` and then
    /// returns `limit + 1`.
    static func editDistance(_ a: String, _ b: String, limit: Int = 64) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        if abs(a.count - b.count) > limit { return limit + 1 }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            var rowMin = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                rowMin = min(rowMin, current[j])
            }
            if rowMin > limit { return limit + 1 }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    private static func clean(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
