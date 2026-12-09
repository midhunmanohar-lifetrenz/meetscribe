// Measures how audio handling changes transcription accuracy, with synthetic speech
// (no microphone, no permission prompts, nothing played aloud, no real meeting).
//
//   scripts/testing/accuracy-bench.sh
//
// Each variant of the same spoken script is transcribed with Apple's on-device
// recogniser, and the word error rate (WER) against the script is printed. Synthetic
// voices are cleaner than real speech: compare the rows with each other, not with
// real-life accuracy.
import AVFoundation
import Foundation
import Speech

let script = """
Good morning everyone. The lab release is planned for Friday, and the phlebotomy module passed quality assurance yesterday. \
Two issues are still open on the barcode labels, which are cut off on the Zebra printers in the sample collection room. \
Vandha will ask the vendor for the updated driver today. If the driver arrives by Wednesday we release on Friday, otherwise we move to Monday. \
Please also review the invoice format for the billing team, and confirm that the haemoglobin and creatinine reference ranges match the new analyser. \
The training for the front desk staff will take place next week, and Midhun will share the user guide before then. \
Are there any questions? If not, thank you all and have a good day.
"""

let rate = 48_000.0
let args = CommandLine.arguments
let voices = args.count > 1 ? Array(args[1...]) : ["Aman", "Rishi", "Daniel", "Eddy (English (UK))"]

func speak(_ text: String, voice: String) throws -> [Float] {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("bench-\(UUID().uuidString).caf")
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

func write(_ samples: [Float], to url: URL, aacBitRate: Int?) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
    let settings: [String: Any] = aacBitRate.map {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: $0]
    } ?? format.settings
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
    try file.write(from: buffer)
}

/// Deterministic noise (the same in every run).
func noise(count: Int, level: Float, seed: UInt64) -> [Float] {
    var state = seed
    return (0..<count).map { _ in
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return (Float(state >> 40) / Float(1 << 24) * 2 - 1) * level
    }
}

func words(_ text: String) -> [String] {
    text.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'") }).map(String.init)
}

func editDistance(_ a: [String], _ b: [String]) -> Int {
    var previous = Array(0...b.count)
    for (i, x) in a.enumerated() {
        var current = [i + 1] + [Int](repeating: 0, count: b.count)
        for (j, y) in b.enumerated() {
            current[j + 1] = min(previous[j + 1] + 1, current[j] + 1, previous[j] + (x == y ? 0 : 1))
        }
        previous = current
    }
    return previous[b.count]
}

func transcribe(_ url: URL, locale: Locale, hints: [String] = []) async throws -> String {
    let audio = try AVAudioFile(forReading: url)
    let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
    let collector = Task { () throws -> String in
        var text = ""
        for try await result in transcriber.results { text += String(result.text.characters) + " " }
        return text
    }
    let context = AnalysisContext()
    if !hints.isEmpty { context.contextualStrings[.general] = hints }
    let analyzer = try await SpeechAnalyzer(inputAudioFile: audio, modules: [transcriber], analysisContext: context, finishAfterFile: true)
    let text = try await collector.value
    withExtendedLifetime(analyzer) {}
    return text
}

guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_IN")),
      await SpeechTranscriber.installedLocales.contains(where: { $0.identifier == locale.identifier || $0.identifier(.bcp47) == locale.identifier(.bcp47) })
else {
    print("The English (India) speech model is not installed; open MeetScribe once and transcribe something, then run again.")
    exit(1)
}

let folder = FileManager.default.temporaryDirectory.appendingPathComponent("accuracy-bench-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: folder) }
let reference = words(script)

struct Variant {
    let name: String
    let bitRate: Int?
    let hints: [String]
    var engine = "speech"          // "speech" (SpeechTranscriber) or "dictation" (DictationTranscriber)
    var customTerms: [String]? = nil   // dictation only: terms for a custom language model
}

/// Dictation recogniser, optionally biased with a custom language model built from `terms`.
func transcribeDictation(_ url: URL, locale: Locale, terms: [String]?, workFolder: URL) async throws -> String {
    var hints: Set<DictationTranscriber.ContentHint> = []
    if let terms {
        let modelURL = workFolder.appendingPathComponent("lm-\(UUID().uuidString).bin")
        let data = SFCustomLanguageModelData(locale: locale, identifier: "com.lifetrenz.meetscribe.bench", version: "1") {
            for term in terms { SFCustomLanguageModelData.PhraseCount(phrase: term, count: 10) }
        }
        try await data.export(to: modelURL)
        let configuration = SFSpeechLanguageModel.Configuration(languageModel: modelURL)
        try await SFSpeechLanguageModel.prepareCustomLanguageModel(for: modelURL, clientIdentifier: "com.lifetrenz.meetscribe.bench", configuration: configuration)
        hints.insert(.customizedLanguage(modelConfiguration: configuration))
    }
    let audio = try AVAudioFile(forReading: url)
    let transcriber = DictationTranscriber(locale: locale, contentHints: hints, transcriptionOptions: [.punctuation], reportingOptions: [], attributeOptions: [])
    let collector = Task { () throws -> String in
        var text = ""
        for try await result in transcriber.results { text += String(result.text.characters) + " " }
        return text
    }
    let analyzer = try await SpeechAnalyzer(inputAudioFile: audio, modules: [transcriber], finishAfterFile: true)
    let text = try await collector.value
    withExtendedLifetime(analyzer) {}
    return text
}
let names = ["Vandha", "Midhun"]
let variants: [Variant] = [
    Variant(name: "lossless, no hints", bitRate: nil, hints: []),
    Variant(name: "AAC 64 kbps (as saved today), no hints", bitRate: 64_000, hints: []),
    Variant(name: "AAC 128 kbps, no hints", bitRate: 128_000, hints: []),
    Variant(name: "AAC 64, names only (as today)", bitRate: 64_000, hints: names),
    Variant(name: "Dictation engine, AAC 64, plain", bitRate: 64_000, hints: [], engine: "dictation"),
    Variant(name: "Dictation engine, AAC 64, custom vocabulary: names", bitRate: 64_000, hints: [], engine: "dictation", customTerms: names),
    Variant(name: "Dictation engine, AAC 64, custom vocabulary: names + lab terms", bitRate: 64_000, hints: [], engine: "dictation", customTerms: names + ["phlebotomy", "haemoglobin", "creatinine", "Zebra", "barcode", "analyser"]),
]

var spoken: [[Float]] = []
for voice in voices { spoken.append(try speak(script, voice: voice)) }
print("Voices: \(voices.joined(separator: ", ")); \(reference.count) words; locale \(locale.identifier)\n")
print(String(format: "%-50@ %@", "variant" as NSString, voices.map { $0.padding(toLength: 9, withPad: " ", startingAt: 0) }.joined(separator: " ") as NSString) + "  mean WER")

for (v, variant) in variants.enumerated() {
    var errors: [Double] = []
    for (i, samples) in spoken.enumerated() {
        let file = folder.appendingPathComponent("v\(v)-\(i).\(variant.bitRate == nil ? "caf" : "m4a")")
        try write(samples, to: file, aacBitRate: variant.bitRate)
        let text = variant.engine == "dictation"
            ? try await transcribeDictation(file, locale: locale, terms: variant.customTerms, workFolder: folder)
            : try await transcribe(file, locale: locale, hints: variant.hints)
        if ProcessInfo.processInfo.environment["BENCH_SHOW"] != nil, v == 0 || v >= 5 { print("[\(voices[i])] \(text)\n") }
        let heard = words(text)
        errors.append(Double(editDistance(reference, heard)) / Double(reference.count) * 100)
    }
    let cells = errors.map { String(format: "%6.1f%%  ", $0) }.joined()
    print(String(format: "%-50@ %@", variant.name as NSString, cells as NSString) + String(format: " %5.1f%%", errors.reduce(0, +) / Double(errors.count)))
}
