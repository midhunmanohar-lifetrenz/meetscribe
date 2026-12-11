import AVFAudio
import CoreAudio

enum SystemAudioError: LocalizedError {
    case permissionDenied
    case setupFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "MeetScribe is not allowed to record system audio. Turn it on in System Settings > Privacy & Security > Screen & System Audio Recording, then quit and reopen MeetScribe."
        case .setupFailed(let detail):
            "Could not start recording the meeting audio: \(detail)"
        }
    }
}

/// Records what the Mac plays (all apps, or only meeting apps) with a Core Audio
/// process tap. No bot joins the call and no virtual audio driver is installed.
///
///     CATapDescription -> process tap -> private TAP-ONLY aggregate device
///         -> HAL IOProc (real-time) -> CaptureRing -> TrackWriter (writer queue)
///
/// The aggregate deliberately contains no hardware sub-device: a sub-device (as in
/// AudioCap) adds its own input streams to the buffer list in an undocumented order,
/// adds Bluetooth latency, clocks the tap at the wrong rate and goes stale when the
/// output device changes. TapAutoStart is 0 so the device runs from the start and
/// delivers silence while nothing plays, keeping the track on the wall-clock timeline.
///
/// The tap, the aggregate and the IOProc are rebuilt whenever the output route or the
/// tap's format changes (AirPods connecting, a headset switching to call mode), when
/// coreaudiod restarts, or when the device stops delivering audio.
final class SystemAudioCapture: RingCapture, @unchecked Sendable {
    struct StartInfo: Sendable {
        var description: String
        var bundleIDs: [String]
        var warnings: [String]
    }

    private let source: CaptureSource

    // On `queue`.
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var tappedProcesses: [AudioObjectID] = []
    private var info = StartInfo(description: "All Mac audio", bundleIDs: [], warnings: [])
    private var usingGlobalTap = true
    /// The tap's format when the device was opened; a notification only triggers a
    /// rebuild when the format really differs.
    private var openedTapRate: Double = 0
    private var openedTapChannels: UInt32 = 0
    private let deviceListeners = PropertyListeners()
    private let systemListeners = PropertyListeners()
    private var processListPending = false

    init(source: CaptureSource, writer: TrackWriter) {
        self.source = source
        super.init(label: "System audio", writer: writer)
    }

    /// Starts capturing. Blocks while macOS shows the permission prompt (first run),
    /// so call it off the main thread.
    func start() throws -> StartInfo {
        try queue.sync {
            try startRunning()
            installSystemListeners()
            return info
        }
    }

    func stop() {
        queue.sync {
            systemListeners.removeAll()
            stopRunning()
        }
    }

    /// Rebuilds the tap now (the panel's "Reconnect" button). Fixes the rare tap that
    /// turns silent while audio is clearly playing.
    func reconnect() {
        queue.async { [weak self] in
            self?.scheduleRebuild("reconnect requested")
        }
    }

    // MARK: - Device (on `queue`)

    override func openDevice() throws {
        do {
            try createTap()
            try createAggregate()
            stream = try HALInputStream(
                device: aggregateID,
                ring: ring,
                name: "system audio",
                fallbackFormat: try? CoreAudioHelpers.tapFormat(tapID)
            )
            installDeviceListeners()
            Log.audio.notice("System audio running at \(self.stream?.sampleRate ?? 0, privacy: .public) Hz, \(self.stream?.channels ?? 0, privacy: .public) ch: \(self.info.description, privacy: .public)")
        } catch {
            closeDevice()
            throw error
        }
    }

    override func formatMismatch() -> String? {
        guard let stream else { return nil }
        let rate = CoreAudioHelpers.nominalSampleRate(aggregateID)
        if rate > 0 && abs(rate - stream.sampleRate) > 0.5 {
            return "tap device now runs at \(rate) Hz"
        }
        if let format = try? CoreAudioHelpers.tapFormat(tapID),
           abs(format.mSampleRate - openedTapRate) > 0.5 || format.mChannelsPerFrame != openedTapChannels {
            return "tap format changed while opening"
        }
        return nil
    }

    /// Teardown order: listeners, IOProc, aggregate, tap.
    override func closeDevice() {
        deviceListeners.removeAll()
        stream?.stop()
        stream = nil
        ring.finishProducing()
        if aggregateID != kAudioObjectUnknown {
            let status = AudioHardwareDestroyAggregateDevice(aggregateID)
            if status != noErr { Log.audio.error("System audio: removing the capture device reported \(CoreAudioHelpers.describe(status), privacy: .public)") }
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            let status = AudioHardwareDestroyProcessTap(tapID)
            if status != noErr { Log.audio.error("System audio: removing the audio tap reported \(CoreAudioHelpers.describe(status), privacy: .public)") }
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private func createTap() throws {
        let description: CATapDescription
        var warnings: [String] = []

        switch source {
        case .allSystemAudio:
            description = globalTapDescription()
            usingGlobalTap = true
            tappedProcesses = []
            info = StartInfo(description: "All Mac audio", bundleIDs: [], warnings: [])

        case .meetingApps:
            let processes = AudioProcessCatalog.meetingProcesses()
            if processes.isEmpty {
                description = globalTapDescription()
                usingGlobalTap = true
                tappedProcesses = []
                warnings.append("No browser or meeting app was using audio when recording started, so all Mac audio is being recorded.")
                info = StartInfo(description: "All Mac audio (no meeting app was playing)", bundleIDs: [], warnings: warnings)
            } else {
                let ids = processes.map(\.objectID)
                description = CATapDescription(stereoMixdownOfProcesses: ids)
                let bundleIDs = Array(Set(processes.map(\.bundleID).filter { !$0.isEmpty })).sorted()
                if #available(macOS 26.0, *), !bundleIDs.isEmpty {
                    // The HAL re-adds these when a helper process quits and relaunches.
                    description.bundleIDs = bundleIDs
                    description.isProcessRestoreEnabled = true
                }
                usingGlobalTap = false
                tappedProcesses = ids
                info = StartInfo(
                    description: "Meeting apps: " + AudioProcessCatalog.displayNames(for: processes).joined(separator: ", "),
                    bundleIDs: bundleIDs,
                    warnings: []
                )
            }
        }

        description.uuid = UUID()
        description.name = "MeetScribe"
        description.isPrivate = true
        description.muteBehavior = .unmuted  // the user keeps hearing the meeting

        var newTap = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &newTap)
        guard status == noErr, newTap != kAudioObjectUnknown else {
            throw SystemAudioError.setupFailed("the audio tap could not be created (\(CoreAudioHelpers.describe(status))).")
        }
        tapID = newTap
        currentTapUUID = description.uuid
    }

    private var currentTapUUID = UUID()

    private func globalTapDescription() -> CATapDescription {
        // Our own process may not have a Core Audio process object yet; then exclude nothing.
        let own = CoreAudioHelpers.processObject(for: ProcessInfo.processInfo.processIdentifier)
        return CATapDescription(stereoGlobalTapButExcludeProcesses: own == kAudioObjectUnknown ? [] : [own])
    }

    private func createAggregate() throws {
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MeetScribe Tap",
            // A fresh UID every time: a reused UID is refused ('nope').
            kAudioAggregateDeviceUIDKey: "com.lifetrenz.meetscribe.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceTapAutoStartKey: 0,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: currentTapUUID.uuidString,
                    kAudioSubTapDriftCompensationKey: 1,
                ],
            ],
        ]
        var newAggregate = AudioObjectID(kAudioObjectUnknown)
        try CoreAudioHelpers.check(
            AudioHardwareCreateAggregateDevice(composition as CFDictionary, &newAggregate),
            "Creating the system audio device"
        )
        aggregateID = newAggregate

        // macOS 14 does not resample between the tap and the aggregate, so the
        // aggregate must run at the tap's rate; macOS 15+ resamples, so a fixed
        // 48 kHz keeps the track stable across route changes. The change is applied
        // asynchronously, so wait for it before the IOProc reads the rate.
        let tapFormat = try CoreAudioHelpers.tapFormat(tapID)
        var rate: Float64 = 48_000
        if #unavailable(macOS 15.0) {
            rate = tapFormat.mSampleRate
        }
        if rate > 0 {
            CoreAudioHelpers.setNominalSampleRate(newAggregate, to: rate)
        }
        // Baseline for change detection, read AFTER pinning: the tap and the aggregate
        // share one format, so the tap now reports the pinned rate. A baseline taken
        // before the pin would make every later check see a "change" and rebuild.
        let pinnedFormat = (try? CoreAudioHelpers.tapFormat(tapID)) ?? tapFormat
        openedTapRate = pinnedFormat.mSampleRate
        openedTapChannels = pinnedFormat.mChannelsPerFrame

        // A tap-only aggregate delivers exactly one input buffer: the tap's. More than
        // one would mean foreign streams we cannot tell apart. An empty (not yet
        // readable) layout is tolerated; the IOProc only ever reads buffer 0.
        let layout = CoreAudioHelpers.inputBufferLayout(newAggregate)
        if layout.count > 1 {
            throw SystemAudioError.setupFailed("unexpected audio layout \(layout).")
        }
        if layout.isEmpty {
            Log.audio.notice("System audio device layout not readable yet; continuing")
        }
    }

    // MARK: - Change notifications

    private func installSystemListeners() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        systemListeners.add(system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
            self?.onQueue { $0.scheduleRebuild("default output device changed") }
        }
        systemListeners.add(system, kAudioHardwarePropertyServiceRestarted) { [weak self] in
            self?.onQueue { $0.scheduleRebuild("Core Audio restarted") }
        }
        if source == .meetingApps {
            systemListeners.add(system, kAudioHardwarePropertyProcessObjectList) { [weak self] in
                self?.onQueue { $0.processListChanged() }
            }
        }
    }

    /// Each handler re-reads the property and rebuilds only when the value really
    /// differs from what the open stream uses, and only for the device that is still
    /// open (a late notification for a replaced device is ignored).
    private func installDeviceListeners() {
        let tap = tapID
        let aggregate = aggregateID
        deviceListeners.add(tap, kAudioTapPropertyFormat) { [weak self] in
            self?.onQueue { capture in
                guard capture.tapID == tap, let format = try? CoreAudioHelpers.tapFormat(tap) else { return }
                if abs(format.mSampleRate - capture.openedTapRate) > 0.5 || format.mChannelsPerFrame != capture.openedTapChannels {
                    capture.scheduleRebuild("tap format changed to \(format.mSampleRate) Hz, \(format.mChannelsPerFrame) ch")
                }
            }
        }
        deviceListeners.add(aggregate, kAudioDevicePropertyNominalSampleRate) { [weak self] in
            self?.onQueue { capture in
                guard capture.aggregateID == aggregate, let stream = capture.stream else { return }
                let rate = CoreAudioHelpers.nominalSampleRate(aggregate)
                if rate > 0 && abs(rate - stream.sampleRate) > 0.5 {
                    capture.scheduleRebuild("sample rate changed to \(rate) Hz")
                }
            }
        }
        deviceListeners.add(aggregate, kAudioDevicePropertyStreams) { [weak self] in
            self?.onQueue { capture in
                guard capture.aggregateID == aggregate, let stream = capture.stream else { return }
                let layout = CoreAudioHelpers.inputBufferLayout(aggregate)
                if layout.count > 1 || (layout.first.map { Int($0) != stream.channels } ?? false) {
                    capture.scheduleRebuild("streams changed to \(layout)")
                }
            }
        }
        deviceListeners.add(aggregate, kAudioDevicePropertyDeviceIsAlive) { [weak self] in
            self?.onQueue { capture in
                guard capture.aggregateID == aggregate, !CoreAudioHelpers.isAlive(aggregate) else { return }
                capture.scheduleRebuild("device died")
            }
        }
    }

    private func onQueue(_ work: @escaping @Sendable (SystemAudioCapture) -> Void) {
        queue.async { [weak self] in
            guard let self, self.isRunning else { return }
            work(self)
        }
    }

    /// Meeting-apps mode: a browser or meeting app started or stopped using audio.
    /// Debounced, then the tap's process list is updated in place (as Chromium does).
    private func processListChanged() {
        guard !processListPending else { return }
        processListPending = true
        queue.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak self] in
            guard let self else { return }
            self.processListPending = false
            guard self.isRunning, self.tapID != kAudioObjectUnknown, !self.usingGlobalTap else { return }
            let ids = AudioProcessCatalog.meetingProcesses().map(\.objectID)
            guard !ids.isEmpty, Set(ids) != Set(self.tappedProcesses) else { return }
            do {
                try self.updateTapProcesses(ids)
                self.tappedProcesses = ids
                Log.audio.notice("Meeting-app tap now covers \(ids.count, privacy: .public) processes")
            } catch {
                Log.audio.error("Updating the tap failed (\(error.localizedDescription, privacy: .public)); rebuilding")
                self.scheduleRebuild("meeting apps changed")
            }
        }
    }

    private func updateTapProcesses(_ ids: [AudioObjectID]) throws {
        var address = CoreAudioHelpers.address(kAudioTapPropertyDescription)
        var current: Unmanaged<CATapDescription>?
        var size = UInt32(MemoryLayout<Unmanaged<CATapDescription>?>.size)
        try withUnsafeMutablePointer(to: &current) { pointer in
            try CoreAudioHelpers.check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, pointer), "Reading the tap description")
        }
        guard let description = current?.takeRetainedValue() else { return }
        description.processes = ids
        var reference = Unmanaged.passUnretained(description)
        try withExtendedLifetime(description) {
            try CoreAudioHelpers.check(
                AudioObjectSetPropertyData(tapID, &address, 0, nil, UInt32(MemoryLayout<Unmanaged<CATapDescription>>.size), &reference),
                "Updating the tap description"
            )
        }
    }
}
