import XCTest

/// MeetingLibrary, the MCP server and the Claude config merge.
final class ConnectorTests: XCTestCase {
    private struct Fixture {
        let store: RecordingStore
        let shared: StoredSession
        let privateOne: StoredSession
    }

    /// Two transcribed meetings: one shared with Claude, one not.
    private func makeFixture() throws -> Fixture {
        let store = RecordingStore(root: try TestAudio.tempFolder())
        func make(_ title: String, minutesAgo: Double, shared: Bool, text: String) throws -> StoredSession {
            let started = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - minutesAgo * 60).rounded(.down))
            let folder = try store.makeSessionFolder(title: title, startedAt: started)
            var metadata = SessionMetadata(title: title, startedAt: started, captureSource: "All Mac audio",
                                           microphoneEnabled: true, tracks: [], appVersion: "test",
                                           participants: ["Vandha"])
            metadata.status = .ready
            metadata.duration = 600
            metadata.sharedWithClaude = shared
            metadata.transcript = TranscriptInfo(status: .ready, language: "en_IN", engine: "Fake",
                                                 markdownFile: "transcript.md", jsonFile: "transcript.json")
            try store.save(metadata, in: folder)
            let document = TranscriptDocument(
                meetingID: metadata.id, title: title, startedAt: started, duration: 600, language: "en_IN",
                engine: "Fake", myName: "Midhun", othersName: "Vandha", participants: ["Vandha"],
                turns: [TranscriptTurn(role: .others, speaker: "Vandha", start: 12, end: 15, text: text)],
                segments: [], removedEchoLines: 0, correctedNames: 0, createdAt: Date()
            )
            try TranscribeJob.write(document, to: folder)
            return StoredSession(folder: folder, metadata: metadata)
        }
        let shared = try make("Lab release sync", minutesAgo: 10, shared: true, text: "QA will finish the phlebotomy module by Friday.")
        let privateOne = try make("Salary review", minutesAgo: 5, shared: false, text: "Confidential numbers.")
        return Fixture(store: store, shared: shared, privateOne: privateOne)
    }

    // MARK: MeetingLibrary

    func testOnlySharedMeetingsAreVisibleByDefault() throws {
        let fixture = try makeFixture()
        let library = MeetingLibrary(store: fixture.store, includeAllMeetings: false)
        XCTAssertEqual(library.visibleMeetings().map(\.metadata.title), ["Lab release sync"])
        XCTAssertThrowsError(try library.find(fixture.privateOne.id.uuidString))
        XCTAssertThrowsError(try library.find("Salary"))
        let latest = try library.find("latest")
        XCTAssertEqual(latest.session.id, fixture.shared.id)
        // The newer private meeting is mentioned, but never by name.
        XCTAssertNotNil(latest.note)
        XCTAssertFalse(latest.note?.contains("Salary") ?? true)

        let all = MeetingLibrary(store: fixture.store, includeAllMeetings: true)
        XCTAssertEqual(all.visibleMeetings().count, 2)
        XCTAssertEqual(try all.find("salary").session.id, fixture.privateOne.id)
        XCTAssertEqual(try all.find("latest").session.id, fixture.privateOne.id)
        XCTAssertNil(try all.find("latest").note)
    }

    func testSearchOnlyLooksAtVisibleMeetings() throws {
        let fixture = try makeFixture()
        let library = MeetingLibrary(store: fixture.store, includeAllMeetings: false)
        XCTAssertEqual(library.search("phlebotomy").map(\.at), ["00:12"])
        XCTAssertTrue(library.search("confidential").isEmpty)
    }

    func testSaveDocumentNamingAndOverwrite() throws {
        let fixture = try makeFixture()
        let library = MeetingLibrary(store: fixture.store, includeAllMeetings: false)
        let saved = try library.saveDocument(in: fixture.shared, name: "MOM", content: "# Minutes", overwrite: false)
        XCTAssertEqual(saved.fileName, "MOM.md")
        XCTAssertEqual(saved.relativePath, "documents/MOM.md")
        XCTAssertNil(saved.previousFileName)
        XCTAssertThrowsError(try library.saveDocument(in: fixture.shared, name: "MOM", content: "again", overwrite: false)) { error in
            XCTAssertEqual(error as? LibraryError, .documentExists("MOM.md", previous: "MOM (previous).md", next: "MOM 2"))
        }
        let replaced = try library.saveDocument(in: fixture.shared, name: "MOM", content: "again", overwrite: true)
        XCTAssertEqual(replaced.previousFileName, "MOM (previous).md")
        XCTAssertEqual(fixture.store.documents(in: fixture.shared.folder), ["MOM (previous).md", "MOM.md"])
        let documents = fixture.shared.folder.appendingPathComponent("documents")
        XCTAssertEqual(try String(contentsOf: documents.appendingPathComponent("MOM (previous).md"), encoding: .utf8), "# Minutes")
        XCTAssertEqual(try String(contentsOf: documents.appendingPathComponent("MOM.md"), encoding: .utf8), "again")
        // A second replacement keeps both older versions (nothing is ever deleted).
        let third = try library.saveDocument(in: fixture.shared, name: "MOM", content: "third", overwrite: true)
        XCTAssertEqual(third.previousFileName, "MOM (previous 2).md")
        XCTAssertEqual(try String(contentsOf: documents.appendingPathComponent("MOM (previous).md"), encoding: .utf8), "# Minutes")
        XCTAssertEqual(try String(contentsOf: documents.appendingPathComponent("MOM (previous 2).md"), encoding: .utf8), "again")

        XCTAssertEqual(try MeetingLibrary.documentFileName("Action items.csv"), "Action items.csv")
        XCTAssertEqual(try MeetingLibrary.documentFileName("report.exe"), "report.exe.md")
        XCTAssertEqual(try MeetingLibrary.documentFileName("../../etc/passwd"), "etc passwd.md")
        XCTAssertThrowsError(try MeetingLibrary.documentFileName(".."))
        XCTAssertThrowsError(try MeetingLibrary.documentFileName("   "))
    }

    // MARK: MCP server

    private func server(_ fixture: Fixture, all: Bool = false, appRunning: Bool = true) -> MCPServer {
        MCPServer(version: "test") {
            MeetingLibrary(store: fixture.store, includeAllMeetings: all, appRunningOverride: appRunning)
        }
    }

    private func call(_ server: MCPServer, _ method: String, _ params: [String: Any] = [:], id: Int = 1) -> [String: Any]? {
        let message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        let line = String(decoding: try! JSONSerialization.data(withJSONObject: message), as: UTF8.self)
        guard let response = server.handle(line: line) else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any]
    }

    /// All text content of a tool result, joined, and whether it is an error.
    private func toolText(_ response: [String: Any]?) -> (text: String, isError: Bool) {
        let result = response?["result"] as? [String: Any]
        let texts = (result?["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        return (texts.joined(separator: "\n"), result?["isError"] as? Bool ?? false)
    }

    private func tool(_ server: MCPServer, _ name: String, _ arguments: [String: Any]) -> (text: String, isError: Bool) {
        toolText(call(server, "tools/call", ["name": name, "arguments": arguments]))
    }

    func testInitializeAndListing() throws {
        let server = server(try makeFixture())
        let initialize = call(server, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test"]])
        let result = initialize?["result"] as? [String: Any]
        XCTAssertEqual(result?["protocolVersion"] as? String, "2025-06-18")
        XCTAssertNotNil((result?["capabilities"] as? [String: Any])?["tools"])
        XCTAssertNotNil(result?["instructions"])

        let unknownVersion = call(server, "initialize", ["protocolVersion": "1999-01-01"])
        XCTAssertEqual((unknownVersion?["result"] as? [String: Any])?["protocolVersion"] as? String, MCPServer.defaultProtocolVersion)

        XCTAssertNil(server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertNotNil(call(server, "ping")?["result"])

        let tools = ((call(server, "tools/list")?["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(tools ?? []), ["list_meetings", "get_transcript", "search_transcripts", "get_meeting", "save_document"])
    }

    func testToolsReadSharedMeetingsOnly() throws {
        let fixture = try makeFixture()
        let server = server(fixture)

        let list = toolText(call(server, "tools/call", ["name": "list_meetings", "arguments": [:]]))
        XCTAssertFalse(list.isError)
        XCTAssertTrue(list.text.contains("Lab release sync"))
        XCTAssertFalse(list.text.contains("Salary"))

        let transcript = toolText(call(server, "tools/call", ["name": "get_transcript", "arguments": ["meeting_id": fixture.shared.id.uuidString]]))
        XCTAssertTrue(transcript.text.contains("**[00:12] Vandha:** QA will finish"))
        // The first line names the meeting and its id, so Claude can confirm it and save to it.
        XCTAssertTrue(transcript.text.hasPrefix("Meeting \"Lab release sync\""), transcript.text)
        XCTAssertTrue(transcript.text.contains("meeting_id \(fixture.shared.id.uuidString)"))

        let json = toolText(call(server, "tools/call", ["name": "get_transcript", "arguments": ["meeting_id": "latest", "format": "json"]]))
        XCTAssertTrue(json.text.contains("\"turns\""))

        let hidden = toolText(call(server, "tools/call", ["name": "get_transcript", "arguments": ["meeting_id": fixture.privateOne.id.uuidString]]))
        XCTAssertTrue(hidden.isError)

        let details = toolText(call(server, "tools/call", ["name": "get_meeting", "arguments": ["meeting_id": "Lab"]]))
        XCTAssertTrue(details.text.contains("\"participants\""))
        XCTAssertFalse(details.text.contains(fixture.store.root.path), "no file paths go to Claude")
    }

    func testSaveDocumentTool() throws {
        let fixture = try makeFixture()
        let server = server(fixture)
        let saved = toolText(call(server, "tools/call", ["name": "save_document", "arguments": [
            "meeting_id": fixture.shared.id.uuidString, "name": "MOM", "content": "# MOM\n- Decision",
        ]]))
        XCTAssertFalse(saved.isError, saved.text)
        // A plain "MOM" is saved under the meeting's name.
        XCTAssertEqual(fixture.store.documents(in: fixture.shared.folder), ["MOM - Lab release sync.md"])
        XCTAssertTrue(saved.text.contains("MOM - Lab release sync.md"), saved.text)

        let again = toolText(call(server, "tools/call", ["name": "save_document", "arguments": [
            "meeting_id": fixture.shared.id.uuidString, "name": "MOM", "content": "new",
        ]]))
        XCTAssertTrue(again.isError)
        XCTAssertTrue(again.text.contains("overwrite"))
        XCTAssertTrue(again.text.contains("\"MOM - Lab release sync 2\""), again.text)

        let replaced = tool(server, "save_document", ["meeting_id": fixture.shared.id.uuidString, "name": "MOM", "content": "new", "overwrite": true])
        XCTAssertFalse(replaced.isError, replaced.text)
        XCTAssertTrue(replaced.text.contains("MOM - Lab release sync (previous).md"), replaced.text)

        let second = tool(server, "save_document", ["meeting_id": fixture.shared.id.uuidString, "name": "MOM 2", "content": "v2"])
        XCTAssertFalse(second.isError, second.text)
        XCTAssertTrue(fixture.store.documents(in: fixture.shared.folder).contains("MOM - Lab release sync 2.md"))
        XCTAssertFalse(replaced.text.contains(fixture.store.root.path), "no file paths go to Claude")

        // Only an id is accepted, so a document can never land with the wrong meeting.
        for reference in ["latest", "Lab release sync", ""] {
            let byTitle = tool(server, "save_document", ["meeting_id": reference, "name": "Notes", "content": "x"])
            XCTAssertTrue(byTitle.isError, reference)
            XCTAssertTrue(byTitle.text.contains("meeting_id"), byTitle.text)
        }
        let hidden = tool(server, "save_document", ["meeting_id": fixture.privateOne.id.uuidString, "name": "Notes", "content": "x"])
        XCTAssertTrue(hidden.isError)
        XCTAssertTrue(fixture.store.documents(in: fixture.privateOne.folder).isEmpty)
    }

    func testSaveDocumentIsMarkedDestructive() {
        let save = MCPServer.tools.first { $0["name"] as? String == "save_document" }
        let annotations = save?["annotations"] as? [String: Any]
        XCTAssertEqual(annotations?["destructiveHint"] as? Bool, true)
        XCTAssertEqual(annotations?["readOnlyHint"] as? Bool, false)
    }

    func testAmbiguousAndExactTitles() throws {
        let store = RecordingStore(root: try TestAudio.tempFolder())
        func make(_ title: String, minutesAgo: Double) throws -> StoredSession {
            let started = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - minutesAgo * 60).rounded(.down))
            let folder = try store.makeSessionFolder(title: title, startedAt: started)
            var metadata = SessionMetadata(title: title, startedAt: started, captureSource: "All Mac audio",
                                           microphoneEnabled: true, tracks: [], appVersion: "test")
            metadata.status = .ready
            metadata.sharedWithClaude = true
            metadata.sharedAt = started
            try store.save(metadata, in: folder)
            return StoredSession(folder: folder, metadata: metadata)
        }
        let sync1 = try make("Weekly sync", minutesAgo: 60 * 24 * 7)
        let sync2 = try make("Weekly sync", minutesAgo: 60)
        let qa = try make("QA weekly sync review", minutesAgo: 30)
        let library = MeetingLibrary(store: store, includeAllMeetings: false)

        // Two meetings with the same title: Claude must ask, not guess.
        XCTAssertThrowsError(try library.find("weekly sync")) { error in
            guard case .ambiguous(_, let candidates)? = error as? LibraryError else { return XCTFail("\(error)") }
            XCTAssertEqual(candidates.count, 2)
            XCTAssertTrue(candidates.contains { $0.contains(sync1.id.uuidString) })
            XCTAssertTrue(candidates.contains { $0.contains(sync2.id.uuidString) })
        }
        // An exact title wins over titles that merely contain the text.
        XCTAssertEqual(try library.find("QA weekly sync review").session.id, qa.id)
        XCTAssertEqual(try library.find("review").session.id, qa.id)

        // "latest" is the meeting shared most recently, even when it is older.
        try store.update(folder: sync1.folder) { $0.sharedAt = Date() }
        XCTAssertEqual(try library.find("latest").session.id, sync1.id)
    }

    func testLatestIsNotSkippedWhileItIsBeingTranscribed() throws {
        let fixture = try makeFixture()
        try fixture.store.update(folder: fixture.privateOne.folder) {
            $0.sharedWithClaude = true
            $0.sharedAt = Date()
            $0.transcript?.status = .running
        }
        try FileManager.default.removeItem(at: fixture.privateOne.folder.appendingPathComponent("transcript.md"))
        try FileManager.default.removeItem(at: fixture.privateOne.folder.appendingPathComponent("transcript.json"))
        let result = tool(server(fixture), "get_transcript", ["meeting_id": "latest"])
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("being transcribed"), result.text)
        XCTAssertTrue(result.text.contains("Salary review"), "names the meeting it means")
        // MeetScribe is not running: the job was interrupted, not in progress.
        let stale = tool(server(fixture, appRunning: false), "get_transcript", ["meeting_id": "latest"])
        XCTAssertTrue(stale.text.contains("interrupted"), stale.text)
        XCTAssertTrue(stale.text.contains("open MeetScribe"), stale.text)
    }

    func testTranscriptStatusInSummaries() throws {
        let fixture = try makeFixture()
        let library = MeetingLibrary(store: fixture.store, includeAllMeetings: true)
        try fixture.store.update(folder: fixture.shared.folder) { $0.transcript?.status = .failed }
        let failedRerun = StoredSession(folder: fixture.shared.folder, metadata: try fixture.store.load(folder: fixture.shared.folder))
        XCTAssertEqual(library.summary(of: failedRerun).transcript, "ready (last re-run failed)")
        try FileManager.default.removeItem(at: fixture.shared.folder.appendingPathComponent("transcript.json"))
        XCTAssertEqual(library.summary(of: failedRerun).transcript, "failed")
    }

    func testListQueryWithoutMatchesIsNotNothingShared() throws {
        let fixture = try makeFixture()
        let server = server(fixture)
        let none = tool(server, "list_meetings", ["query": "retro"])
        XCTAssertFalse(none.text.contains("No meetings are shared"), none.text)
        XCTAssertTrue(none.text.contains("1 meeting is available"), none.text)
        // Participants and dates match too, ignoring case and accents.
        XCTAssertTrue(tool(server, "list_meetings", ["query": "vandha"]).text.contains("Lab release sync"))
        let day = MeetingLibrary.localTime(fixture.shared.metadata.startedAt).prefix(10)
        XCTAssertTrue(tool(server, "list_meetings", ["query": String(day)]).text.contains("Lab release sync"))
        // search_transcripts with nothing shared explains how to share.
        let empty = RecordingStore(root: try TestAudio.tempFolder())
        let bare = MCPServer(version: "test") { MeetingLibrary(store: empty, includeAllMeetings: false) }
        XCTAssertTrue(tool(bare, "search_transcripts", ["query": "release"]).text.contains("No meetings are shared"))
    }

    func testLatestWithShareAllPrefersAMeetingSharedAfterTheNewestRecording() throws {
        let fixture = try makeFixture()
        let all = MeetingLibrary(store: fixture.store, includeAllMeetings: true)
        // Newest recording wins when nothing was shared after it ended…
        XCTAssertEqual(try all.find("latest").session.id, fixture.privateOne.id)
        // …but a meeting shared later (✨ on an older meeting) is the one meant.
        try fixture.store.update(folder: fixture.shared.folder) { $0.sharedAt = Date().addingTimeInterval(60) }
        XCTAssertEqual(try all.find("latest").session.id, fixture.shared.id)
    }

    func testLimitIsClampedSafely() {
        XCTAssertEqual(MCPServer.limit([:], default: 20), 20)
        XCTAssertEqual(MCPServer.limit(["limit": 7], default: 20), 7)
        XCTAssertEqual(MCPServer.limit(["limit": 7.9], default: 20), 7)
        XCTAssertEqual(MCPServer.limit(["limit": 1e300], default: 20), 100, "must not trap")
        XCTAssertEqual(MCPServer.limit(["limit": -1e300], default: 20), 1)
        XCTAssertEqual(MCPServer.limit(["limit": 0], default: 20), 1)
        XCTAssertEqual(MCPServer.limit(["limit": "ten"], default: 20), 20)
        XCTAssertEqual(MCPServer.limit(["limit": Double.infinity], default: 20), 20)
        // Over the wire: a huge number in JSON.
        let server = MCPServer(version: "test") { MeetingLibrary(store: RecordingStore(root: URL(fileURLWithPath: "/nonexistent")), includeAllMeetings: true) }
        let response = server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_meetings","arguments":{"limit":1e308}}}"#)
        XCTAssertNotNil(response)
    }

    func testEmptyLibraryExplainsHowToShare() throws {
        let store = RecordingStore(root: try TestAudio.tempFolder())
        let server = MCPServer(version: "test") { MeetingLibrary(store: store, includeAllMeetings: false) }
        let list = toolText(call(server, "tools/call", ["name": "list_meetings", "arguments": [:]]))
        XCTAssertTrue(list.text.contains("Send to Claude"))
    }

    func testPromptsAndErrors() throws {
        let server = server(try makeFixture())
        let prompts = (call(server, "prompts/list")?["result"] as? [String: Any])?["prompts"] as? [[String: Any]]
        XCTAssertEqual(prompts?.first?["name"] as? String, "meeting_minutes")
        let prompt = call(server, "prompts/get", ["name": "meeting_minutes", "arguments": ["meeting": "Lab"]])
        let messages = (prompt?["result"] as? [String: Any])?["messages"] as? [[String: Any]]
        let text = (messages?.first?["content"] as? [String: Any])?["text"] as? String
        XCTAssertTrue(text?.contains("action items as a table") ?? false)
        XCTAssertTrue(text?.contains("\"Minutes of Meeting: Lab release sync\"") ?? false, text ?? "")
        XCTAssertTrue(text?.contains("\"Meeting Summary: Lab release sync\"") ?? false, text ?? "")
        XCTAssertTrue(text?.contains("the MOM as \"MOM - Lab release sync\" and the summary as \"Summary - Lab release sync\"") ?? false, text ?? "")
        // A meeting that cannot be found yet: Claude takes the name from the transcript.
        let unknown = call(server, "prompts/get", ["name": "meeting_minutes", "arguments": ["meeting": "No such meeting"]])
        let unknownText = ((((unknown?["result"] as? [String: Any])?["messages"] as? [[String: Any]])?.first?["content"]) as? [String: Any])?["text"] as? String
        XCTAssertTrue(unknownText?.contains("MOM - <the meeting's name>") ?? false, unknownText ?? "")
        XCTAssertTrue(unknownText?.contains("Summary - <the meeting's name>") ?? false, unknownText ?? "")

        XCTAssertEqual(((call(server, "no/such/method")?["error"]) as? [String: Any])?["code"] as? Int, -32601)
        let parse = try JSONSerialization.jsonObject(with: Data((server.handle(line: "{not json") ?? "").utf8)) as? [String: Any]
        XCTAssertEqual((parse?["error"] as? [String: Any])?["code"] as? Int, -32700)
        XCTAssertTrue(toolText(call(server, "tools/call", ["name": "nope"])).isError)
    }

    // MARK: Claude config

    func testDesktopConfigMergeKeepsOtherSettings() throws {
        let existing = Data(#"{"preferences":{"theme":"dark"},"mcpServers":{"other":{"command":"/bin/other"}}}"#.utf8)
        let merged = try ClaudeConfig.addingServer(to: existing, command: "/Applications/MeetScribe.app/Contents/MacOS/meetscribe-mcp")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: merged) as? [String: Any])
        XCTAssertEqual((root["preferences"] as? [String: Any])?["theme"] as? String, "dark")
        let servers = try XCTUnwrap(root["mcpServers"] as? [String: Any])
        XCTAssertNotNil(servers["other"])
        XCTAssertEqual(ClaudeConfig.registeredCommand(in: merged), "/Applications/MeetScribe.app/Contents/MacOS/meetscribe-mcp")

        let removed = try ClaudeConfig.removingServer(from: merged)
        XCTAssertNil(ClaudeConfig.registeredCommand(in: removed))
        XCTAssertNotNil(((try JSONSerialization.jsonObject(with: removed) as? [String: Any])?["mcpServers"] as? [String: Any])?["other"])
    }

    func testDesktopConfigFromNothingAndBrokenFiles() throws {
        XCTAssertEqual(ClaudeConfig.registeredCommand(in: try ClaudeConfig.addingServer(to: nil, command: "/x")), "/x")
        XCTAssertEqual(ClaudeConfig.registeredCommand(in: try ClaudeConfig.addingServer(to: Data("  \n".utf8), command: "/y")), "/y")
        XCTAssertThrowsError(try ClaudeConfig.addingServer(to: Data("{broken".utf8), command: "/x"))
        XCTAssertThrowsError(try ClaudeConfig.addingServer(to: Data(#"{"mcpServers":[1,2]}"#.utf8), command: "/x"))
    }
}
