// make-video <spec.json>: a narrated slideshow MP4 (1280x720) from screenshots.
//
// spec: {"output": "out.mp4",
//        "voice": "com.apple.siri.natural.Riya",   // a voice identifier, or a `say` voice name
//        "music": "music-bed.m4a", "musicLevel": -10,  // optional: background music, dB under the voice
//        "slides": [{"image": "path.png" | null, "heading": "…", "caption": "…", "narration": "…"}]}
//
// Run it with the swift interpreter (`swift scripts/docs/make-video.swift spec.json`):
// macOS offers its natural neural voices (Siri voices such as Riya) only to signed
// processes, and the interpreter is one. Narration is synthesised into memory; nothing
// is played aloud.
import AppKit
import AVFoundation
import Foundation

struct Slide: Decodable {
    let image: String?
    let heading: String
    let caption: String
    let narration: String
}

struct Spec: Decodable {
    let output: String
    let voice: String
    let music: String?
    let musicLevel: Double?
    let slides: [Slide]
}

let width = 1280, height = 720, fps: Int32 = 10, sampleRate = 48_000.0
let specURL = URL(fileURLWithPath: CommandLine.arguments[1])
let spec = try JSONDecoder().decode(Spec.self, from: Data(contentsOf: specURL))
let base = specURL.deletingLastPathComponent()
let work = FileManager.default.temporaryDirectory.appendingPathComponent("video-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: work) }

// MARK: Narration

/// Mono samples at `sampleRate` from any audio buffer.
func monoSamples(_ buffer: AVAudioPCMBuffer) -> [Float] {
    let target = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
    var input = buffer
    if buffer.format.sampleRate != sampleRate || buffer.format.channelCount != 1 || buffer.format.commonFormat != .pcmFormatFloat32 {
        let converter = AVAudioConverter(from: buffer.format, to: target)!
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * sampleRate / buffer.format.sampleRate) + 1024
        let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity)!
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        input = output
    }
    return Array(UnsafeBufferPointer(start: input.floatChannelData![0], count: Int(input.frameLength)))
}

let neuralVoice = AVSpeechSynthesisVoice.speechVoices().first { $0.identifier == spec.voice }
if neuralVoice == nil {
    FileHandle.standardError.write(Data("make-video: voice \(spec.voice) not available here; using `say`\n".utf8))
}
let synthesizer = AVSpeechSynthesizer()

func narrate(_ text: String) throws -> [Float] {
    if let voice = neuralVoice {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.96
        var samples: [Float] = []
        let done = DispatchSemaphore(value: 0)
        synthesizer.write(utterance) { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength == 0 { done.signal(); return }
            samples += monoSamples(pcm)
        }
        while done.wait(timeout: .now() + 0.02) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return samples
    }
    let file = work.appendingPathComponent("\(UUID().uuidString).caf")
    let say = Process()
    say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    say.arguments = ["-v", spec.voice, "--file-format=caff", "--data-format=LEF32@48000", "-o", file.path, text]
    try say.run()
    say.waitUntilExit()
    let audio = try AVAudioFile(forReading: file)
    let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length))!
    try audio.read(into: buffer)
    return monoSamples(buffer)
}

var voiceTrack: [Float] = []
var speaking: [Bool] = []   // per sample: narration playing (for ducking the music)
var durations: [Double] = []
for slide in spec.slides {
    let speech = try narrate(slide.narration)
    let lead = Int(0.45 * sampleRate), tail = Int(0.7 * sampleRate)
    let total = max(lead + speech.count + tail, Int(3 * sampleRate))
    var chunk = [Float](repeating: 0, count: total)
    var active = [Bool](repeating: false, count: total)
    for (i, s) in speech.enumerated() {
        chunk[lead + i] = s
        active[lead + i] = true
    }
    voiceTrack += chunk
    speaking += active
    durations.append(Double(total) / sampleRate)
}

// Level the voice to about -16 dBFS.
do {
    var sum: Float = 0
    var count = 0
    for (i, s) in voiceTrack.enumerated() where speaking[i] { sum += s * s; count += 1 }
    let rms = count > 0 ? sqrt(sum / Float(count)) : 0
    if rms > 0 {
        let gain = 0.158 / rms
        var peak: Float = 0
        for s in voiceTrack { peak = max(peak, abs(s * gain)) }
        let safe = peak > 0.97 ? gain * 0.97 / peak : gain
        for i in voiceTrack.indices { voiceTrack[i] *= safe }
    }
}

// Background music: looped bed, ducked a little more while the narrator speaks, faded
// in and out, mixed in stereo under the voice.
var left = voiceTrack, right = voiceTrack
if let musicPath = spec.music {
    let musicFile = try AVAudioFile(forReading: URL(fileURLWithPath: musicPath, relativeTo: base))
    let musicBuffer = AVAudioPCMBuffer(pcmFormat: musicFile.processingFormat, frameCapacity: AVAudioFrameCount(musicFile.length))!
    try musicFile.read(into: musicBuffer)
    let channels = Int(musicBuffer.format.channelCount)
    let musicLeft = Array(UnsafeBufferPointer(start: musicBuffer.floatChannelData![0], count: Int(musicBuffer.frameLength)))
    let musicRight = channels > 1 ? Array(UnsafeBufferPointer(start: musicBuffer.floatChannelData![1], count: Int(musicBuffer.frameLength))) : musicLeft
    // The bed is levelled to about -24 dBFS; the voice sits at -16 dBFS.
    let quiet = pow(10, Float((spec.musicLevel ?? -10) + 8) / 20)  // gain while nobody speaks
    let ducked = quiet * 0.6                                         // about 4 dB lower under the voice
    let ramp = Float(1.0 / (0.3 * sampleRate))
    var gain = quiet
    let fadeOut = Int(2.0 * sampleRate)
    for i in voiceTrack.indices {
        let target = speaking[i] ? ducked : quiet
        gain += max(-ramp * quiet, min(ramp * quiet, target - gain))
        var g = gain
        if i < Int(0.5 * sampleRate) { g *= Float(i) / Float(0.5 * sampleRate) }
        if i > voiceTrack.count - fadeOut { g *= Float(voiceTrack.count - i) / Float(fadeOut) }
        let m = i % musicLeft.count
        left[i] += musicLeft[m] * g
        right[i] += musicRight[m] * g
    }
}

let narrationURL = work.appendingPathComponent("narration.m4a")
do {
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
    let file = try AVAudioFile(forWriting: narrationURL,
                               settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
                                          AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000],
                               commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(left.count))!
    buffer.frameLength = AVAudioFrameCount(left.count)
    left.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: left.count) }
    right.withUnsafeBufferPointer { buffer.floatChannelData![1].update(from: $0.baseAddress!, count: right.count) }
    try file.write(from: buffer)
}

// MARK: Slides

let navy = NSColor(calibratedRed: 0.07, green: 0.21, blue: 0.36, alpha: 1)
let backdrop = NSColor(calibratedRed: 0.93, green: 0.945, blue: 0.965, alpha: 1)

func draw(_ slide: Slide, index: Int, into buffer: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let context = CGContext(
        data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    backdrop.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    // Brand strip.
    navy.setFill()
    NSRect(x: 0, y: height - 8, width: width, height: 8).fill()
    let footer: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor(calibratedWhite: 0.45, alpha: 1)]
    ("MeetScribe" as NSString).draw(at: NSPoint(x: 48, y: 22), withAttributes: footer)
    let counter = "\(index + 1) / \(spec.slides.count)" as NSString
    counter.draw(at: NSPoint(x: CGFloat(width) - 48 - counter.size(withAttributes: footer).width, y: 22), withAttributes: footer)

    let headingFont = NSFont.systemFont(ofSize: slide.image == nil ? 52 : 38, weight: .bold)
    let captionFont = NSFont.systemFont(ofSize: slide.image == nil ? 26 : 24, weight: .regular)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 6
    paragraph.alignment = slide.image == nil ? .center : .left
    let headingAttributes: [NSAttributedString.Key: Any] = [.font: headingFont, .foregroundColor: navy, .paragraphStyle: paragraph]
    let captionAttributes: [NSAttributedString.Key: Any] = [.font: captionFont, .foregroundColor: NSColor(calibratedWhite: 0.2, alpha: 1), .paragraphStyle: paragraph]

    if let path = slide.image, let image = NSImage(contentsOf: base.appendingPathComponent(path)) {
        // Screenshot on the right, text on the left.
        let box = NSRect(x: CGFloat(width) - 48 - 600, y: 62, width: 600, height: CGFloat(height) - 62 - 40)
        let scale = min(box.width / image.size.width, box.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
        NSGraphicsContext.current?.imageInterpolation = .high
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 18
        shadow.shadowColor = NSColor(calibratedWhite: 0, alpha: 0.18)
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        image.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()

        let textWidth: CGFloat = CGFloat(width) - 48 - 600 - 48 - 48
        let heading = NSAttributedString(string: slide.heading, attributes: headingAttributes)
        let headingHeight = heading.boundingRect(with: NSSize(width: textWidth, height: 400), options: [.usesLineFragmentOrigin]).height
        let top = CGFloat(height) - 110
        heading.draw(with: NSRect(x: 48, y: top - headingHeight, width: textWidth, height: headingHeight + 4), options: [.usesLineFragmentOrigin])
        let caption = NSAttributedString(string: slide.caption, attributes: captionAttributes)
        let captionHeight = caption.boundingRect(with: NSSize(width: textWidth, height: 500), options: [.usesLineFragmentOrigin]).height
        caption.draw(with: NSRect(x: 48, y: top - headingHeight - 28 - captionHeight, width: textWidth, height: captionHeight + 4), options: [.usesLineFragmentOrigin])
    } else {
        // Title slide.
        let textWidth = CGFloat(width) - 200
        let heading = NSAttributedString(string: slide.heading, attributes: headingAttributes)
        let caption = NSAttributedString(string: slide.caption, attributes: captionAttributes)
        let hh = heading.boundingRect(with: NSSize(width: textWidth, height: 400), options: [.usesLineFragmentOrigin]).height
        let ch = caption.boundingRect(with: NSSize(width: textWidth, height: 400), options: [.usesLineFragmentOrigin]).height
        let total = hh + 30 + ch
        // In the upper part of the slide, so the poster's play button does not cover it.
        let y = CGFloat(height) * 0.8 - total
        caption.draw(with: NSRect(x: 100, y: y, width: textWidth, height: ch + 4), options: [.usesLineFragmentOrigin])
        heading.draw(with: NSRect(x: 100, y: y + ch + 30, width: textWidth, height: hh + 4), options: [.usesLineFragmentOrigin])
    }
    NSGraphicsContext.restoreGraphicsState()
}

let videoURL = work.appendingPathComponent("video.mp4")
let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mp4)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_500_000, AVVideoMaxKeyFrameIntervalKey: 20],
])
input.expectsMediaDataInRealTime = false
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
])
writer.add(input)
writer.startWriting()
writer.startSession(atSourceTime: .zero)

var frame: Int64 = 0
for (index, slide) in spec.slides.enumerated() {
    var pixelBuffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixelBuffer)
    draw(slide, index: index, into: pixelBuffer!)
    if index == 0 {
        // The title slide doubles as the video's poster image (<name>-poster.jpg).
        let poster = URL(fileURLWithPath: spec.output, relativeTo: base).deletingPathExtension().path + "-poster.jpg"
        CVPixelBufferLockBaseAddress(pixelBuffer!, .readOnly)
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer!), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer!), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        if let image = context?.makeImage(),
           let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
            try? jpeg.write(to: URL(fileURLWithPath: poster))
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer!, .readOnly)
    }
    let frames = Int64((durations[index] * Double(fps)).rounded())
    for _ in 0..<frames {
        while !input.isReadyForMoreMediaData { usleep(2_000) }
        adaptor.append(pixelBuffer!, withPresentationTime: CMTime(value: frame, timescale: fps))
        frame += 1
    }
}
input.markAsFinished()
let finished = DispatchSemaphore(value: 0)
writer.finishWriting { finished.signal() }
finished.wait()
guard writer.status == .completed else { fatalError("video: \(String(describing: writer.error))") }

// MARK: Mux video + narration

let composition = AVMutableComposition()
let videoAsset = AVURLAsset(url: videoURL)
let audioAsset = AVURLAsset(url: narrationURL)
let semaphore = DispatchSemaphore(value: 0)
var failure: Error?
Task {
    do {
        let videoTrack = try await videoAsset.loadTracks(withMediaType: .video)[0]
        let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio)[0]
        let videoDuration = try await videoAsset.load(.duration)
        let audioDuration = try await audioAsset.load(.duration)
        let range = CMTimeRange(start: .zero, duration: CMTimeMinimum(videoDuration, audioDuration))
        try composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(range, of: videoTrack, at: .zero)
        try composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(range, of: audioTrack, at: .zero)
        let output = URL(fileURLWithPath: spec.output, relativeTo: base)
        try? FileManager.default.removeItem(at: output)
        let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)!
        try await export.export(to: output, as: .mp4)
        print("wrote \(output.path) (\(String(format: "%.0f", CMTimeGetSeconds(range.duration))) s)")
    } catch {
        failure = error
    }
    semaphore.signal()
}
semaphore.wait()
if let failure { fatalError("mux: \(failure)") }
