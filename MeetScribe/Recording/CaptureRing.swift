import CoreAudio
import os

/// Hand-off from a Core Audio IO thread (single producer) to a writer queue (single
/// consumer).
///
/// The IO thread runs under a hard real-time deadline (a few milliseconds), so it must
/// never block, allocate, log, touch Objective-C or do disk I/O. `write` only
/// downmixes the callback's audio to mono straight into preallocated memory and then
/// publishes the new position with a *try*-lock: if the consumer happens to hold the
/// lock for its few-instruction critical section, publishing simply happens on the
/// next callback. The consumer drains whole chunks, in order, every few tens of
/// milliseconds and does the slow work (resampling, disk writes).
///
/// If the consumer stalls for longer than the ring holds (30 s by default) new audio
/// is dropped and counted; the TrackWriter later fills that time with silence from
/// the host timestamps, so the track stays aligned.
final class CaptureRing: @unchecked Sendable {
    struct Chunk: Sendable {
        /// Host time of the chunk's first frame; 0 when the device gave none.
        var hostTime: UInt64
        var sampleRate: Double
        /// Absolute (monotonic) index of the chunk's first sample.
        var start: Int
        var frames: Int
    }

    let capacity: Int
    let chunkCapacity: Int

    private let samples: UnsafeMutablePointer<Float>
    private let chunks: UnsafeMutablePointer<Chunk>
    private let lock: UnsafeMutablePointer<os_unfair_lock>

    // Shared between producer and consumer: guarded by `lock`.
    private var publishedSamples = 0
    private var publishedChunks = 0
    private var publishedDropped = 0
    private var consumedSamples = 0
    private var consumedChunks = 0

    // Producer only (one IO thread at a time; a rebuilt device takes over only
    // after the previous one has been stopped).
    private var writeSamples = 0
    private var writeChunks = 0
    private var knownConsumedSamples = 0
    private var knownConsumedChunks = 0
    private var droppedFrames = 0

    // Consumer only.
    private var scratch: UnsafeMutablePointer<Float>
    private var scratchCapacity: Int

    init(seconds: Double = 30, sampleRate: Double = 48_000, chunkCapacity: Int = 16_384) {
        capacity = max(1, Int(seconds * sampleRate))
        self.chunkCapacity = max(1, chunkCapacity)
        samples = .allocate(capacity: capacity)
        samples.initialize(repeating: 0, count: capacity)
        chunks = .allocate(capacity: self.chunkCapacity)
        chunks.initialize(repeating: Chunk(hostTime: 0, sampleRate: 0, start: 0, frames: 0), count: self.chunkCapacity)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        scratchCapacity = 16_384
        scratch = .allocate(capacity: scratchCapacity)
    }

    deinit {
        samples.deinitialize(count: capacity)
        samples.deallocate()
        chunks.deinitialize(count: chunkCapacity)
        chunks.deallocate()
        lock.deinitialize(count: 1)
        lock.deallocate()
        scratch.deallocate()
    }

    // MARK: - Producer (real-time IO thread)

    /// Appends buffer 0 of `list`, downmixed to mono: one channel is copied, two are
    /// averaged, and with more than two (multi-input interfaces) only the first is
    /// used. Real-time safe.
    func write(_ list: UnsafePointer<AudioBufferList>, hostTime: UInt64, sampleRate: Double) {
        if os_unfair_lock_trylock(lock) {
            knownConsumedSamples = consumedSamples
            knownConsumedChunks = consumedChunks
            os_unfair_lock_unlock(lock)
        }

        // Read the first buffer straight from the C struct: no generic Swift wrappers
        // (their first use can allocate metadata) on the real-time thread.
        guard list.pointee.mNumberBuffers > 0 else { return }
        let buffer = list.pointee.mBuffers
        let channels = Int(buffer.mNumberChannels)
        guard channels > 0, let raw = buffer.mData else { return }
        let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        guard frames > 0 else { return }

        guard writeSamples + frames - knownConsumedSamples <= capacity,
              writeChunks + 1 - knownConsumedChunks <= chunkCapacity
        else {
            droppedFrames += frames
            publish()
            return
        }

        let source = raw.assumingMemoryBound(to: Float.self)
        var index = writeSamples % capacity
        if channels == 2 {
            for frame in 0..<frames {
                let pair = source + frame * 2
                samples[index] = 0.5 * (pair[0] + pair[1])
                index += 1
                if index == capacity { index = 0 }
            }
        } else {
            for frame in 0..<frames {
                samples[index] = source[frame * channels]
                index += 1
                if index == capacity { index = 0 }
            }
        }

        chunks[writeChunks % chunkCapacity] = Chunk(hostTime: hostTime, sampleRate: sampleRate, start: writeSamples, frames: frames)
        writeSamples += frames
        writeChunks += 1
        publish()
    }

    private func publish() {
        guard os_unfair_lock_trylock(lock) else { return }
        publishedSamples = writeSamples
        publishedChunks = writeChunks
        publishedDropped = droppedFrames
        os_unfair_lock_unlock(lock)
    }

    /// Publishes anything a failed try-lock left unpublished. Call only while no IO
    /// thread is producing (after AudioDeviceStop).
    func finishProducing() {
        os_unfair_lock_lock(lock)
        publishedSamples = writeSamples
        publishedChunks = writeChunks
        publishedDropped = droppedFrames
        os_unfair_lock_unlock(lock)
    }

    // MARK: - Consumer (writer queue)

    /// Hands every published chunk, in order, to `body` with its samples in one
    /// contiguous buffer (valid only during the call). Returns the total number of
    /// frames the producer has had to drop so far.
    @discardableResult
    func drain(_ body: (Chunk, UnsafeBufferPointer<Float>) -> Void) -> Int {
        os_unfair_lock_lock(lock)
        let first = consumedChunks
        let endChunks = publishedChunks
        let endSamples = publishedSamples
        let dropped = publishedDropped
        os_unfair_lock_unlock(lock)

        guard endChunks > first else { return dropped }

        for index in first..<endChunks {
            let chunk = chunks[index % chunkCapacity]
            let begin = chunk.start % capacity
            if begin + chunk.frames <= capacity {
                body(chunk, UnsafeBufferPointer(start: samples + begin, count: chunk.frames))
            } else {
                if chunk.frames > scratchCapacity {
                    scratch.deallocate()
                    scratchCapacity = chunk.frames
                    scratch = .allocate(capacity: scratchCapacity)
                }
                let head = capacity - begin
                scratch.update(from: samples + begin, count: head)
                (scratch + head).update(from: samples, count: chunk.frames - head)
                body(chunk, UnsafeBufferPointer(start: scratch, count: chunk.frames))
            }
        }

        os_unfair_lock_lock(lock)
        consumedChunks = endChunks
        consumedSamples = endSamples
        os_unfair_lock_unlock(lock)
        return dropped
    }
}
