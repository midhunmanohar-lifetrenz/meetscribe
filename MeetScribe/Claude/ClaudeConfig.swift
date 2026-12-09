import Foundation

enum ClaudeConfigError: LocalizedError {
    case invalidConfig

    var errorDescription: String? {
        "The Claude app's settings file is not valid JSON, so MeetScribe left it untouched."
    }
}

/// Pure helpers for the Claude desktop app's `claude_desktop_config.json`
/// (`mcpServers` section). Everything else in the file is preserved.
enum ClaudeConfig {
    static let serverName = "meetscribe"

    /// The config with the MeetScribe connector added (or its path updated).
    static func addingServer(to existing: Data?, command: String) throws -> Data {
        var root = try parse(existing)
        if let current = root["mcpServers"], !(current is [String: Any]) {
            throw ClaudeConfigError.invalidConfig
        }
        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        servers[serverName] = ["command": command, "args": [String]()]
        root["mcpServers"] = servers
        return try serialize(root)
    }

    /// The config without the MeetScribe connector.
    static func removingServer(from existing: Data?) throws -> Data {
        var root = try parse(existing)
        if var servers = root["mcpServers"] as? [String: Any] {
            servers.removeValue(forKey: serverName)
            root["mcpServers"] = servers
        }
        return try serialize(root)
    }

    /// The command registered for MeetScribe, if any.
    static func registeredCommand(in data: Data?) -> String? {
        guard let root = try? parse(data),
              let servers = root["mcpServers"] as? [String: Any],
              let entry = servers[serverName] as? [String: Any]
        else { return nil }
        return entry["command"] as? String
    }

    private static func parse(_ data: Data?) throws -> [String: Any] {
        guard let data, !data.isEmpty,
              !String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClaudeConfigError.invalidConfig
        }
        return object
    }

    private static func serialize(_ root: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
