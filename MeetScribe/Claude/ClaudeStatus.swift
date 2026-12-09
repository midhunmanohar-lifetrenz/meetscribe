import Foundation

/// How MeetScribe's connector is registered with one Claude client.
enum ClaudeLink: Equatable, Sendable {
    case notInstalled
    case notConnected
    case connected
    /// Connected to a different copy of the tool (for example the app moved).
    case outdated
}

/// Where the connector is registered and whether each Claude client has loaded it
/// since. Pure data, so the decisions below can be unit tested.
struct ClaudeStatus: Equatable, Sendable {
    var desktop: ClaudeLink
    var code: ClaudeLink
    /// When each client last started the connector (from the heartbeat file).
    var desktopLastSeen: Date? = nil
    var codeLastSeen: Date? = nil
    /// When Connect to Claude last changed each client's registration.
    var desktopConnectedAt: Date? = nil
    var codeConnectedAt: Date? = nil

    var anyConnected: Bool { desktop == .connected || code == .connected }

    var needsAttention: Bool {
        [desktop, code].contains(.notConnected) || [desktop, code].contains(.outdated)
    }

    /// The Claude app is registered but has not started the connector since then: it
    /// reads its connector list only when it starts.
    var desktopNeedsRestart: Bool {
        guard desktop == .connected else { return false }
        return Self.notLoaded(lastSeen: desktopLastSeen, connectedAt: desktopConnectedAt)
    }

    /// Claude Code is registered but no session has started the connector since then:
    /// it reads its connector list when a session starts, so sessions that were
    /// already open do not see MeetScribe.
    var codeNeedsNewSession: Bool {
        guard code == .connected else { return false }
        return Self.notLoaded(lastSeen: codeLastSeen, connectedAt: codeConnectedAt)
    }

    private static func notLoaded(lastSeen: Date?, connectedAt: Date?) -> Bool {
        guard let lastSeen else { return true }
        if let connectedAt { return lastSeen < connectedAt }
        return false
    }

    /// What "Send to Claude" should do now.
    func sendOutcome(hasTranscript: Bool) -> ClaudeSendOutcome {
        guard hasTranscript else { return .needsTranscript }
        guard anyConnected else { return .notConnected }
        if desktop == .connected && !desktopNeedsRestart { return .openDesktopChat }
        if code == .connected && !codeNeedsNewSession { return .pasteIntoCode }
        return .needsReload(desktop: desktop == .connected, code: code == .connected)
    }
}

/// The outcome of pressing the sparkles (Send to Claude) button on a recording.
enum ClaudeSendOutcome: Equatable, Sendable {
    /// No transcript yet: Claude works from the transcript.
    case needsTranscript
    /// The connector is not registered anywhere: offer Connect to Claude.
    case notConnected
    /// The Claude app has loaded the connector: open a new chat with the request.
    case openDesktopChat
    /// Claude Code has loaded the connector: paste the request there.
    case pasteIntoCode
    /// Registered, but not loaded yet by the clients marked true.
    case needsReload(desktop: Bool, code: Bool)
}
