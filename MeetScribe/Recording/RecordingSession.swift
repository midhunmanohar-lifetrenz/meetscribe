import Foundation

/// One recording: a folder, a system-audio track and (optionally) a microphone track,
/// all aligned to the same start time.
@MainActor
final class RecordingSession {
    let folder: URL
    let startedAt: Date
    let systemWriter: TrackWriter
    let micWriter: TrackWriter?
    let startWarnings: [String]
    private(set) var metadata: SessionMetadata
    /// Host time the tracks are aligned to (their frame 0).
    let startHostTime: UInt64
    /// Shared with the track writers: while paused they keep nothing.
    let pauses: PauseClock

    private let store: RecordingStore
    private var systemCapture: SystemAudioCapture?
    private var micCapture: MicrophoneCapture?
    private var isStopped = false
    /// Held from the moment the folder exists until saving finishes, so crash recovery
    /// (in this or another MeetScribe process) never touches a live recording.
    private var folderLock: FolderLock?

    private init(
        folder: URL,
        startedAt: Date,
        metadata: SessionMetadata,
        store: RecordingStore,
        folderLock: FolderLock?,
        startHostTime: UInt64,
        pauses: PauseClock,
        systemWriter: TrackWriter,
        systemCapture: SystemAudioCapture,
        micWriter: TrackWriter?,
        micCapture: MicrophoneCapture?,
        startWarnings: [String]
    ) {
        self.folder = folder
        self.startHostTime = startHostTime
        self.pauses = pauses
        self.startedAt = startedAt
        self.metadata = metadata
        self.store = store
        self.folderLock = folderLock
        self.systemWriter = systemWriter
        self.systemCapture = systemCapture
        self.micWriter = micWriter
        self.micCapture = micCapture
        self.startWarnings = startWarnings
    }

    /// Hands the folder lock to whoever saves the recording after stop().
    func takeFolderLock() -> FolderLock? {
        defer { folderLock = nil }
        return folderLock
    }

    static func start(
        title: String,
        source: CaptureSource,
        recordMicrophone: Bool,
        participants: [String] = [],
        language: String? = nil,
        store: RecordingStore
    ) async throws -> RecordingSession {
        var warnings: [String] = []

        // 1. Permissions. System audio is required, so it is settled first (no point
        //    asking about the microphone for a recording that cannot start); the
        //    microphone is optional.
        switch Permissions.systemAudioStatus() {
        case .denied:
            throw SystemAudioError.permissionDenied
        case .notDetermined:
            if !(await Permissions.requestSystemAudio()) {
                throw SystemAudioError.permissionDenied
            }
        case .granted, .unknown:
            break
        }

        var useMicrophone = recordMicrophone
        if useMicrophone {
            switch Permissions.microphoneStatus() {
            case .granted:
                break
            case .notDetermined, .unknown:
                if !(await Permissions.requestMicrophone()) {
                    useMicrophone = false
                    warnings.append("Microphone access was not allowed, so only the meeting audio is recorded.")
                }
            case .denied:
                useMicrophone = false
                warnings.append("Microphone access is off for MeetScribe, so only the meeting audio is recorded.")
            }
        }

        // 2. Folder (locked, with a session.json saying "recording" from the first
        //    moment, so a crash at any later point is recovered on the next launch).
        let startedAt = Date()
        let folder = try store.makeSessionFolder(title: title, startedAt: startedAt)
        let folderLock = FolderLock(folder: folder)
        if folderLock == nil {
            Log.store.error("Could not lock \(folder.lastPathComponent, privacy: .public)")
        }
        var initial = SessionMetadata(
            title: title,
            startedAt: startedAt,
            captureSource: source.label,
            microphoneEnabled: useMicrophone,
            tracks: [TrackMetadata(kind: .system)] + (useMicrophone ? [TrackMetadata(kind: .mic)] : []),
            appVersion: AppModel.appVersion,
            participants: participants.isEmpty ? nil : participants
        )
        initial.language = language
        initial.warnings = warnings
        try? store.save(initial, in: folder)

        // 3. Writers, all sharing one start time and one pause timeline.
        let startHostTime = HostClock.now()
        let pauses = PauseClock()

        let systemWriter = TrackWriter(
            kind: .system,
            url: folder.appendingPathComponent(TrackKind.system.rawFileName),
            sessionStartHostTime: startHostTime,
            pauses: pauses
        )
        let systemCapture = SystemAudioCapture(source: source, writer: systemWriter)
        let systemInfo: SystemAudioCapture.StartInfo
        do {
            // Off the main thread: starting the device can block while macOS shows
            // its permission prompt, and the menu should stay responsive meanwhile.
            systemInfo = try await Task.detached(priority: .userInitiated) {
                try systemCapture.start()
            }.value
        } catch {
            systemWriter.close()
            try? FileManager.default.removeItem(at: folder)
            folderLock?.release()
            throw error
        }
        warnings.append(contentsOf: systemInfo.warnings)

        var micWriter: TrackWriter?
        var micCapture: MicrophoneCapture?
        var micName: String?
        if useMicrophone {
            let writer = TrackWriter(
                kind: .mic,
                url: folder.appendingPathComponent(TrackKind.mic.rawFileName),
                sessionStartHostTime: startHostTime,
                pauses: pauses
            )
            // macOS sometimes answers "audio service not running" ('stop') while its audio
            // service is busy or restarting: try again a few times before giving up.
            var attempt = 1
            while true {
                let capture = MicrophoneCapture(writer: writer)
                do {
                    micName = try await Task.detached(priority: .userInitiated) {
                        try capture.start()
                    }.value
                    micWriter = writer
                    micCapture = capture
                    if attempt > 1 { Log.audio.notice("Microphone started on attempt \(attempt, privacy: .public)") }
                    break
                } catch {
                    capture.stop()
                    if error is CoreAudioError, attempt < Self.micStartAttempts {
                        Log.audio.notice("Microphone start attempt \(attempt, privacy: .public) failed (\(error.localizedDescription, privacy: .public)); trying again")
                        attempt += 1
                        try? await Task.sleep(for: .milliseconds(800))
                        continue
                    }
                    writer.close()
                    var message = "The microphone could not be started (\(error.localizedDescription)), so only the meeting audio is recorded."
                    if (error as? CoreAudioError)?.status == Self.audioServiceNotRunning {
                        message += " The Mac's audio service is not responding: quit other audio apps and try again, or restart the Mac (Help > Troubleshooting has the one-line fix)."
                    }
                    warnings.append(message)
                    break
                }
            }
        }

        // 4. Now that the devices are known, complete session.json (still "recording").
        var tracks = [TrackMetadata(kind: .system, source: systemInfo.description)]
        if micWriter != nil {
            tracks.append(TrackMetadata(kind: .mic, source: micName))
        }
        var metadata = initial
        metadata.captureSource = systemInfo.description
        metadata.tappedBundleIDs = systemInfo.bundleIDs
        metadata.microphoneEnabled = micWriter != nil
        metadata.tracks = tracks
        metadata.warnings = warnings
        do {
            try store.save(metadata, in: folder)
        } catch {
            Log.store.error("Could not write session.json: \(error.localizedDescription, privacy: .public)")
        }

        return RecordingSession(
            folder: folder,
            startedAt: startedAt,
            metadata: metadata,
            store: store,
            folderLock: folderLock,
            startHostTime: startHostTime,
            pauses: pauses,
            systemWriter: systemWriter,
            systemCapture: systemCapture,
            micWriter: micWriter,
            micCapture: micCapture,
            startWarnings: warnings
        )
    }

    /// Tries to open the microphone this many times when Core Audio reports an error.
    static let micStartAttempts = 4
    /// 'stop' (kAudioHardwareNotRunningError): the audio service is not running.
    static let audioServiceNotRunning = OSStatus(bitPattern: 0x73746F70)

    // MARK: Pause

    var isPaused: Bool { pauses.isPaused }

    /// Seconds since the start, by the clock.
    var secondsSinceStart: Double { HostClock.seconds(from: startHostTime, to: HostClock.now()) }

    /// Length of what has been recorded so far (pauses left out).
    var recordedSeconds: Double { pauses.recordedLength(at: secondsSinceStart) }

    /// Stops keeping audio until resume(). Capture keeps running (so resuming is
    /// instant and cannot fail), but nothing captured meanwhile is written.
    @discardableResult
    func pause() -> Bool {
        guard !isStopped, pauses.pause(at: secondsSinceStart) else { return false }
        savePauses()
        return true
    }

    @discardableResult
    func resume() -> Bool {
        guard !isStopped, pauses.resume(at: secondsSinceStart) else { return false }
        savePauses()
        return true
    }

    private func savePauses() {
        let current = pauses.timeline.pauses
        metadata.pauses = current
        do {
            // Only this field: anything else in session.json stays as it is on disk.
            _ = try store.update(folder: folder) { $0.pauses = current }
        } catch {
            Log.store.error("Could not write session.json: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Stop

    /// Stops capture, closes the files and records what was written.
    /// The returned metadata has status `.finalizing`; FinalizeJob does the rest.
    func stop() -> SessionMetadata {
        guard !isStopped else { return metadata }
        isStopped = true
        let endHostTime = HostClock.now()

        systemCapture?.stop()
        micCapture?.stop()
        for (kind, health) in [(TrackKind.system, systemCapture?.currentHealth), (.mic, micCapture?.currentHealth)] {
            guard let health, health.outageSeconds >= 1 else { continue }
            metadata.warnings.append("\(kind.displayName) was unavailable for \(AppModel.formatDuration(health.outageSeconds)) during the recording; that part is silent.")
        }
        systemCapture = nil
        micCapture = nil

        // Both tracks end at the moment Stop was pressed (or, when stopped while
        // paused, where the pause began).
        let systemSummary = systemWriter.close(paddingUntil: endHostTime)
        apply(systemSummary, to: .system)
        if let micSummary = micWriter?.close(paddingUntil: endHostTime) {
            apply(micSummary, to: .mic)
        }

        if systemSummary.frames > 0 && systemSummary.peak == 0 {
            metadata.warnings.append("The meeting audio track is completely silent. If people were talking, check that MeetScribe is allowed under Privacy & Security > Screen & System Audio Recording.")
        }

        if pauses.isPaused {
            pauses.resume(at: HostClock.seconds(from: startHostTime, to: endHostTime))
        }
        if !pauses.timeline.pauses.isEmpty {
            metadata.pauses = pauses.timeline.pauses
        }
        metadata.endedAt = Date()
        metadata.status = .finalizing
        do {
            try store.save(metadata, in: folder)
        } catch {
            Log.store.error("Could not write session.json: \(error.localizedDescription, privacy: .public)")
        }
        return metadata
    }

    /// Rebuilds the system-audio tap (for a tap that went silent while audio plays).
    func reconnectSystemAudio() {
        systemCapture?.reconnect()
    }

    var systemHealth: RingCapture.Health? { systemCapture?.currentHealth }
    var micHealth: RingCapture.Health? { micCapture?.currentHealth }

    private func apply(_ summary: TrackWriter.Summary, to kind: TrackKind) {
        metadata.updateTrack(kind) { track in
            track.sampleRate = summary.sampleRate
            track.frames = summary.frames
            track.paddedFrames = summary.paddedFrames
            track.peak = summary.peak
        }
        if let error = summary.error {
            metadata.warnings.append("\(kind.displayName) track stopped early: \(error)")
        }
        if summary.droppedBuffers > 0 {
            metadata.warnings.append("\(kind.displayName): \(summary.droppedBuffers) audio buffers could not be converted.")
        }
    }
}
