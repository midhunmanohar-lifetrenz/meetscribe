import Foundation

/// Commands accepted through the `meetscribe://` URL scheme, so recordings can be
/// started from Terminal, Shortcuts, Raycast or (later) the calendar automation:
///
///     open "meetscribe://start?title=Weekly%20sync&with=Vandha,Arun"
///     open "meetscribe://stop"
///     open "meetscribe://toggle"
///     open "meetscribe://pause"       (pauses the recording; nothing is kept until resume)
///     open "meetscribe://resume"
///     open "meetscribe://pause-toggle" (pauses or resumes)
///     open "meetscribe://open"        (opens the recordings folder)
///     open "meetscribe://quit"        (stops and saves any recording, then quits)
///     open "meetscribe://help"        (the built-in guide; ?section=claude, transcripts,
///                                      recording, recordings, settings, or any heading id)
///     open "meetscribe://dismiss"     (hides the message banner)
///     open "meetscribe://transcribe"  (transcribes the latest recording; or ?id=<id or title>,
///                                      &language=en_IN, &force=1 to redo an existing transcript)
enum URLCommand: Equatable, Sendable {
    /// `participants`: the other people in the meeting (the "With" field).
    case start(title: String?, participants: String? = nil)
    case stop
    case toggle
    case pause
    case resume
    case togglePause
    case openFolder
    /// reference nil = the latest recording; language nil = the default language;
    /// force redoes an existing transcript.
    case transcribe(reference: String?, language: String?, force: Bool, speakers: Bool?)
    case quit
    /// The built-in help, optionally at a section (an id in Help/index.html).
    case help(section: String?)
    /// Hides the message banner.
    case dismiss

    static let scheme = "meetscribe"

    init?(url: URL) {
        guard url.scheme?.lowercased() == URLCommand.scheme else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)

        // Accept both meetscribe://start and meetscribe:start / meetscribe:///start.
        var action = (components?.host ?? "").lowercased()
        if action.isEmpty {
            action = (components?.path ?? "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .lowercased()
        }

        switch action {
        case "start", "record":
            func value(_ name: String) -> String? {
                let raw = components?.queryItems?.first(where: { $0.name.lowercased() == name })?.value
                let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return trimmed.isEmpty ? nil : trimmed
            }
            self = .start(title: value("title"), participants: value("with"))
        case "stop":
            self = .stop
        case "toggle":
            self = .toggle
        case "pause":
            self = .pause
        case "resume", "continue":
            self = .resume
        case "pause-toggle", "togglepause", "toggle-pause":
            self = .togglePause
        case "open", "folder":
            self = .openFolder
        case "quit":
            self = .quit
        case "dismiss":
            self = .dismiss
        case "help":
            let raw = components?.queryItems?.first(where: { $0.name.lowercased() == "section" })?.value
            let section = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
            self = .help(section: (section?.isEmpty ?? true) ? nil : section)
        case "transcribe":
            func value(_ name: String) -> String? {
                let raw = components?.queryItems?.first(where: { $0.name.lowercased() == name })?.value
                let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return trimmed.isEmpty ? nil : trimmed
            }
            let force = ["1", "true", "yes"].contains(value("force")?.lowercased() ?? "")
            let speakers = value("speakers").map { ["1", "true", "yes", "on"].contains($0.lowercased()) }
            self = .transcribe(reference: value("id"), language: value("language"), force: force, speakers: speakers)
        default:
            return nil
        }
    }
}
