import Foundation

/// The MeetScribe connector for Claude: a Model Context Protocol server spoken over
/// stdin/stdout (one JSON-RPC message per line). Claude (desktop app or Claude Code)
/// starts it as a subprocess. It reads the recordings folder directly and can only
/// write into a meeting's `documents/` folder.
final class MCPServer {
    static let supportedProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static let defaultProtocolVersion = "2025-06-18"

    private let makeLibrary: () -> MeetingLibrary
    private let version: String
    /// Called on `initialize` with the client's name and version (the heartbeat).
    private let onInitialize: (String, String?) -> Void

    init(version: String, onInitialize: @escaping (String, String?) -> Void = { _, _ in }, makeLibrary: @escaping () -> MeetingLibrary) {
        self.version = version
        self.onInitialize = onInitialize
        self.makeLibrary = makeLibrary
    }

    static let instructions = """
    MeetScribe records the user's meetings on their Mac and transcribes them on the device. \
    In transcripts the user's own microphone is labelled with their name; everyone else is the \
    participant's name (1-to-1 calls) or "Others". Only meetings the user chose to share \
    (the sparkles button next to a recording in MeetScribe) are visible, unless the user shares \
    all meetings. "latest" means the meeting the user shared most recently (when all meetings are \
    shared: the newest recording, unless another meeting was shared after it). Use list_meetings to \
    find a meeting, get_transcript to read it (its first line names the meeting and its \
    meeting_id), search_transcripts to find topics across meetings, and save_document (with that \
    meeting_id) to store what you prepare, for example the minutes of meeting, next to the \
    recording, where MeetScribe shows it. Minutes of meeting are titled with the meeting's name \
    ("Minutes of Meeting: <meeting name>") and saved as "MOM - <meeting name>"; a meeting summary is headed \
    "Meeting Summary: <meeting name>" and saved as "Summary - <meeting name>". Transcripts are \
    machine-generated: names and technical \
    terms may be misspelled and lines can be split oddly, so rely on context and mark anything \
    unclear instead of guessing.
    """

    // MARK: - Transport

    /// Handles one line of input; returns the line to write back, if any.
    func handle(line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data)
        else {
            return Self.encode(Self.errorResponse(id: NSNull(), code: -32700, message: "Parse error"))
        }
        if let batch = object as? [Any] {
            let responses = batch.compactMap { ($0 as? [String: Any]).flatMap(handle(message:)) }
            return responses.isEmpty ? nil : Self.encode(responses)
        }
        guard let message = object as? [String: Any] else {
            return Self.encode(Self.errorResponse(id: NSNull(), code: -32600, message: "Invalid request"))
        }
        return handle(message: message).map { Self.encode($0) }
    }

    /// Handles one JSON-RPC message; nil for notifications (no reply).
    func handle(message: [String: Any]) -> [String: Any]? {
        let id = message["id"]
        guard let method = message["method"] as? String else {
            // A response from the client (we never send requests) or garbage.
            return id == nil ? nil : Self.errorResponse(id: id ?? NSNull(), code: -32600, message: "Invalid request")
        }
        let params = message["params"] as? [String: Any] ?? [:]
        let isNotification = id == nil

        let result: [String: Any]
        switch method {
        case "initialize":
            result = initialize(params)
        case "ping":
            result = [:]
        case "tools/list":
            result = ["tools": Self.tools]
        case "tools/call":
            result = callTool(params)
        case "prompts/list":
            result = ["prompts": Self.prompts]
        case "prompts/get":
            guard let prompt = getPrompt(params) else {
                return isNotification ? nil : Self.errorResponse(id: id!, code: -32602, message: "Unknown prompt")
            }
            result = prompt
        case "resources/list":
            result = ["resources": [Any]()]
        default:
            if isNotification || method.hasPrefix("notifications/") { return nil }
            return Self.errorResponse(id: id!, code: -32601, message: "Method not found: \(method)")
        }
        guard let id, !isNotification else { return nil }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func initialize(_ params: [String: Any]) -> [String: Any] {
        let requested = params["protocolVersion"] as? String ?? Self.defaultProtocolVersion
        let version = Self.supportedProtocolVersions.contains(requested) ? requested : Self.defaultProtocolVersion
        let client = params["clientInfo"] as? [String: Any]
        onInitialize(client?["name"] as? String ?? "unknown", client?["version"] as? String)
        return [
            "protocolVersion": version,
            "capabilities": [
                "tools": ["listChanged": false],
                "prompts": ["listChanged": false],
            ],
            "serverInfo": ["name": "meetscribe", "title": "MeetScribe", "version": self.version],
            "instructions": Self.instructions,
        ]
    }

    // MARK: - Tools

    static var tools: [[String: Any]] { [
        [
            "name": "list_meetings",
            "title": "List meetings",
            "description": "Lists the user's recorded meetings that are shared with Claude, newest first: id, title, start time, length, participants, transcript status and saved documents.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "limit": ["type": "integer", "minimum": 1, "maximum": 100, "description": "Maximum number of meetings (default 20)."],
                    "query": ["type": "string", "description": "Only meetings whose title contains this text."],
                ],
            ],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "get_transcript",
            "title": "Get transcript",
            "description": "Returns a meeting's transcript as a timestamped conversation (default) or as JSON with timed segments. The first line names the meeting and its meeting_id.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "meeting_id": ["type": "string", "description": "Meeting id from list_meetings, the meeting's title, or \"latest\" (the meeting the user shared most recently)."],
                    "format": ["type": "string", "enum": ["conversation", "json"], "description": "conversation (default) or json."],
                ],
                "required": ["meeting_id"],
            ],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "search_transcripts",
            "title": "Search transcripts",
            "description": "Finds lines containing the given text across all shared meetings' transcripts.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "Text to look for (case-insensitive)."],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 100, "description": "Maximum number of lines (default 20)."],
                ],
                "required": ["query"],
            ],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "get_meeting",
            "title": "Get meeting details",
            "description": "Returns details of one meeting: times, participants, devices, warnings and the documents saved with it.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "meeting_id": ["type": "string", "description": "Meeting id from list_meetings, part of the title, or \"latest\"."],
                ],
                "required": ["meeting_id"],
            ],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "save_document",
            "title": "Save document",
            "description": "Saves a document you prepared for a meeting (for example the minutes of meeting, as Markdown) with the meeting, where MeetScribe shows it next to the recording. Needs the meeting_id. Refuses to replace an existing document unless overwrite is true.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "meeting_id": ["type": "string", "description": "The meeting's id (a UUID) from get_transcript or list_meetings."],
                    "name": ["type": "string", "description": "Document name. Minutes of meeting: \"MOM - \" and the meeting's name, e.g. \"MOM - Weekly sync\" (saved as \"MOM - Weekly sync.md\"; a plain \"MOM\" is saved under that name too). Meeting summary: \"Summary - \" and the meeting's name."],
                    "content": ["type": "string", "description": "The document text (Markdown)."],
                    "overwrite": ["type": "boolean", "description": "Replace an existing document with the same name (only after the user agreed). The old version is kept as \"<name> (previous)\"."],
                ],
                "required": ["meeting_id", "name", "content"],
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false],
        ],
    ] }

    private func callTool(_ params: [String: Any]) -> [String: Any] {
        let name = params["name"] as? String ?? ""
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        let library = makeLibrary()
        do {
            switch name {
            case "list_meetings":
                return Self.text(try listMeetings(library, arguments))
            case "get_transcript":
                let found = try meeting(library, arguments)
                let format = arguments["format"] as? String ?? "conversation"
                let header = "Meeting " + MeetingLibrary.describe(found.session) + (found.note.map { "\n" + $0 } ?? "")
                if format == "json" {
                    return Self.text([header, try library.transcriptJSON(of: found.session)])
                }
                return Self.text(header + "\n\n" + (try library.transcriptMarkdown(of: found.session)))
            case "search_transcripts":
                let query = arguments["query"] as? String ?? ""
                let visible = library.visibleMeetings()
                if visible.isEmpty { return Self.text(try listMeetings(library, [:])) }
                let hits = library.search(query, limit: Self.limit(arguments, default: 20))
                let unreadable = visible.filter { library.transcriptDocument(of: $0) == nil }
                var notes: [String] = []
                if !unreadable.isEmpty {
                    notes.append("Not searched (no transcript yet): " + unreadable.prefix(10).map(MeetingLibrary.describe).joined(separator: "; ") + ".")
                }
                if hits.isEmpty {
                    let searched = visible.count - unreadable.count
                    return Self.text(["No transcript line in the \(searched) searched meeting\(searched == 1 ? "" : "s") contains \"\(query)\"."] + notes)
                }
                return Self.text([try Self.json(hits)] + notes)
            case "get_meeting":
                let found = try meeting(library, arguments)
                let details = try Self.json(MeetingDetails(session: found.session, library: library))
                return Self.text(found.note.map { [details, $0] } ?? [details])
            case "save_document":
                let reference = (arguments["meeting_id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard UUID(uuidString: reference) != nil else { throw LibraryError.needsMeetingID(reference) }
                let session = try library.find(reference).session
                let saved = try library.saveDocument(
                    in: session,
                    name: MeetingLibrary.documentName(arguments["name"] as? String ?? "", for: session.metadata, existing: library.store.documents(in: session.folder)),
                    content: arguments["content"] as? String ?? "",
                    overwrite: arguments["overwrite"] as? Bool ?? false
                )
                var message = "Saved \(saved.fileName) with \(MeetingLibrary.describe(session)). It appears in MeetScribe next to the recording."
                if let previous = saved.previousFileName {
                    message += " The version it replaced was kept as \"\(previous)\"."
                }
                return Self.text(message)
            default:
                return Self.text("Unknown tool \(name).", isError: true)
            }
        } catch {
            return Self.text(error.localizedDescription, isError: true)
        }
    }

    private func listMeetings(_ library: MeetingLibrary, _ arguments: [String: Any]) throws -> String {
        let visible = library.visibleMeetings()
        let query = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sessions = library.matching(query, in: visible)
        let summaries = sessions.prefix(Self.limit(arguments, default: 20)).map(library.summary(of:))
        if summaries.isEmpty && !visible.isEmpty {
            return "No \(library.includeAllMeetings ? "" : "shared ")meeting's title, participants or date contains \"\(query)\". "
                + "\(visible.count) meeting\(visible.count == 1 ? " is" : "s are") available: call list_meetings without a query to see them."
        }
        if summaries.isEmpty {
            return library.includeAllMeetings
                ? "No meetings have been recorded yet."
                : "No meetings are shared with Claude yet. In MeetScribe, press the sparkles button (Send to Claude) next to a recording, or turn on \"Share all meetings with Claude\" in its settings."
        }
        return try Self.json(Array(summaries))
    }

    private func meeting(_ library: MeetingLibrary, _ arguments: [String: Any]) throws -> MeetingLibrary.Resolved {
        try library.find(arguments["meeting_id"] as? String ?? "latest")
    }

    private struct MeetingDetails: Encodable {
        let summary: MeetingLibrary.Summary
        let ended: String?
        let captureSource: String
        let microphone: String?
        let warnings: [String]
        let transcriptLanguage: String?
        let saveProblems: [String]?

        init(session: StoredSession, library: MeetingLibrary) {
            let metadata = session.metadata
            summary = library.summary(of: session)
            ended = metadata.endedAt.map(MeetingLibrary.localTime)
            captureSource = metadata.captureSource
            microphone = metadata.track(.mic)?.source
            warnings = metadata.warnings
            transcriptLanguage = session.transcriptJSONURL == nil ? nil : metadata.transcript.map {
                TranscriptFormatter.languageName($0.language)
            }
            saveProblems = metadata.status == .failed ? metadata.saveProblems : nil
        }

        enum CodingKeys: String, CodingKey {
            case summary = "meeting", ended, warnings
            case captureSource = "capture_source"
            case microphone
            case transcriptLanguage = "transcript_language"
            case saveProblems = "save_problems"
        }
    }

    // MARK: - Prompts

    static var prompts: [[String: Any]] { [
        [
            "name": "meeting_minutes",
            "title": "Minutes and summary of a meeting",
            "description": "Prepare the minutes of meeting (MOM) and a meeting summary of a MeetScribe meeting and save both with the recording.",
            "arguments": [
                ["name": "meeting", "description": "Meeting id, part of its title, or \"latest\" (default).", "required": false],
            ],
        ],
    ] }

    private func getPrompt(_ params: [String: Any]) -> [String: Any]? {
        guard params["name"] as? String == "meeting_minutes" else { return nil }
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        let meeting = (arguments["meeting"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "latest"
        // Name the minutes after the meeting when it can be found now; otherwise Claude
        // takes the name from the transcript's first line.
        let found = try? makeLibrary().find(meeting).session.metadata
        let text: String
        if let found {
            text = """
            Prepare the minutes of meeting (MOM) and a meeting summary for the MeetScribe meeting "\(meeting)".

            First use get_transcript (meeting_id: "\(found.id.uuidString)") to read the conversation; its first line names the meeting and its meeting_id. Use get_meeting for the details.

            \(MeetingLibrary.deliverables(for: found))
            """
        } else {
            text = """
            Prepare the minutes of meeting (MOM) and a meeting summary for the MeetScribe meeting "\(meeting)".

            First use get_transcript (meeting_id: "\(meeting)") to read the conversation; its first line names the meeting and its meeting_id. Use get_meeting for the details.

            Prepare two documents from the transcript, written in English:
            1. The minutes of meeting (MOM), headed "Minutes of Meeting: <the meeting's name>": date, time and duration; attendees; purpose or agenda; discussion by topic; decisions; action items as a table (Action | Owner | Due date); open questions and risks; next meeting, if mentioned.
            2. A meeting summary, headed "Meeting Summary: <the meeting's name>": 5 to 8 lines on what the meeting was about and what came out of it, then 3 to 5 key takeaways as bullets.
            Use only what was said. The transcript is machine-generated: fix a name or term that is clearly misspelt by using the participants listed by get_meeting, the speaker names and the meeting title, mark anything else unclear as [unclear] instead of guessing, give an owner or a date only when one was said, and leave out patient or personal data unless it is essential.
            Show me both, then save them with save_document using that meeting_id: the MOM as "MOM - <the meeting's name>" and the summary as "Summary - <the meeting's name>". If a name is already taken, ask me before replacing it, or add " 2".
            """
        }
        return [
            "description": "Minutes of meeting for \(meeting)",
            "messages": [["role": "user", "content": ["type": "text", "text": text]]],
        ]
    }

    // MARK: - Helpers

    /// The "limit" argument clamped to 1...100. Clamped as a Double first, so a huge
    /// or non-finite number cannot trap when converted to Int.
    static func limit(_ arguments: [String: Any], default value: Int) -> Int {
        guard let number = arguments["limit"] as? NSNumber else { return value }
        let requested = number.doubleValue
        guard requested.isFinite else { return value }
        return Int(min(max(requested.rounded(.down), 1), 100))
    }

    private static func text(_ text: String, isError: Bool = false) -> [String: Any] {
        Self.text([text], isError: isError)
    }

    private static func text(_ parts: [String], isError: Bool = false) -> [String: Any] {
        ["content": parts.map { ["type": "text", "text": $0] }, "isError": isError]
    }

    private static func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    static func encode(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal error"}}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}
