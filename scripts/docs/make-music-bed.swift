// make-music-bed <source video or audio> <out.m4a> <start-end>...
//
// Builds the background-music bed for the training videos from the music-only parts
// of a video (for MeetScribe: the Lifetrenz "Trainer" marketing video, where the
// music plays alone before, between and after the narration). Each part is trimmed
// a little, levelled to the same loudness, faded and cross-faded into one track.
//
//   make-music-bed Trainer.mp4 docs/videos/music-bed.m4a 0-12.3 124.14-143.88 236.88-257.22 449.94-479.7
import AVFoundation
import Foundation

let arguments = CommandLine.arguments
guard arguments.count >= 4 else {
    FileHandle.standardError.write(Data("usage: make-music-bed <source> <out.m4a> <start-end>...\n".utf8))
    exit(2)
}
let source = try AVAudioFile(forReading: URL(fileURLWithPath: arguments[1]))
let format = source.processingFormat
let rate = format.sampleRate
let channels = Int(format.channelCount)
let margin = 0.4          // seconds trimmed next to speech
let crossfade = 1.0       // seconds
let targetRMS: Float = 0.06  // about -24 dBFS

func read(_ start: Double, _ end: Double) throws -> [[Float]] {
    let from = AVAudioFramePosition(start * rate)
    let count = AVAudioFrameCount(max(0, (end - start) * rate))
    source.framePosition = from
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
    try source.read(into: buffer, frameCount: count)
    return (0..<channels).map { Array(UnsafeBufferPointer(start: buffer.floatChannelData![$0], count: Int(buffer.frameLength))) }
}

var bed = [[Float]](repeating: [], count: channels)
for spec in arguments.dropFirst(3) {
    let parts = spec.split(separator: "-").compactMap { Double($0) }
    guard parts.count == 2 else { continue }
    // Keep away from the voice on both sides (not before the very start).
    let start = parts[0] == 0 ? 0 : parts[0] + margin
    let end = parts[1] - margin
    var piece = try read(start, end)
    let frames = piece[0].count
    guard frames > Int(2 * crossfade * rate) else { continue }
    // Level every piece to the same loudness.
    var sum: Float = 0
    for channel in piece { for s in channel { sum += s * s } }
    let rms = sqrt(sum / Float(frames * channels))
    let gain = rms > 0 ? targetRMS / rms : 1
    for c in 0..<channels { for i in 0..<frames { piece[c][i] *= gain } }
    // Equal-power cross-fade into what is already there.
    let fade = Int(crossfade * rate)
    if bed[0].isEmpty {
        bed = piece
    } else {
        for c in 0..<channels {
            let tail = bed[c].count - fade
            for i in 0..<fade {
                let t = Float(i) / Float(fade)
                bed[c][tail + i] = bed[c][tail + i] * cos(t * .pi / 2) + piece[c][i] * sin(t * .pi / 2)
            }
            bed[c] += piece[c][fade...]
        }
    }
}
// Short fade-in and fade-out of the whole bed.
let edge = Int(0.5 * rate)
for c in 0..<channels where bed[c].count > 2 * edge {
    for i in 0..<edge {
        let g = Float(i) / Float(edge)
        bed[c][i] *= g
        bed[c][bed[c].count - 1 - i] *= g
    }
}

do {
    // Scoped so the file is closed (and its header written) before the program ends.
    let outFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels))!
    let out = try AVAudioFile(
        forWriting: URL(fileURLWithPath: arguments[2]),
        settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 160_000],
        commonFormat: .pcmFormatFloat32,
        interleaved: false
    )
    let buffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(bed[0].count))!
    buffer.frameLength = AVAudioFrameCount(bed[0].count)
    for c in 0..<channels {
        bed[c].withUnsafeBufferPointer { buffer.floatChannelData![c].update(from: $0.baseAddress!, count: bed[c].count) }
    }
    try out.write(from: buffer)
}
print(String(format: "music bed: %.1f s, %d channels, %.0f Hz -> %@", Double(bed[0].count) / rate, channels, rate, arguments[2]))
