import AVFAudio
import Foundation
import XCTest

/// Helpers to synthesise audio buffers and temp folders for tests.
enum TestAudio {
    static func tempFolder(_ name: String = #function) throws -> URL {
        let safe = name.replacingOccurrences(of: "()", with: "")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetScribeTests", isDirectory: true)
            .appendingPathComponent("\(safe)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A Float32 buffer filled with a sine wave on every channel.
    static func sine(
        frequency: Double = 440,
        amplitude: Float = 0.5,
        sampleRate: Double = 48_000,
        channels: AVAudioChannelCount = 1,
        frames: AVAudioFrameCount,
        interleaved: Bool = false,
        startFrame: Int = 0
    ) -> AVAudioPCMBuffer {
        // More than two channels needs an explicit channel layout.
        let format = channels <= 2
            ? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: channels, interleaved: interleaved)!
            : AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                interleaved: interleaved,
                channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))!
            )
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let data = buffer.floatChannelData!
        for frame in 0..<Int(frames) {
            let value = amplitude * Float(sin(2 * Double.pi * frequency * Double(startFrame + frame) / sampleRate))
            for channel in 0..<Int(channels) {
                if interleaved {
                    data[0][frame * Int(channels) + channel] = value
                } else {
                    data[channel][frame] = value
                }
            }
        }
        return buffer
    }

    /// Host time `seconds` after `start`.
    static func hostTime(_ start: UInt64, plus seconds: Double) -> UInt64 {
        start + HostClock.ticks(forSeconds: seconds)
    }

    /// Writes `seconds` of a sine wave through a TrackWriter in 10 ms buffers and closes it.
    @discardableResult
    static func writeTrack(
        kind: TrackKind,
        in folder: URL,
        seconds: Double,
        sampleRate: Double,
        frequency: Double,
        amplitude: Float = 0.5,
        close: Bool = true
    ) -> (writer: TrackWriter, summary: TrackWriter.Summary?) {
        let start = HostClock.now()
        let writer = TrackWriter(kind: kind, url: folder.appendingPathComponent(kind.rawFileName), sessionStartHostTime: start)
        let chunk = AVAudioFrameCount(sampleRate / 100)
        let total = Int(seconds * sampleRate)
        var written = 0
        while written < total {
            let frames = AVAudioFrameCount(min(Int(chunk), total - written))
            let buffer = sine(frequency: frequency, amplitude: amplitude, sampleRate: sampleRate, frames: frames, startFrame: written)
            writer.append(buffer, hostTime: hostTime(start, plus: Double(written) / sampleRate))
            written += Int(frames)
        }
        return (writer, close ? writer.close() : nil)
    }

    static func duration(of url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.processingFormat.sampleRate
    }

    /// Reads a whole (small) file as mono Float32 samples.
    static func samples(of url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }
}
