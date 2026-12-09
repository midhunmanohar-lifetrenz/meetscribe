// Creates a synthetic two-person meeting as a MeetScribe recording folder, for the
// live tests (no microphone, no permission prompts, nothing played aloud).
//
//   make-test-meeting <recordings-folder> <title> [--crashed] [--no-echo]
//
// The meeting-audio track is "Vandha" (an Indian English system voice), the
// microphone track is "Midhun" (another voice). Like a call on laptop speakers, the
// microphone track also contains a quieter, slightly delayed copy of the meeting
// audio (echo), unless --no-echo. With --crashed the folder looks like a recording
// whose app was killed mid-meeting: raw .caf tracks and status "recording".
// Prints the new recording's id.
import AVFoundation
import Foundation

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write(Data("usage: make-test-meeting <recordings-folder> <title> [--crashed] [--no-echo]\n".utf8))
    exit(2)
}
let root = URL(fileURLWithPath: arguments[1], isDirectory: true)
let title = arguments[2]
let crashed = arguments.contains("--crashed")
let echo = !arguments.contains("--no-echo")
let rate = 48_000.0

struct Line {
    let speaker: String  // "me" or "them"
    let start: Double
    let text: String
}

let script: [Line] = [
    Line(speaker: "me", start: 0.5, text: "Good morning Vandha. Shall we go through the lab release first?"),
    Line(speaker: "them", start: 5.0, text: "Good morning. Yes. QA finished the phlebotomy module yesterday. Two issues are still open on the barcode labels."),
    Line(speaker: "me", start: 14.0, text: "Which printer are they seeing it on?"),
    Line(speaker: "them", start: 17.5, text: "Only the Zebra printers in the sample collection room. The label is cut off at the bottom."),
    Line(speaker: "me", start: 25.0, text: "Okay. I will ask the vendor for the updated driver today. Can we still release on Friday?"),
    Line(speaker: "them", start: 32.0, text: "If the driver comes by Wednesday, yes. Otherwise we move the release to Monday."),
    Line(speaker: "me", start: 38.5, text: "Agreed. Thank you, Vandha."),
]
let voices = ["me": "Aman", "them": "Rishi"]

func speak(_ text: String, voice: String) throws -> [Float] {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("line-\(UUID().uuidString).caf")
    defer { try? FileManager.default.removeItem(at: file) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    process.arguments = ["-v", voice, "--file-format=caff", "--data-format=LEF32@48000", "-o", file.path, text]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    let audio = try AVAudioFile(forReading: file)
    let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length))!
    try audio.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

var me = [Float](repeating: 0, count: Int(46 * rate))
var them = me
for line in script {
    let samples = try speak(line.text, voice: voices[line.speaker]!)
    let offset = Int(line.start * rate)
    for (i, sample) in samples.enumerated() where offset + i < me.count {
        if line.speaker == "me" { me[offset + i] += sample } else { them[offset + i] += sample }
    }
}
if echo {
    // The laptop microphone hears the speakers: 30 % level, 60 ms later.
    let delay = Int(0.06 * rate)
    for i in delay..<me.count { me[i] += 0.3 * them[i - delay] }
}

func write(_ samples: [Float], to url: URL, aac: Bool) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
    let settings: [String: Any] = aac
        ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000]
        : format.settings
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
    try file.write(from: buffer)
}

let started = Date().addingTimeInterval(-60)
let formatter = DateFormatter()
formatter.locale = Locale(identifier: "en_US_POSIX")
formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
let folder = root.appendingPathComponent("\(formatter.string(from: started)) \(title)", isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

let id = UUID()
let ext = crashed ? "caf" : "m4a"
try write(them, to: folder.appendingPathComponent("system.\(ext)"), aac: !crashed)
try write(me, to: folder.appendingPathComponent("mic.\(ext)"), aac: !crashed)
if !crashed {
    var mixed = me
    for i in mixed.indices { mixed[i] = 0.5 * (mixed[i] + them[i]) }
    try write(mixed, to: folder.appendingPathComponent("meeting.m4a"), aac: true)
}

let iso = ISO8601DateFormatter()
func track(_ kind: String) -> [String: Any] {
    var entry: [String: Any] = [
        "kind": kind, "rawFile": "\(kind).caf", "sampleRate": rate,
        "frames": crashed ? 0 : me.count, "paddedFrames": 0, "peak": 0.5, "source": "Synthetic test",
    ]
    if !crashed { entry["finalFile"] = "\(kind).m4a" }
    return entry
}
var session: [String: Any] = [
    "schemaVersion": 1,
    "id": id.uuidString,
    "title": title,
    "startedAt": iso.string(from: started),
    "status": crashed ? "recording" : "ready",
    "captureSource": "All Mac audio",
    "tappedBundleIDs": [String](),
    "microphoneEnabled": true,
    "tracks": [track("system"), track("mic")],
    "warnings": [String](),
    "appVersion": "test",
    "participants": ["Vandha"],
]
if !crashed {
    session["endedAt"] = iso.string(from: started.addingTimeInterval(Double(me.count) / rate))
    session["mixedFile"] = "meeting.m4a"
    session["duration"] = Double(me.count) / rate
}
let json = try JSONSerialization.data(withJSONObject: session, options: [.prettyPrinted, .sortedKeys])
try json.write(to: folder.appendingPathComponent("session.json"))
print(id.uuidString)
