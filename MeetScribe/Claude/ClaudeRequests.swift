import Foundation

/// The texts MeetScribe hands to Claude and shows about Claude. Pure, so the unit
/// tests can check them.
enum ClaudeRequests {
    /// "3 Dec 2026, 10:30" (the same in every locale, so Claude reads it reliably).
    static func meetingTime(_ date: Date) -> String {
        MeetingLibrary.readableTime(date)
    }

    /// The request handed to Claude, typed into a new chat (through the chat link) and
    /// put on the clipboard. It names the meeting by its name and time for the user,
    /// and by its id for Claude (names can repeat), and asks for the minutes of meeting
    /// and a meeting summary, headed and saved under the meeting's name.
    static func minutesRequest(for metadata: SessionMetadata) -> String {
        let id = metadata.id.uuidString
        let time = meetingTime(metadata.startedAt)
        let meeting = MeetingLibrary.meetingName(metadata).map { "my MeetScribe meeting \"\($0)\" (\(time), meeting_id \(id))" }
            ?? "my MeetScribe meeting of \(time) (meeting_id \(id))"
        return "I need the minutes of meeting (MOM) and a meeting summary for \(meeting). "
            + "Read it with the MeetScribe connector (get_transcript with meeting_id \"\(id)\"). "
            + MeetingLibrary.deliverables(for: metadata)
    }

    /// The chat link for `request`. URLComponents leaves "+" as it is, but a query
    /// decodes it as a space ("C++ guild"), so it is encoded here.
    static func newChatURL(request: String) -> URL? {
        var components = URLComponents()
        components.scheme = "claude"
        components.host = "claude.ai"
        components.path = "/new"
        components.queryItems = [URLQueryItem(name: "q", value: request)]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    /// What the recording row says after the sparkles button was pressed.
    static func sendNotice(_ outcome: ClaudeSendOutcome) -> String {
        switch outcome {
        case .needsTranscript:
            return "Transcribe this recording first: Claude works from the transcript."
        case .notConnected:
            return "Shared with Claude, but MeetScribe is not connected to Claude yet. Connect once, then press the sparkles again."
        case .openDesktopChat:
            return "Opened a new Claude chat with the request typed in: press Return there. "
                + "If the message box is empty, paste (⌘V): the request is on the clipboard."
        case .pasteIntoCode:
            return "Shared. The request is on the clipboard: paste it into Claude Code (⌘V) and press Return."
        case .needsReload(let desktop, let code):
            switch (desktop, code) {
            case (true, true):
                return "Shared, but Claude has not loaded MeetScribe yet. Quit and reopen the Claude app "
                    + "(or start a new Claude Code session), then press the sparkles again. The request is on the clipboard."
            case (true, false):
                return "Shared, but the Claude app has not loaded MeetScribe yet. Quit and reopen the Claude app once, "
                    + "then press the sparkles again. The request is on the clipboard."
            default:
                return "Shared. Start a new Claude Code session (sessions that were already open don't see MeetScribe), "
                    + "then paste the request from the clipboard (⌘V)."
            }
        }
    }

    /// The message after Connect to Claude: what is registered now and, from the fresh
    /// status, whether each Claude still has to load it (a registration that already
    /// pointed at this app needs no restart).
    static func connectedMessage(desktop: Bool, code: Bool, desktopNeedsRestart: Bool, codeNeedsNewSession: Bool) -> String {
        let targets: String
        switch (desktop, code) {
        case (true, true): targets = "the Claude app and Claude Code"
        case (true, false): targets = "the Claude app"
        case (false, true): targets = "Claude Code"
        case (false, false): return "Neither the Claude app nor Claude Code was found on this Mac."
        }
        var message = "MeetScribe is connected to \(targets)."
        if desktop && desktopNeedsRestart {
            message += " Quit and reopen the Claude app once so it loads MeetScribe."
        }
        if code && codeNeedsNewSession {
            message += " In Claude Code, start a new session: sessions that were already open don't see MeetScribe."
        }
        if !(desktop && desktopNeedsRestart) && !(code && codeNeedsNewSession) {
            message += " Claude has already loaded it: press ✨ next to a meeting."
        }
        return message
    }

    /// The command that registers the connector with Claude Code by hand.
    static func manualCodeCommand(toolPath: String) -> String {
        "claude mcp add -s user \(ClaudeConfig.serverName) -- \"\(toolPath)\""
    }
}
