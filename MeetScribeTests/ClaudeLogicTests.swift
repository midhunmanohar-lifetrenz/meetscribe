import XCTest

/// What the sparkles button does in each Claude situation, and the texts it uses.
final class ClaudeLogicTests: XCTestCase {
    private let connectTime = Date(timeIntervalSince1970: 1_800_000_000)
    private var before: Date { connectTime.addingTimeInterval(-60) }
    private var after: Date { connectTime.addingTimeInterval(60) }

    func testRestartAndNewSessionFlags() {
        var status = ClaudeStatus(desktop: .connected, code: .connected, desktopConnectedAt: connectTime, codeConnectedAt: connectTime)
        XCTAssertTrue(status.desktopNeedsRestart, "never loaded since connecting")
        XCTAssertTrue(status.codeNeedsNewSession)

        status.desktopLastSeen = before
        status.codeLastSeen = before
        XCTAssertTrue(status.desktopNeedsRestart, "loaded before connecting: still the old list")
        XCTAssertTrue(status.codeNeedsNewSession)

        status.desktopLastSeen = after
        status.codeLastSeen = after
        XCTAssertFalse(status.desktopNeedsRestart)
        XCTAssertFalse(status.codeNeedsNewSession)

        // Seen at some point and no connect time recorded: assume loaded.
        let old = ClaudeStatus(desktop: .connected, code: .notConnected, desktopLastSeen: before)
        XCTAssertFalse(old.desktopNeedsRestart)
        XCTAssertFalse(ClaudeStatus(desktop: .notConnected, code: .outdated).desktopNeedsRestart)
        XCTAssertTrue(ClaudeStatus(desktop: .notConnected, code: .outdated).needsAttention)
        XCTAssertFalse(ClaudeStatus(desktop: .connected, code: .notInstalled).needsAttention)
    }

    func testSendOutcomes() {
        let loadedDesktop = ClaudeStatus(desktop: .connected, code: .notInstalled, desktopLastSeen: after, desktopConnectedAt: connectTime)
        let unloadedDesktop = ClaudeStatus(desktop: .connected, code: .notInstalled, desktopConnectedAt: connectTime)
        let loadedCode = ClaudeStatus(desktop: .notInstalled, code: .connected, codeLastSeen: after, codeConnectedAt: connectTime)
        let unloadedBoth = ClaudeStatus(desktop: .connected, code: .connected, desktopConnectedAt: connectTime, codeConnectedAt: connectTime)
        let unloadedCode = ClaudeStatus(desktop: .notConnected, code: .connected, codeConnectedAt: connectTime)
        let nothing = ClaudeStatus(desktop: .notConnected, code: .notInstalled)

        XCTAssertEqual(loadedDesktop.sendOutcome(hasTranscript: false), .needsTranscript)
        XCTAssertEqual(nothing.sendOutcome(hasTranscript: true), .notConnected)
        XCTAssertEqual(ClaudeStatus(desktop: .outdated, code: .outdated).sendOutcome(hasTranscript: true), .notConnected)
        XCTAssertEqual(loadedDesktop.sendOutcome(hasTranscript: true), .openDesktopChat)
        XCTAssertEqual(loadedCode.sendOutcome(hasTranscript: true), .pasteIntoCode)
        XCTAssertEqual(unloadedDesktop.sendOutcome(hasTranscript: true), .needsReload(desktop: true, code: false))
        XCTAssertEqual(unloadedCode.sendOutcome(hasTranscript: true), .needsReload(desktop: false, code: true))
        XCTAssertEqual(unloadedBoth.sendOutcome(hasTranscript: true), .needsReload(desktop: true, code: true))
        // The Claude app still needs a restart, but Claude Code already has it.
        var mixed = unloadedBoth
        mixed.codeLastSeen = after
        XCTAssertEqual(mixed.sendOutcome(hasTranscript: true), .pasteIntoCode)
    }

    func testEveryOutcomeSaysSomething() {
        let outcomes: [ClaudeSendOutcome] = [
            .needsTranscript, .notConnected, .openDesktopChat, .pasteIntoCode,
            .needsReload(desktop: true, code: true), .needsReload(desktop: true, code: false), .needsReload(desktop: false, code: true),
        ]
        let texts = outcomes.map(ClaudeRequests.sendNotice)
        XCTAssertEqual(Set(texts).count, outcomes.count, "each situation has its own message")
        XCTAssertTrue(ClaudeRequests.sendNotice(.needsReload(desktop: true, code: false)).contains("Quit and reopen the Claude app"))
        XCTAssertTrue(ClaudeRequests.sendNotice(.needsReload(desktop: false, code: true)).contains("new Claude Code session"))
        XCTAssertTrue(ClaudeRequests.sendNotice(.openDesktopChat).contains("clipboard"), "fallback when the chat opens empty")
    }

    func testConnectedMessagesMatchWhatWasRegisteredAndLoaded() {
        func message(_ desktop: Bool, _ code: Bool, restart: Bool = true, newSession: Bool = true) -> String {
            ClaudeRequests.connectedMessage(desktop: desktop, code: code, desktopNeedsRestart: restart, codeNeedsNewSession: newSession)
        }
        XCTAssertTrue(message(true, false).contains("Quit and reopen the Claude app"))
        XCTAssertFalse(message(true, false).contains("Claude Code"))
        XCTAssertTrue(message(false, true).contains("new session"))
        XCTAssertFalse(message(false, true).contains("Quit and reopen"))
        let both = message(true, true)
        XCTAssertTrue(both.contains("Quit and reopen") && both.contains("new session"))
        // Pressing Connect again when Claude already has it loaded: nothing to restart.
        let again = message(true, true, restart: false, newSession: false)
        XCTAssertFalse(again.contains("Quit and reopen"))
        XCTAssertFalse(again.contains("new session"))
        XCTAssertTrue(again.contains("already loaded"))
        XCTAssertEqual(message(false, false), "Neither the Claude app nor Claude Code was found on this Mac.")
    }

    func testRequestNamesTheMeetingAndTheMinutes() {
        var metadata = SessionMetadata(
            title: "Lab release sync", startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            captureSource: "All Mac audio", microphoneEnabled: true, tracks: [], appVersion: "test",
            participants: ["Vandha"]
        )
        metadata.status = .ready
        let request = ClaudeRequests.minutesRequest(for: metadata)
        XCTAssertTrue(request.contains("\"Lab release sync\""))
        XCTAssertTrue(request.contains(metadata.id.uuidString), "titles repeat; the id does not")
        XCTAssertTrue(request.contains("\"Minutes of Meeting: Lab release sync\""), request)
        XCTAssertTrue(request.contains("\"MOM - Lab release sync\""), request)
        XCTAssertTrue(request.contains("\"MOM - Lab release sync 2\""), request)
        XCTAssertTrue(request.contains("\"Meeting Summary: Lab release sync\""), request)
        XCTAssertTrue(request.contains("\"Summary - Lab release sync\"") && request.contains("\"Summary - Lab release sync 2\""), request)
        XCTAssertTrue(request.contains("minutes of meeting (MOM) and a meeting summary"))
        for part in ["attendees", "decisions", "action items as a table", "[unclear]", "5 to 8 lines", "key takeaways"] {
            XCTAssertTrue(request.contains(part), "the request asks for \(part)")
        }
        XCTAssertLessThan(request.count, 2200, "it travels in a link")
        XCTAssertFalse(request.contains("Vandha"), "participants' names are not sent")

        // Untitled: named by its time; the minutes are plain "MOM".
        var untitled = metadata
        untitled.title = "Meeting"
        let plain = ClaudeRequests.minutesRequest(for: untitled)
        XCTAssertTrue(plain.contains("meeting of \(ClaudeRequests.meetingTime(untitled.startedAt))"), plain)
        XCTAssertTrue(plain.contains("\"MOM\""), plain)
        XCTAssertTrue(plain.contains("\"MOM 2\""), plain)

        XCTAssertEqual(
            ClaudeRequests.manualCodeCommand(toolPath: "/Applications/MeetScribe.app/Contents/MacOS/meetscribe-mcp"),
            "claude mcp add -s user meetscribe -- \"/Applications/MeetScribe.app/Contents/MacOS/meetscribe-mcp\""
        )
    }

    func testMinutesAreNamedAfterTheMeeting() {
        var metadata = SessionMetadata(title: "Site Config KFC", startedAt: Date(), captureSource: "x",
                                       microphoneEnabled: true, tracks: [], appVersion: "test")
        XCTAssertEqual(MeetingLibrary.minutesName(for: metadata), "MOM - Site Config KFC")
        XCTAssertEqual(MeetingLibrary.documentName("MOM", for: metadata), "MOM - Site Config KFC")
        XCTAssertEqual(MeetingLibrary.documentName(" mom.md ", for: metadata), "MOM - Site Config KFC.md")
        XCTAssertEqual(MeetingLibrary.documentName("Minutes of meeting", for: metadata), "MOM - Site Config KFC")
        XCTAssertEqual(MeetingLibrary.documentName("MOM 2", for: metadata), "MOM - Site Config KFC 2")
        XCTAssertEqual(MeetingLibrary.documentName("MOM (3)", for: metadata), "MOM - Site Config KFC 3")
        XCTAssertEqual(MeetingLibrary.documentName("MOM - Site Config KFC", for: metadata), "MOM - Site Config KFC")
        XCTAssertEqual(MeetingLibrary.documentName("MOM - draft", for: metadata), "MOM - draft", "Claude's own name is kept")
        XCTAssertEqual(MeetingLibrary.documentName("Action items", for: metadata), "Action items")
        XCTAssertEqual(MeetingLibrary.documentName("Summary", for: metadata), "Summary - Site Config KFC")
        XCTAssertEqual(MeetingLibrary.documentName("meeting summary.md", for: metadata), "Summary - Site Config KFC.md")
        XCTAssertEqual(MeetingLibrary.documentName("Summary 2", for: metadata), "Summary - Site Config KFC 2")
        XCTAssertEqual(MeetingLibrary.documentName("Summary - Site Config KFC", for: metadata), "Summary - Site Config KFC")
        XCTAssertEqual(MeetingLibrary.documentName("Summary of results", for: metadata), "Summary of results", "Claude's own name is kept")
        XCTAssertEqual(MeetingLibrary.documentName("Momentum notes", for: metadata), "Momentum notes")
        metadata.title = "Meeting"
        XCTAssertNil(MeetingLibrary.meetingName(metadata))
        XCTAssertEqual(MeetingLibrary.minutesName(for: metadata), "MOM")
        XCTAssertEqual(MeetingLibrary.documentName("MOM", for: metadata), "MOM")
    }

    func testLongAndAwkwardMeetingNamesKeepTheirVersionNumber() {
        var metadata = SessionMetadata(title: "Lifetrenz LIS phlebotomy module release planning and QA sync", startedAt: Date(),
                                       captureSource: "x", microphoneEnabled: true, tracks: [], appVersion: "test")
        let first = (try? MeetingLibrary.documentFileName(MeetingLibrary.minutesName(for: metadata))) ?? ""
        let second = (try? MeetingLibrary.documentFileName(MeetingLibrary.minutesName(for: metadata, number: 2))) ?? ""
        XCTAssertNotEqual(first, second, "a long name must not swallow the \" 2\"")
        XCTAssertTrue(second.hasSuffix(" 2.md"))
        metadata.title = "2026"
        XCTAssertEqual(MeetingLibrary.documentName("MOM - 2026", for: metadata), "MOM - 2026", "the name the app asks for is kept")
        XCTAssertEqual(MeetingLibrary.documentName("MOM 2", for: metadata), "MOM - 2026 2")
        metadata.title = "Weekly sync"
        XCTAssertEqual(MeetingLibrary.documentName("MOM", for: metadata, existing: ["MOM.md"]), "MOM", "an older MOM.md is replaced, not duplicated")
        XCTAssertEqual(MeetingLibrary.documentName("MOM", for: metadata, existing: ["Other.md"]), "MOM - Weekly sync")
        metadata.title = "Meeting"
        XCTAssertEqual(MeetingLibrary.documentName("Minutes", for: metadata), "MOM")
        XCTAssertEqual(MeetingLibrary.minutesHeading(for: metadata), "Minutes of Meeting: " + MeetingLibrary.readableTime(metadata.startedAt))
    }

    func testChatLinkKeepsPlusSigns() throws {
        let request = "Minutes for \"C++ guild\" & Q3+Q4 #1 100%"
        let url = try XCTUnwrap(ClaudeRequests.newChatURL(request: request))
        // How a query is decoded: "+" would become a space, "%2B" stays a plus.
        let query = try XCTUnwrap(url.query)
        XCTAssertFalse(query.contains("+"))
        let decoded = query.dropFirst(2).removingPercentEncoding
        XCTAssertEqual(decoded, request)
    }

    /// Launcher chains seen on this Mac: the Claude app starts the connector through its
    /// "disclaimer" helper; Claude Code (also the copy inside the Claude app) through `claude`.
    func testConnectorLauncherClassification() {
        XCTAssertEqual(ConnectorProcesses.classify(launcherPaths: [
            "/Applications/Claude.app/Contents/Helpers/disclaimer",
            "/Applications/Claude.app/Contents/MacOS/Claude",
        ]), .desktop)
        XCTAssertEqual(ConnectorProcesses.classify(launcherPaths: [
            "/Users/me/Library/Application Support/Claude/claude-code/2.1.334/0a42002829ef/claude.app/Contents/MacOS/claude",
            "/Applications/Claude.app/Contents/Helpers/disclaimer",
            "/Applications/Claude.app/Contents/MacOS/Claude",
        ]), .code)
        XCTAssertEqual(ConnectorProcesses.classify(launcherPaths: ["/Users/me/.local/share/claude/versions/2.1.251", "/bin/zsh"]), .code)
        XCTAssertNil(ConnectorProcesses.classify(launcherPaths: ["/bin/zsh", "/usr/bin/login"]), "a test run from Terminal is no Claude")
        // Listing the running connectors never fails, whatever runs on this Mac.
        XCTAssertTrue(ConnectorProcesses.running().allSatisfy { $0.started <= Date() })
    }

    func testHeartbeatRecordsEachClient() throws {
        let url = try TestAudio.tempFolder().appendingPathComponent("connector.json")
        ConnectorHeartbeat.record(client: "claude-ai", version: "1.0", at: before, to: url)
        ConnectorHeartbeat.record(client: "claude-code", version: "2.1", at: after, to: url)
        let entries = ConnectorHeartbeat.load(from: url)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(ConnectorHeartbeat.lastSeen(code: false, in: entries), before)
        XCTAssertEqual(ConnectorHeartbeat.lastSeen(code: true, in: entries), after)
        XCTAssertTrue(ConnectorHeartbeat.load(from: url.appendingPathExtension("missing")).isEmpty)
        // Other hosts that start the connector count for neither Claude.
        ConnectorHeartbeat.record(client: "Visual Studio Code", version: "1", at: after.addingTimeInterval(600), to: url)
        ConnectorHeartbeat.record(client: "cursor-vscode", version: "1", at: after.addingTimeInterval(600), to: url)
        let withOthers = ConnectorHeartbeat.load(from: url)
        XCTAssertEqual(ConnectorHeartbeat.lastSeen(code: false, in: withOthers), before)
        XCTAssertEqual(ConnectorHeartbeat.lastSeen(code: true, in: withOthers), after)
    }
}
