import AVFAudio
import CoreAudio

enum MicrophoneError: LocalizedError {
    case noInputDevice

    var errorDescription: String? {
        switch self {
        case .noInputDevice: "No microphone is available."
        }
    }
}

/// Records a microphone into its own track through a HAL IOProc (not AVAudioEngine,
/// which on macOS binds to a private aggregate of the default input and output,
/// re-configures itself on Bluetooth changes and throws uncatchable exceptions).
///
/// Which microphone, in order:
/// 1. the one we already record from, while a meeting app still uses it (no flapping),
/// 2. the system default input, if a meeting app is using it,
/// 3. any other real microphone a meeting app (Chrome/Meet, Zoom, Teams, ...) is using,
/// 4. the system default input.
/// Virtual and aggregate inputs used by meeting apps (Zoom's or Teams' "share computer
/// sound" loopback devices) are never chosen from the meeting app's list. Following
/// the meeting app avoids opening a second device, which would e.g. switch AirPods
/// into call mode for every app. The choice is re-checked every few seconds, so
/// joining the call after pressing Record moves us to the meeting's microphone.
///
/// MeetScribe never changes the device's sample rate, buffer size or exclusive
/// (hog) mode, so the meeting app is not affected. Muting in the meeting app does not
/// mute this track.
final class MicrophoneCapture: RingCapture, @unchecked Sendable {
    // On `queue`.
    private var deviceID = AudioDeviceID(kAudioObjectUnknown)
    private var deviceName = "Microphone"
    private let deviceListeners = PropertyListeners()
    private let systemListeners = PropertyListeners()

    init(writer: TrackWriter) {
        super.init(label: "Microphone", writer: writer)
    }

    /// Starts recording and returns the microphone's name. Call off the main thread.
    func start() throws -> String {
        try queue.sync {
            try startRunning()
            installSystemListeners()
            return deviceName
        }
    }

    func stop() {
        queue.sync {
            systemListeners.removeAll()
            stopRunning()
        }
    }

    // MARK: - Device (on `queue`)

    override func openDevice() throws {
        var lastError: Error = MicrophoneError.noInputDevice
        // If the preferred device cannot be opened, fall back to the next candidate.
        for device in candidateDevices() {
            do {
                stream = try HALInputStream(device: device, ring: ring, name: "microphone")
                deviceID = device
                deviceName = CoreAudioHelpers.name(of: device) ?? "Microphone"
                installDeviceListeners(for: device)
                Log.audio.notice("Microphone: \(self.deviceName, privacy: .public) at \(self.stream?.sampleRate ?? 0, privacy: .public) Hz, \(self.stream?.channels ?? 0, privacy: .public) ch")
                return
            } catch {
                lastError = error
                Log.audio.error("Microphone \(CoreAudioHelpers.name(of: device) ?? String(device), privacy: .public) could not be opened: \(error.localizedDescription, privacy: .public)")
            }
        }
        throw lastError
    }

    override func closeDevice() {
        deviceListeners.removeAll()
        stream?.stop()
        stream = nil
        ring.finishProducing()
        deviceID = AudioDeviceID(kAudioObjectUnknown)
    }

    override func formatMismatch() -> String? {
        guard let stream else { return nil }
        let rate = CoreAudioHelpers.nominalSampleRate(deviceID)
        if rate > 0 && abs(rate - stream.sampleRate) > 0.5 {
            return "microphone now runs at \(rate) Hz"
        }
        if let firstStream = try? CoreAudioHelpers.readObjectList(deviceID, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).first,
           let format = try? CoreAudioHelpers.read(firstStream, kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription()),
           abs(format.mSampleRate - stream.sampleRate) > 0.5 || Int(format.mChannelsPerFrame) != stream.channels {
            return "microphone format changed while opening"
        }
        return nil
    }

    /// Probing for a microphone is cheap, so keep retrying often while none is there.
    override var maxRetryDelay: Double { 5 }

    override func periodicCheck() {
        guard let preferred = candidateDevices().first, preferred != deviceID else { return }
        scheduleRebuild("the meeting is using \(CoreAudioHelpers.name(of: preferred) ?? "another microphone")")
    }

    private func candidateDevices() -> [AudioDeviceID] {
        let meeting = AudioProcessCatalog.meetingInputDevices().filter {
            Self.isUsableInput($0) && !CoreAudioHelpers.isVirtualOrAggregate($0)
        }
        let defaultInput = try? CoreAudioHelpers.defaultInputDevice()

        var ordered: [AudioDeviceID] = []
        func add(_ device: AudioDeviceID?) {
            guard let device, device != kAudioObjectUnknown, !ordered.contains(device) else { return }
            ordered.append(device)
        }
        if meeting.contains(deviceID) { add(deviceID) }
        if let defaultInput, meeting.contains(defaultInput) { add(defaultInput) }
        meeting.forEach { add($0) }
        if let defaultInput, Self.isUsableInput(defaultInput) { add(defaultInput) }
        return ordered
    }

    private static func isUsableInput(_ device: AudioDeviceID) -> Bool {
        guard CoreAudioHelpers.isAlive(device),
              CoreAudioHelpers.inputBufferLayout(device).contains(where: { $0 > 0 })
        else { return false }
        // Never record from our own private tap device.
        let uid = (try? CoreAudioHelpers.deviceUID(device)) ?? ""
        return !uid.hasPrefix("com.lifetrenz.meetscribe.")
    }

    // MARK: - Change notifications

    /// Each handler re-reads the property and rebuilds only when it really differs
    /// from what the open stream uses, and only for the device that is still open.
    private func installDeviceListeners(for device: AudioDeviceID) {
        deviceListeners.add(device, kAudioDevicePropertyDeviceIsAlive) { [weak self] in
            self?.onQueue { capture in
                guard capture.deviceID == device, !CoreAudioHelpers.isAlive(device) else { return }
                capture.scheduleRebuild("microphone disconnected")
            }
        }
        deviceListeners.add(device, kAudioDevicePropertyNominalSampleRate) { [weak self] in
            self?.onQueue { capture in
                guard capture.deviceID == device, let stream = capture.stream else { return }
                let rate = CoreAudioHelpers.nominalSampleRate(device)
                if rate > 0 && abs(rate - stream.sampleRate) > 0.5 {
                    capture.scheduleRebuild("microphone rate changed to \(rate) Hz")
                }
            }
        }
        deviceListeners.add(device, kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeInput) { [weak self] in
            self?.onQueue { capture in
                guard capture.deviceID == device, let stream = capture.stream else { return }
                let layout = CoreAudioHelpers.inputBufferLayout(device)
                if layout.first.map({ Int($0) != stream.channels }) ?? true {
                    capture.scheduleRebuild("microphone channels changed to \(layout)")
                }
            }
        }
        if let firstStream = try? CoreAudioHelpers.readObjectList(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).first {
            // AirPods report a temporary format and then switch (e.g. 48 -> 24 kHz).
            deviceListeners.add(firstStream, kAudioStreamPropertyVirtualFormat) { [weak self] in
                self?.onQueue { capture in
                    guard capture.deviceID == device, let stream = capture.stream,
                          let format = try? CoreAudioHelpers.read(firstStream, kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription())
                    else { return }
                    if abs(format.mSampleRate - stream.sampleRate) > 0.5 || Int(format.mChannelsPerFrame) != stream.channels {
                        capture.scheduleRebuild("microphone format changed to \(format.mSampleRate) Hz")
                    }
                }
            }
        }
    }

    private func installSystemListeners() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        systemListeners.add(system, kAudioHardwarePropertyDefaultInputDevice) { [weak self] in
            self?.onQueue { capture in
                // Only reopen when the device we would choose really changes.
                if capture.stream == nil || capture.candidateDevices().first != capture.deviceID {
                    capture.scheduleRebuild("default microphone changed")
                }
            }
        }
        systemListeners.add(system, kAudioHardwarePropertyServiceRestarted) { [weak self] in
            self?.onQueue { $0.scheduleRebuild("Core Audio restarted") }
        }
        // A headset plugged in (or reconnected) without becoming the default input:
        // retry at once if no microphone is open, or move to it if the meeting uses it.
        systemListeners.add(system, kAudioHardwarePropertyDevices) { [weak self] in
            self?.onQueue { capture in
                if capture.stream == nil || capture.candidateDevices().first != capture.deviceID {
                    capture.scheduleRebuild("audio devices changed")
                }
            }
        }
    }

    private func onQueue(_ work: @escaping @Sendable (MicrophoneCapture) -> Void) {
        queue.async { [weak self] in
            guard let self, self.isRunning else { return }
            work(self)
        }
    }
}
