import Foundation

/// Which part of the built-in guide a `meetscribe://help?section=…` link means: a short
/// name (claude, transcripts, …) or any heading id of Help/index.html. Ids are only
/// lowercase letters, digits and dashes, so they are safe to pass to the page.
enum HelpAnchors {
    static let aliases: [String: String] = [
        "claude": "minutes-with-claude",
        "minutes": "minutes-with-claude",
        "transcript": "the-transcript",
        "transcripts": "the-transcript",
        "recording": "record-a-meeting",
        "record": "record-a-meeting",
        "recordings": "managing-recordings",
        "manage": "managing-recordings",
        "videos": "videos",
        "settings": "settings",
        "troubleshooting": "troubleshooting",
        "privacy": "privacy",
        "automation": "automation",
        "pause": "pause-and-resume",
        "language": "when-the-transcript-does-not-match-what-was-said",
        "accuracy": "when-the-transcript-does-not-match-what-was-said",
    ]

    /// The heading id to show; "" for the top of the guide.
    static func resolve(_ name: String?) -> String {
        let key = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.isEmpty { return "" }
        if let alias = aliases[key] { return alias }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        return key.allSatisfy { allowed.contains($0) } ? key : ""
    }
}
