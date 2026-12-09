import AVFAudio
import CoreAudio
import os

/// Shared machinery for the system-audio and microphone captures:
///
/// * a HAL input stream feeding a CaptureRing (real-time side),
/// * a 50 ms loop on `queue` that drains the ring into the TrackWriter,
/// * debounced rebuilds after device changes (stop at once, reopen ~300 ms later,
///   when the burst of Core Audio notifications has settled),
/// * a watchdog that rebuilds a device that stops delivering audio,
/// * retries with backoff while no device can be opened, for as long as the
///   recording runs (a headset that comes back after minutes is picked up again),
/// * a health report (current problem, total outage) for the panel and session.json.
///
/// Subclasses implement `openDevice()` / `closeDevice()` and may override
/// `periodicCheck()`. All mutable state is confined to `queue`.
class RingCapture: @unchecked Sendable {
    struct Health: Sendable, Equatable {
        /// Shown in the panel while it lasts, e.g. "Microphone unavailable: ...".
        var problem: String?
        /// Seconds during which no device was open.
        var outageSeconds: Double = 0
    }

    let label: String
    let writer: TrackWriter
    let ring = CaptureRing()
    let queue: DispatchQueue

    // On `queue`.
    var stream: HALInputStream?
    private(set) var isRunning = false
    private var timer: DispatchSourceTimer?
    private var rebuildScheduled = false
    private var rebuildToken = 0
    private var lastDataTime: UInt64 = 0
    private var openedAt: UInt64 = 0
    private var hadDataSinceOpen = false
    private var watchdogFiredWithoutData = false
    private var failedOpens = 0
    private var lastDropped = 0
    private var ticks = 0
    private var framesSinceLog = 0
    private var formats: [Double: AVAudioFormat] = [:]

    /// Restart-storm protection: rebuilds in quick succession use this up; it refills
    /// after a minute of steady audio. When empty, rebuilds still happen, 30 s apart.
    private let rebuildBudget = 20
    private var rebuildsLeft = 20

    /// A device that delivered nothing for this long is rebuilt.
    private let watchdogSeconds: Double = 4
    private static let tickSeconds = 0.05

    private let health = OSAllocatedUnfairLock(initialState: Health())

    init(label: String, writer: TrackWriter) {
        self.label = label
        self.writer = writer
        let slug = label.lowercased().replacingOccurrences(of: " ", with: "-")
        queue = DispatchQueue(label: "com.lifetrenz.meetscribe.\(slug)", qos: .userInitiated)
    }

    /// Thread-safe snapshot for the UI.
    var currentHealth: Health {
        health.withLock { $0 }
    }

    // MARK: Subclass hooks (on `queue`)

    func openDevice() throws {
        preconditionFailure("subclasses implement openDevice()")
    }

    func closeDevice() {}

    /// Called about every 5 s while running and not rebuilding.
    func periodicCheck() {}

    /// Longest wait between attempts while no device can be opened.
    var maxRetryDelay: Double { 30 }

    /// Called right after a device opened (listeners installed): re-reads the format
    /// and returns a reason if it no longer matches the open stream (a change that
    /// landed between reading the format and installing the listeners).
    func formatMismatch() -> String? { nil }

    // MARK: Lifecycle (on `queue`)

    final func startRunning() throws {
        dispatchPrecondition(condition: .onQueue(queue))
        try openDevice()
        isRunning = true
        markOpened()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.tickSeconds, repeating: Self.tickSeconds, leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
        if let reason = formatMismatch() {
            scheduleRebuild(reason)
        }
    }

    final func stopRunning() {
        dispatchPrecondition(condition: .onQueue(queue))
        isRunning = false
        timer?.cancel()
        timer = nil
        closeDevice()
        drain()
    }

    /// Stops the device at once (so frames after a format change are never labelled
    /// with the old rate) and reopens it a moment later.
    final func scheduleRebuild(_ reason: String) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard isRunning else { return }
        if rebuildScheduled {
            // Already waiting. If that wait is a back-off after failed opens, a device
            // change is a good reason to try again right away (the headset is back).
            if failedOpens > 0 {
                Log.audio.notice("\(self.label, privacy: .public): \(reason, privacy: .public); retrying now")
                enqueueRebuild(after: 0.3)
            }
            return
        }
        rebuildScheduled = true
        closeDevice()
        drain()
        var delay = 0.3
        if rebuildsLeft > 0 {
            rebuildsLeft -= 1
        } else {
            delay = 30
            setProblem("\(label) keeps changing; it is reconnected every 30 seconds")
        }
        Log.audio.notice("\(self.label, privacy: .public): \(reason, privacy: .public); reopening in \(delay, privacy: .public) s")
        enqueueRebuild(after: delay)
    }

    /// Only the most recently enqueued rebuild runs; earlier ones are superseded.
    private func enqueueRebuild(after delay: Double) {
        rebuildToken += 1
        let token = rebuildToken
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, token == self.rebuildToken else { return }
            self.performRebuild()
        }
    }

    private func performRebuild() {
        rebuildScheduled = false
        guard isRunning else { return }
        do {
            try openDevice()
            markOpened()
            failedOpens = 0
            setProblem(nil)
            Log.audio.notice("\(self.label, privacy: .public): reopened")
            if let reason = formatMismatch() {
                scheduleRebuild(reason)
            }
        } catch {
            // Keep trying for as long as the recording runs, backing off up to
            // maxRetryDelay. A device-change notification retries at once (see
            // scheduleRebuild).
            failedOpens += 1
            let delay = min(maxRetryDelay, 2 * pow(2, Double(min(failedOpens - 1, 4))))
            setProblem("\(label) unavailable: \(error.localizedDescription)")
            Log.audio.error("\(self.label, privacy: .public): reopen failed (\(error.localizedDescription, privacy: .public)); retrying in \(delay, privacy: .public) s")
            rebuildScheduled = true
            enqueueRebuild(after: delay)
        }
    }

    private func markOpened() {
        let now = HostClock.now()
        lastDataTime = now
        openedAt = now
        hadDataSinceOpen = false
        rateCheckStart = 0
        rateCheckFrames = 0
        rateCheckDone = false
    }

    // Rate sanity check (on `queue`): over the first seconds after opening, the
    // frames that arrive per second of host time must match the rate the stream is
    // labelled with. A stale label (a format change nobody announced) would otherwise
    // record audio at the wrong speed for the whole meeting.
    private var rateCheckStart: UInt64 = 0
    private var rateCheckFrames = 0
    private var rateCheckDone = false

    private func checkRate(_ chunk: CaptureRing.Chunk) -> String? {
        guard !rateCheckDone, chunk.hostTime != 0, chunk.sampleRate > 0 else { return nil }
        if rateCheckStart == 0 {
            rateCheckStart = chunk.hostTime
            rateCheckFrames = chunk.frames
            return nil
        }
        let elapsed = HostClock.seconds(from: rateCheckStart, to: chunk.hostTime)
        defer { rateCheckFrames += chunk.frames }
        guard elapsed >= 3 else { return nil }
        rateCheckDone = true
        let measured = Double(rateCheckFrames) / elapsed
        guard abs(measured / chunk.sampleRate - 1) > 0.05 else { return nil }
        return "audio arrives at \(Int(measured)) Hz but is labelled \(Int(chunk.sampleRate)) Hz"
    }

    private func setProblem(_ problem: String?) {
        health.withLock { $0.problem = problem }
    }

    // MARK: Writer loop (on `queue`)

    private func tick() {
        drain()
        guard isRunning else { return }

        if stream == nil {
            health.withLock { $0.outageSeconds += Self.tickSeconds }
        }
        guard !rebuildScheduled, stream != nil else { return }

        ticks += 1
        if ticks % 100 == 0 {
            periodicCheck()
            Log.audio.debug("\(self.label, privacy: .public): \(self.framesSinceLog, privacy: .public) frames in 5 s")
            framesSinceLog = 0
        }

        let now = HostClock.now()
        // A minute of steady audio refills the restart budget.
        if hadDataSinceOpen && rebuildsLeft < rebuildBudget && HostClock.seconds(from: openedAt, to: now) > 60 {
            rebuildsLeft = rebuildBudget
        }

        // Watchdog. A device that worked and then stalled is always rebuilt; one that
        // never delivered after (re)opening gets one more try and is then left alone
        // until audio flows again.
        let idle = HostClock.seconds(from: lastDataTime, to: now)
        if idle > watchdogSeconds && (hadDataSinceOpen || !watchdogFiredWithoutData) {
            watchdogFiredWithoutData = !hadDataSinceOpen
            scheduleRebuild("no audio for \(Int(idle)) s")
        }
    }

    /// Moves everything published in the ring into the TrackWriter.
    final func drain() {
        var delivered = false
        var rateProblem: String?
        let dropped = ring.drain { chunk, samples in
            if rateProblem == nil {
                rateProblem = checkRate(chunk)
            }
            guard let format = monoFormat(chunk.sampleRate),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
                  let destination = buffer.floatChannelData?[0],
                  let source = samples.baseAddress
            else { return }
            destination.update(from: source, count: samples.count)
            buffer.frameLength = AVAudioFrameCount(samples.count)
            writer.append(buffer, hostTime: chunk.hostTime == 0 ? nil : chunk.hostTime)
            framesSinceLog += samples.count
            delivered = true
        }
        if delivered {
            lastDataTime = HostClock.now()
            hadDataSinceOpen = true
            watchdogFiredWithoutData = false
        }
        if dropped > lastDropped {
            Log.audio.error("\(self.label, privacy: .public): \(dropped - self.lastDropped, privacy: .public) frames dropped (writer fell behind)")
            lastDropped = dropped
        }
        // Rebuild after the drain loop, never from inside it.
        if let rateProblem, isRunning, stream != nil {
            Log.audio.error("\(self.label, privacy: .public): \(rateProblem, privacy: .public)")
            scheduleRebuild(rateProblem)
        }
    }

    private func monoFormat(_ rate: Double) -> AVAudioFormat? {
        if let format = formats[rate] { return format }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)
        formats[rate] = format
        return format
    }
}
