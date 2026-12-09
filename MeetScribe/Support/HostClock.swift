import CoreAudio

/// Mach host time helpers. Core Audio IOProcs and AVAudioEngine taps both stamp
/// buffers with host time, so every track is aligned against one shared clock.
enum HostClock {
    static func now() -> UInt64 {
        AudioGetCurrentHostTime()
    }

    /// Seconds from `start` to `time`. Negative when `time` is earlier than `start`.
    static func seconds(from start: UInt64, to time: UInt64) -> Double {
        if time >= start {
            return Double(AudioConvertHostTimeToNanos(time - start)) / 1_000_000_000
        } else {
            return -Double(AudioConvertHostTimeToNanos(start - time)) / 1_000_000_000
        }
    }

    static func ticks(forSeconds seconds: Double) -> UInt64 {
        AudioConvertNanosToHostTime(UInt64(max(0, seconds) * 1_000_000_000))
    }
}
