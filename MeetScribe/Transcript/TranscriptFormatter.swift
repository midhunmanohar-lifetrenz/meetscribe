import Foundation

/// Renders a transcript as an easy-to-read Markdown conversation (`transcript.md`).
///
///     # Weekly sync
///     2 Dec 2026, 14:30 · 32 min · English (India)
///     Speakers: Midhun (me), Vandha
///
///     **[00:05] Midhun:** Good morning, everyone…
///
///     **[00:12] Vandha:** Morning! QA can finish by Friday…
enum TranscriptFormatter {
    static func markdown(_ document: TranscriptDocument) -> String {
        var lines: [String] = []
        lines.append("# \(document.title)")
        lines.append("")

        var facts = [dateText(document.startedAt)]
        if let duration = document.duration, duration > 0 {
            facts.append(durationText(duration))
        }
        facts.append(languageName(document.language))
        lines.append(facts.joined(separator: " · "))
        lines.append("")

        var speakers = ["\(document.myName) (me)"]
        // Voices told apart on the meeting side: "Speaker 1", "Speaker 2", …
        var voices: [String] = []
        for turn in document.turns where turn.role == .others && !voices.contains(turn.speaker) { voices.append(turn.speaker) }
        if voices.contains(where: { $0 != document.othersName }) {
            speakers += voices
            if !document.participants.isEmpty {
                speakers.append("(meeting participants: \(document.participants.joined(separator: ", ")))")
            }
        } else if document.othersName != "Others" || document.participants.isEmpty {
            speakers.append(document.othersName)
        } else {
            speakers.append("Others: \(document.participants.joined(separator: ", "))")
        }
        lines.append("Speakers: " + speakers.joined(separator: ", "))
        lines.append("")

        if document.turns.isEmpty {
            lines.append("_No speech was recognised in this recording._")
            lines.append("")
        }
        let longFormat = (document.duration ?? document.turns.last?.end ?? 0) >= 3600
        for turn in document.turns {
            lines.append("**[\(timestamp(turn.start, long: longFormat))] \(turn.speaker):** \(turn.text)")
            lines.append("")
        }

        var footer = "_Transcribed on this Mac with \(document.engine) (\(languageName(document.language)))."
        if document.removedEchoLines > 0 {
            footer += " In \(document.removedEchoLines) microphone line\(document.removedEchoLines == 1 ? "" : "s"), words the microphone picked up from the meeting audio were left out."
        }
        for note in document.notes ?? [] {
            footer += " " + note
        }
        footer += "_"
        lines.append("---")
        lines.append(footer)
        return lines.joined(separator: "\n") + "\n"
    }

    /// "05:07", or "1:05:07" for recordings of an hour or more.
    static func timestamp(_ seconds: Double, long: Bool) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return long ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m + h * 60, s)
    }

    static func languageName(_ identifier: String) -> String {
        if identifier == "mul_IN" { return "Mixed Indian languages" }
        return Locale(identifier: "en_US").localizedString(forIdentifier: identifier) ?? identifier
    }

    static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func durationText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) s" }
        let h = total / 3600, m = (total % 3600) / 60
        return h > 0 ? "\(h) h \(m) min" : "\(m) min"
    }
}
