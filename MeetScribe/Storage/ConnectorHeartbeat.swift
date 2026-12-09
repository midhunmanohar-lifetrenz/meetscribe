import Foundation

/// The connector notes when each Claude client last started it, so MeetScribe can tell
/// "connected and in use" from "connected, but Claude has not loaded it yet" (the
/// Claude desktop app only reads its connector list when it starts).
///
/// Stored in ~/Library/Application Support/MeetScribe/connector.json:
///     { "claude-ai": { "client": "claude-ai", "version": "…", "lastSeen": "…" }, … }
enum ConnectorHeartbeat {
    struct Entry: Codable, Equatable, Sendable {
        var client: String
        var version: String?
        var lastSeen: Date
    }

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MeetScribe", isDirectory: true)
            .appendingPathComponent("connector.json")
    }

    static func load(from url: URL = defaultURL) -> [String: Entry] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: Entry].self, from: data)) ?? [:]
    }

    static func record(client: String, version: String?, at date: Date = Date(), to url: URL = defaultURL) {
        var entries = load(from: url)
        let name = client.isEmpty ? "unknown" : client
        entries[name] = Entry(client: name, version: version, lastSeen: date)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// Claude Code identifies itself as "claude-code", the Claude app as "claude-ai".
    /// Other hosts that may start the connector (VS Code, Cursor, an MCP inspector) are
    /// recorded but count for neither.
    static func isClaudeCode(_ client: String) -> Bool {
        let name = client.lowercased()
        return name.hasPrefix("claude") && name.contains("code")
    }

    static func isClaudeApp(_ client: String) -> Bool {
        let name = client.lowercased()
        return name.hasPrefix("claude") && !name.contains("code")
    }

    static func lastSeen(code: Bool, in entries: [String: Entry]) -> Date? {
        entries.values
            .filter { code ? isClaudeCode($0.client) : isClaudeApp($0.client) }
            .map(\.lastSeen)
            .max()
    }
}
