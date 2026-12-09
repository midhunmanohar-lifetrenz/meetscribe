import Foundation
import os

/// The pauses of one recording, in seconds from its start (wall-clock time).
///
/// Audio captured during a pause is not written, and everything after a pause moves
/// earlier by the time spent paused. The saved tracks (and the transcript made from
/// them) therefore simply skip the paused parts, and both tracks stay aligned because
/// they follow the same timeline.
struct PauseTimeline: Sendable, Equatable {
    private(set) var pauses: [PauseInterval] = []

    init(pauses: [PauseInterval] = []) {
        self.pauses = pauses
    }

    var isPaused: Bool { pauses.last.map { $0.end == nil } ?? false }

    /// Starts a pause at `time`. Returns false when already paused.
    @discardableResult
    mutating func pause(at time: Double) -> Bool {
        guard !isPaused else { return false }
        pauses.append(PauseInterval(start: max(time, pauses.last?.end ?? 0), end: nil))
        return true
    }

    /// Ends the current pause at `time`. Returns false when not paused.
    @discardableResult
    mutating func resume(at time: Double) -> Bool {
        guard isPaused, let last = pauses.indices.last else { return false }
        pauses[last].end = max(time, pauses[last].start)
        return true
    }

    /// Where audio captured `time` seconds after the start belongs in the saved
    /// tracks, or nil when it was captured during a pause (and is not kept).
    func recordedTime(_ time: Double) -> Double? {
        var paused = 0.0
        for pause in pauses {
            if time < pause.start { break }
            guard let end = pause.end, time >= end else { return nil }
            paused += end - pause.start
        }
        return time - paused
    }

    /// Seconds spent paused up to `time` (a pause still going on counts until `time`).
    func pausedSeconds(until time: Double) -> Double {
        pauses.reduce(0) { total, pause in
            guard time > pause.start else { return total }
            return total + (min(pause.end ?? time, time) - pause.start)
        }
    }

    /// Length of the saved recording at `time`: the time since the start minus the pauses.
    func recordedLength(at time: Double) -> Double {
        max(0, time - pausedSeconds(until: time))
    }
}

/// A PauseTimeline shared by the recording session, which pauses and resumes it, and
/// the track writers, which consult it on their audio threads for every buffer.
final class PauseClock: Sendable {
    private let state: OSAllocatedUnfairLock<PauseTimeline>

    init(_ timeline: PauseTimeline = PauseTimeline()) {
        state = OSAllocatedUnfairLock(initialState: timeline)
    }

    var timeline: PauseTimeline { state.withLock { $0 } }
    var isPaused: Bool { state.withLock { $0.isPaused } }

    @discardableResult
    func pause(at time: Double) -> Bool { state.withLock { $0.pause(at: time) } }

    @discardableResult
    func resume(at time: Double) -> Bool { state.withLock { $0.resume(at: time) } }

    func recordedTime(_ time: Double) -> Double? { state.withLock { $0.recordedTime(time) } }

    func recordedLength(at time: Double) -> Double { state.withLock { $0.recordedLength(at: time) } }
}
