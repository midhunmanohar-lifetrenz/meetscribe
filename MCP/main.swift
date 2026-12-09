import Foundation

// meetscribe-mcp: the MeetScribe connector for Claude (Model Context Protocol over
// stdio). Claude starts this tool itself; stdout carries only protocol messages, so
// anything else goes to the unified log.
//
// For testing only, two environment variables point it elsewhere:
//   MEETSCRIBE_RECORDINGS=/path/to/Recordings   a different recordings folder
//   MEETSCRIBE_SHARE_ALL=1                      show every meeting, shared or not

let environment = ProcessInfo.processInfo.environment
let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
let store = environment["MEETSCRIBE_RECORDINGS"].map { RecordingStore(root: URL(fileURLWithPath: $0, isDirectory: true)) } ?? RecordingStore()
let shareAllOverride = environment["MEETSCRIBE_SHARE_ALL"] == "1"

let server = MCPServer(
    version: version,
    onInitialize: { client, clientVersion in
        // Lets MeetScribe show that Claude has loaded the connector (not in test runs).
        if environment["MEETSCRIBE_RECORDINGS"] == nil {
            ConnectorHeartbeat.record(client: client, version: clientVersion)
        }
        Log.app.notice("Connector opened by \(client, privacy: .public) \(clientVersion ?? "", privacy: .public)")
    },
    makeLibrary: {
        MeetingLibrary(store: store, includeAllMeetings: shareAllOverride || MeetingLibrary.shareAllSetting())
    }
)
Log.app.notice("MeetScribe connector started (version \(version, privacy: .public))")

while let line = readLine(strippingNewline: true) {
    guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
    if let response = server.handle(line: line) {
        FileHandle.standardOutput.write(Data((response + "\n").utf8))
    }
}
Log.app.notice("MeetScribe connector stopped")
