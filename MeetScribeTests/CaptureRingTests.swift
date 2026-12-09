import CoreAudio
import XCTest

final class CaptureRingTests: XCTestCase {
    private func withList(_ samples: [Float], channels: Int, _ body: (UnsafePointer<AudioBufferList>) -> Void) {
        Self.withList(samples, channels: channels, body)
    }

    /// Calls `body` with a one-buffer AudioBufferList holding `samples` (interleaved).
    private static func withList(_ samples: [Float], channels: Int, _ body: (UnsafePointer<AudioBufferList>) -> Void) {
        var data = samples
        data.withUnsafeMutableBufferPointer { pointer in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(channels),
                    mDataByteSize: UInt32(samples.count * MemoryLayout<Float>.size),
                    mData: pointer.baseAddress
                )
            )
            withUnsafePointer(to: &list) { body($0) }
        }
    }

    private func drainAll(_ ring: CaptureRing) -> (chunks: [CaptureRing.Chunk], samples: [[Float]], dropped: Int) {
        var chunks: [CaptureRing.Chunk] = []
        var samples: [[Float]] = []
        let dropped = ring.drain { chunk, buffer in
            chunks.append(chunk)
            samples.append(Array(buffer))
        }
        return (chunks, samples, dropped)
    }

    func testStereoIsAveragedAndMetadataKept() {
        let ring = CaptureRing(seconds: 1, sampleRate: 100)
        withList([1, 0, 0.5, 0.5, -1, 1], channels: 2) {
            ring.write($0, hostTime: 1234, sampleRate: 48_000)
        }
        let result = drainAll(ring)
        XCTAssertEqual(result.samples, [[0.5, 0.5, 0]])
        XCTAssertEqual(result.chunks.first?.hostTime, 1234)
        XCTAssertEqual(result.chunks.first?.sampleRate, 48_000)
        XCTAssertEqual(result.dropped, 0)
    }

    func testMonoCopiedAndMultichannelUsesFirstInput() {
        let ring = CaptureRing(seconds: 1, sampleRate: 100)
        withList([0.1, 0.2, 0.3], channels: 1) { ring.write($0, hostTime: 1, sampleRate: 16_000) }
        // Four channels: only channel 0 (the usual microphone input) is kept.
        withList([0.9, 5, 5, 5, -0.9, 5, 5, 5], channels: 4) { ring.write($0, hostTime: 2, sampleRate: 16_000) }
        let result = drainAll(ring)
        XCTAssertEqual(result.samples, [[0.1, 0.2, 0.3], [0.9, -0.9]])
        XCTAssertEqual(result.chunks.map(\.hostTime), [1, 2])
    }

    func testWrapAroundKeepsSamplesContiguous() {
        let ring = CaptureRing(seconds: 1, sampleRate: 10)  // 10 samples
        withList([1, 2, 3, 4, 5, 6], channels: 1) { ring.write($0, hostTime: 1, sampleRate: 10) }
        XCTAssertEqual(drainAll(ring).samples, [[1, 2, 3, 4, 5, 6]])
        // Indexes 6...9 and then 0...1: crosses the end of the ring.
        withList([7, 8, 9, 10, 11, 12], channels: 1) { ring.write($0, hostTime: 2, sampleRate: 10) }
        XCTAssertEqual(drainAll(ring).samples, [[7, 8, 9, 10, 11, 12]])
    }

    func testOverflowDropsNewAudioAndCountsIt() {
        let ring = CaptureRing(seconds: 1, sampleRate: 10)  // 10 samples
        withList([1, 2, 3, 4, 5, 6], channels: 1) { ring.write($0, hostTime: 1, sampleRate: 10) }
        // No drain in between: there is no room for 6 more samples.
        withList([7, 8, 9, 10, 11, 12], channels: 1) { ring.write($0, hostTime: 2, sampleRate: 10) }
        let result = drainAll(ring)
        XCTAssertEqual(result.samples, [[1, 2, 3, 4, 5, 6]])
        XCTAssertEqual(result.dropped, 6)
        // After draining there is room again.
        withList([7, 8], channels: 1) { ring.write($0, hostTime: 3, sampleRate: 10) }
        XCTAssertEqual(drainAll(ring).samples, [[7, 8]])
    }

    func testChunkCapacityIsRespected() {
        let ring = CaptureRing(seconds: 1, sampleRate: 100, chunkCapacity: 2)
        for value in 1...3 {
            withList([Float(value)], channels: 1) { ring.write($0, hostTime: UInt64(value), sampleRate: 100) }
        }
        let result = drainAll(ring)
        XCTAssertEqual(result.samples, [[1], [2]])
        XCTAssertEqual(result.dropped, 1)
    }

    func testEmptyOrMalformedBuffersAreIgnored() {
        let ring = CaptureRing(seconds: 1, sampleRate: 100)
        withList([], channels: 1) { ring.write($0, hostTime: 1, sampleRate: 100) }
        withList([1, 2], channels: 0) { ring.write($0, hostTime: 2, sampleRate: 100) }
        ring.finishProducing()
        XCTAssertTrue(drainAll(ring).chunks.isEmpty)
    }

    func testConcurrentProducerAndConsumerLoseNothing() {
        let ring = CaptureRing(seconds: 1, sampleRate: 48_000)
        let total = 2_000
        let producer = DispatchQueue(label: "producer", qos: .userInteractive)
        let finished = expectation(description: "produced")
        producer.async {
            for index in 0..<total {
                CaptureRingTests.withList(Array(repeating: Float(index), count: 64), channels: 1) {
                    ring.write($0, hostTime: UInt64(index + 1), sampleRate: 48_000)
                }
            }
            ring.finishProducing()
            finished.fulfill()
        }

        // The real-time producer never waits: when the consumer is starved (a busy
        // Mac) the ring drops and counts. So every chunk must either arrive intact and
        // in order, or be counted as dropped; with a consumer that keeps up, none drop.
        var received: [UInt64] = []
        var wrongSamples = 0
        var droppedFrames = 0
        let deadline = Date().addingTimeInterval(10)
        while received.count + droppedFrames / 64 < total && Date() < deadline {
            droppedFrames = ring.drain { chunk, samples in
                received.append(chunk.hostTime)
                if samples.contains(where: { $0 != Float(chunk.hostTime - 1) }) { wrongSamples += 1 }
            }
            usleep(200)
        }
        wait(for: [finished], timeout: 10)
        droppedFrames = ring.drain { chunk, _ in received.append(chunk.hostTime) }

        XCTAssertEqual(received.count + droppedFrames / 64, total, "every chunk delivered or counted as dropped")
        XCTAssertEqual(received, received.sorted(), "in order")
        XCTAssertEqual(Set(received).count, received.count, "no duplicates")
        XCTAssertEqual(wrongSamples, 0)
        if droppedFrames == 0 {
            XCTAssertEqual(received, (1...UInt64(total)).map { $0 })
        }
    }
}
