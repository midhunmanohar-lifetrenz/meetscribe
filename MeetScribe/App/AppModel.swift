import AppKit
import Observation
import ServiceManagement

enum CaptureSource: String, CaseIterable, Identifiable, Sendable {
    /// Everything the Mac plays, except MeetScribe itself. Most reliable.
    case allSystemAudio
    /// Only browsers and meeting apps (Chrome, Safari, Edge, Zoom, Teams, Slack, ...),
    /// so music players and notification sounds stay out of the recording.
    case meetingApps

    var id: String { rawValue }

    var label: String {
        switch self {
        case .allSystemAudio: "All Mac audio"
        case .meetingApps: "Meeting apps"
        }
    }

    var help: String {
        switch self {
        case .allSystemAudio: "Records everything your Mac plays (most reliable)."
        case .meetingApps: "Records only browsers and meeting apps, so music and alert sounds are left out."
        }
    }
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    enum Phase: Equatable {
        case idle
        case starting
        case recording
        case stopping
    }

    // MARK: State shown in the UI

    // (Settable within the app so the screenshot renderer can stage each state.)
    var phase: Phase = .idle
    var currentTitle = ""
    /// Seconds recorded so far (paused time not counted).
    var elapsedSeconds = 0
    /// The recording is paused: nothing is kept until it resumes.
    var isPaused = false
    var systemLevel: Float = 0
    var micLevel: Float = 0
    var micActive = false
    /// Shown while recording when the meeting-audio track stays silent.
    var systemAudioHint: String?
    /// Shown while recording when the microphone delivers nothing or digital silence.
    var micHint: String?
    /// True when the mic hint is about the Privacy setting (so the panel offers it).
    var micHintIsPermission = false
    var infoMessage: String?
    var errorMessage: String?
    /// The six newest recordings (plus older failed saves), shown in the panel.
    var recent: [StoredSession] = []
    /// Recording folders that Clear… would move to the Trash (readable or not).
    var clearableCount = 0
    /// Every readable recording, newest first ("Show all").
    var allRecordings: [StoredSession] = []
    var savingIDs: Set<UUID> = []
    var micPermission: PermissionStatus = .unknown
    var systemAudioPermission: PermissionStatus = .unknown
    var launchAtLogin = false

    // Panel state
    var showingAllRecordings = false
    var recordingSearch = ""
    var settingsExpanded = false
    /// The recording whose participant names are being edited, and the text typed.
    var editingNamesID: UUID?
    var namesDraft = ""
    /// The recording whose "Move to Trash?" confirmation is showing.
    var confirmingTrashID: UUID?

    // Transcripts and Claude (Phase 2)
    /// Progress of the recording being transcribed now.
    var transcriptionProgress: [UUID: TranscribeJob.Progress] = [:]
    /// Recordings waiting in the transcription queue.
    var queuedTranscriptions: Set<UUID> = []
    var languageOptions: [LanguageOption] = []
    var claudeStatus = ClaudeConnection.Status(desktop: .notConnected, code: .notConnected)
    var isConnectingClaude = false
    var confirmingClearAll = false
    /// "With (optional)" field: the other participants' names, comma separated.
    var participantsDraft = ""
    /// A short message shown under one recording row (e.g. after Send to Claude).
    var rowNotice: RowNotice?

    /// Label for the user's own lines in transcripts.
    var myName: String {
        didSet { defaults.set(myName, forKey: Keys.myName) }
    }
    /// Default transcript language (locale identifier).
    var transcriptLanguage: String {
        didSet { defaults.set(transcriptLanguage, forKey: Keys.transcriptLanguage) }
    }
    var autoTranscribe: Bool {
        didSet { defaults.set(autoTranscribe, forKey: Keys.autoTranscribe) }
    }
    /// Experimental: tell the voices on the meeting side apart ("Speaker 1", "Speaker 2").
    var separateSpeakers: Bool {
        didSet { defaults.set(separateSpeakers, forKey: Keys.separateSpeakers) }
    }
    /// Per-recording override from a `meetscribe://transcribe?...&speakers=1|0` link.
    var speakersOverride: [UUID: Bool] = [:]
    /// Names and terms that help the transcriber, comma separated.
    var hintWords: String {
        didSet { defaults.set(hintWords, forKey: Keys.hintWords) }
    }
    /// Lets the Claude connector see every recording, not only those sent to Claude.
    var shareAllWithClaude: Bool {
        didSet { defaults.set(shareAllWithClaude, forKey: MeetingLibrary.shareAllKey) }
    }

    var draftTitle = ""

    var captureSource: CaptureSource {
        didSet { defaults.set(captureSource.rawValue, forKey: Keys.captureSource) }
    }

    var recordMicrophone: Bool {
        didSet { defaults.set(recordMicrophone, forKey: Keys.recordMicrophone) }
    }

    /// Safety net for a forgotten recording.
    let maxRecordingHours: Double

    var isBusy: Bool { phase != .idle }
    var isSaving: Bool { !savingIDs.isEmpty }
    var needsCleanShutdown: Bool { phase != .idle || !finalizeTasks.isEmpty }

    var elapsedText: String { Self.format(seconds: elapsedSeconds) }

    var recordingsFolder: URL { store.root }

    // MARK: Private

    /// When the recording last resumed after a pause.
    private var resumedAt: Date?

    private enum Keys {
        static let captureSource = "captureSource"
        static let recordMicrophone = "recordMicrophone"
        static let maxRecordingHours = "maxRecordingHours"
        static let myName = "myName"
        static let transcriptLanguage = "transcriptLanguage"
        static let autoTranscribe = "autoTranscribe"
        static let separateSpeakers = "separateSpeakers"
        static let hintWords = "hintWords"
    }

    private struct RecentURL {
        let text: String
        let date: Date
    }

    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let store: RecordingStore
    /// A model staged for screenshots: no system calls, no background work.
    @ObservationIgnored let isDemo: Bool
    @ObservationIgnored private(set) var session: RecordingSession?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private(set) var finalizeTasks: [UUID: Task<Void, Never>] = [:]
    // Transcription queue (see AppModel+Library.swift).
    @ObservationIgnored var transcriptionQueue: [(session: StoredSession, language: String)] = []
    @ObservationIgnored var transcriptionJob: Task<SessionMetadata, Never>?
    @ObservationIgnored var transcribingID: UUID?
    @ObservationIgnored var rowNoticeToken = 0
    /// Recordings to transcribe as soon as they are saved, with the language.
    @ObservationIgnored var transcribeWhenSaved: [UUID: String] = [:]
    /// Recordings whose participant names changed during their transcription run.
    @ObservationIgnored var rerunAfterTranscription: Set<UUID> = []
    /// The recording the current error message is about (cleared by its later success).
    @ObservationIgnored var errorRecordingID: UUID?
    /// Screenshots only: the recording shown as being recorded.
    @ObservationIgnored var demoCurrentID: UUID?
    /// Identifies the latest info message (an older timer must not hide a newer one).
    @ObservationIgnored var infoToken = 0
    /// Recordings whose ✨ press is being handled (the status check runs in the background).
    @ObservationIgnored var sendingToClaude: Set<UUID> = []
    @ObservationIgnored private var lastURL: RecentURL?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var didLaunch = false
    @ObservationIgnored private var pendingURLs: [URL] = []
    /// Set when Stop arrives while a recording is still starting ("" = no reason).
    @ObservationIgnored private var pendingStopReason: String?

    var hasLaunched: Bool { didLaunch }

    init(store: RecordingStore = RecordingStore(), defaults: UserDefaults = .standard, isDemo: Bool = false) {
        self.store = store
        self.defaults = defaults
        self.isDemo = isDemo
        captureSource = CaptureSource(rawValue: defaults.string(forKey: Keys.captureSource) ?? "") ?? .allSystemAudio
        recordMicrophone = defaults.object(forKey: Keys.recordMicrophone) as? Bool ?? true
        let hours = defaults.double(forKey: Keys.maxRecordingHours)
        maxRecordingHours = hours > 0 ? hours : 4
        myName = defaults.string(forKey: Keys.myName) ?? Self.defaultMyName()
        transcriptLanguage = defaults.string(forKey: Keys.transcriptLanguage) ?? "en_IN"
        autoTranscribe = defaults.object(forKey: Keys.autoTranscribe) as? Bool ?? true
        separateSpeakers = defaults.object(forKey: Keys.separateSpeakers) as? Bool ?? false
        hintWords = defaults.string(forKey: Keys.hintWords) ?? "Lifetrenz"
        shareAllWithClaude = defaults.bool(forKey: MeetingLibrary.shareAllKey)
    }

    /// First name from the macOS account ("Midhun M" -> "Midhun"), or "Me".
    static func defaultMyName() -> String {
        let first = NSFullUserName()
            .split(whereSeparator: { $0 == " " || $0 == "." || $0 == "_" })
            .first.map(String.init) ?? ""
        return first.isEmpty || first.contains(where: \.isNumber) ? "Me" : first
    }

    // MARK: Lifecycle

    /// Distributed notification a second copy of the app uses to hand its URLs to the
    /// copy that is already running.
    static let forwardedURLNotification = Notification.Name("com.lifetrenz.meetscribe.forwardedURL")

    /// Called by a second copy of MeetScribe instead of didFinishLaunching: passes any
    /// meetscribe:// URLs to the running copy and quits, so two copies never record
    /// or recover at the same time.
    func handOffToRunningInstance() {
        Log.app.notice("Another MeetScribe is already running; handing over \(self.pendingURLs.count, privacy: .public) URL(s) and quitting")
        for url in pendingURLs {
            DistributedNotificationCenter.default().postNotificationName(
                Self.forwardedURLNotification,
                object: url.absoluteString,
                userInfo: nil,
                deliverImmediately: true
            )
        }
        pendingURLs.removeAll()
        NSApp.terminate(nil)
    }

    func didFinishLaunching() {
        guard !didLaunch else { return }
        didLaunch = true
        Log.app.notice("MeetScribe \(Self.appVersion, privacy: .public) launched")
        AppLogFile.shared.start()
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Self.forwardedURLNotification,
            object: nil,
            queue: .main
        ) { notification in
            guard let text = notification.object as? String, let url = URL(string: text) else { return }
            MainActor.assumeIsolated {
                AppModel.shared.handle(url: url)
            }
        })
        refreshPermissions()
        refreshLaunchAtLogin()
        refreshRecent()
        observeSystemEvents()
        recoverIncompleteSessions()
        refreshClaudeStatus()
        loadLanguageOptions()
        resumeInterruptedTranscriptions()

        // URLs that launched the app arrive before launch finishes, when AppKit
        // ignores terminate() and crash recovery has not run yet. Handle them now.
        let queued = pendingURLs
        pendingURLs.removeAll()
        if !queued.isEmpty {
            Task { @MainActor in
                for url in queued { self.handle(url: url) }
            }
        }
    }

    func prepareForQuit() async {
        // Let a start that is waiting on a permission prompt settle first.
        for _ in 0..<50 where phase == .starting {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if phase == .recording {
            stopRecording()
        }
        // A transcription in progress is simply resumed on the next launch.
        cancelTranscriptions()
        for task in Array(finalizeTasks.values) {
            await task.value
        }
    }

    // MARK: Recording

    /// `participants` (from a link) replaces the panel's "With" field for this start;
    /// the field is left as typed in that case.
    func startRecording(title: String? = nil, participants linkParticipants: String? = nil) {
        guard phase == .idle else { return }
        let typed = (title ?? draftTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = typed.isEmpty ? "Meeting" : typed
        let usesDraft = linkParticipants == nil
        let participants = Self.parseNames(linkParticipants ?? participantsDraft)
        phase = .starting
        errorMessage = nil
        infoMessage = nil

        Task {
            do {
                let newSession = try await RecordingSession.start(
                    title: resolvedTitle,
                    source: captureSource,
                    recordMicrophone: recordMicrophone,
                    participants: participants,
                    language: transcriptionAvailable ? transcriptLanguage : nil,
                    store: store
                )
                session = newSession
                currentTitle = newSession.metadata.title
                micActive = newSession.micWriter != nil
                elapsedSeconds = 0
                systemAudioHint = nil
                draftTitle = ""
                if usesDraft { participantsDraft = "" }
                if !newSession.startWarnings.isEmpty {
                    showInfo(newSession.startWarnings.joined(separator: " "))
                }
                phase = .recording
                HelpWindow.recordingChanged(isRecording: true)
                startTicker()
                refreshRecent()
                Log.app.notice("Recording started: \(newSession.folder.lastPathComponent, privacy: .public)")
                // Stop, toggle or sleep arrived while starting: honour it now.
                if let reason = pendingStopReason {
                    pendingStopReason = nil
                    stopRecording(reason: reason.isEmpty ? nil : reason)
                }
            } catch {
                phase = .idle
                pendingStopReason = nil
                showError(error.localizedDescription)
                Log.app.error("Could not start recording: \(error.localizedDescription, privacy: .public)")
            }
            refreshPermissions()
        }
    }

    /// Stops the current recording and starts saving it in the background, so a new
    /// recording can begin straight away (back-to-back meetings). While a recording is
    /// still starting, the stop is remembered and carried out as soon as it has started.
    func stopRecording(reason: String? = nil) {
        if phase == .starting {
            pendingStopReason = reason ?? ""
            Log.app.notice("Stop requested while starting; will stop right after start")
            return
        }
        guard phase == .recording, let current = session else { return }
        phase = .stopping
        ticker?.cancel()
        ticker = nil

        let metadata = current.stop()
        session = nil
        isPaused = false
        resumedAt = nil
        systemLevel = 0
        micLevel = 0
        micActive = false
        systemAudioHint = nil
        micHint = nil
        phase = .idle
        HelpWindow.recordingChanged(isRecording: false)
        if let reason {
            showInfo(reason)
        }
        Log.app.notice("Recording stopped: \(current.folder.lastPathComponent, privacy: .public)")
        finalize(StoredSession(folder: current.folder, metadata: metadata), recovering: false, lock: current.takeFolderLock())
    }

    func reconnectSystemAudio() {
        session?.reconnectSystemAudio()
    }

    /// Pauses the recording. Capture keeps running, but nothing is written until
    /// Resume, so the saved recording and its transcript skip the paused part.
    func pauseRecording() {
        guard phase == .recording, let session, session.pause() else { return }
        isPaused = true
        systemLevel = 0
        micLevel = 0
        systemAudioHint = nil
        micHint = nil
        micHintIsPermission = false
        Log.app.notice("Recording paused after \(Int(session.recordedSeconds), privacy: .public) s")
    }

    func resumeRecording() {
        guard phase == .recording, let session, session.resume() else { return }
        isPaused = false
        resumedAt = Date()
        Log.app.notice("Recording resumed")
    }

    func togglePause() {
        if isPaused { resumeRecording() } else { pauseRecording() }
    }

    func toggleRecording() {
        switch phase {
        case .idle: startRecording()
        case .recording, .starting: stopRecording()
        case .stopping: break
        }
    }

    // MARK: URL scheme

    func handle(url: URL) {
        guard didLaunch else {
            pendingURLs.append(url)
            return
        }
        // The same event can arrive through both the Apple Event handler and
        // application(_:open:); never act on it twice (a doubled "toggle" would undo itself).
        let now = Date()
        if let lastURL, lastURL.text == url.absoluteString, now.timeIntervalSince(lastURL.date) < 1 {
            return
        }
        lastURL = RecentURL(text: url.absoluteString, date: now)

        guard let command = URLCommand(url: url) else {
            Log.app.error("Ignoring unknown URL \(url.absoluteString, privacy: .public)")
            return
        }
        Log.app.notice("URL command: \(url.absoluteString, privacy: .public)")
        switch command {
        case .start(let title, let participants):
            guard phase == .idle else {
                showInfo("Already recording \"\(currentTitle)\", so the start link was ignored.")
                return
            }
            startRecording(title: title, participants: participants)
        case .stop:
            stopRecording()
        case .toggle:
            toggleRecording()
        case .pause, .resume, .togglePause:
            guard phase == .recording else {
                showInfo(phase == .starting
                    ? "The recording is still starting; try again in a moment."
                    : "Not recording, so there is nothing to pause or resume.")
                return
            }
            switch command {
            case .pause: pauseRecording()
            case .resume: resumeRecording()
            default: togglePause()
            }
        case .openFolder:
            openRecordingsFolder()
        case .transcribe(let reference, let language, let force, let speakers):
            requestTranscription(reference: reference, language: language, force: force, speakers: speakers)
        case .quit:
            // applicationShouldTerminate stops and saves a running recording first.
            NSApp.terminate(nil)
        case .help(let section):
            HelpWindow.show(anchor: HelpAnchors.resolve(section))
        case .dismiss:
            dismissMessages()
        }
    }

    // MARK: Files

    /// Shows the log file in Finder (up to date as of now).
    func showLog() {
        AppLogFile.shared.flush()
        let url = AppLogFile.url
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    func openRecordingsFolder() {
        try? store.ensureRoot()
        NSWorkspace.shared.open(store.root)
    }

    func play(_ stored: StoredSession) {
        if let url = stored.mixedFileURL {
            NSWorkspace.shared.open(url)
        } else {
            reveal(stored)
        }
    }

    func reveal(_ stored: StoredSession) {
        NSWorkspace.shared.activateFileViewerSelecting([stored.folder])
    }

    func dismissMessages() {
        errorMessage = nil
        infoMessage = nil
        errorRecordingID = nil
    }

    /// Reloads the recordings: the newest ones (plus older failed saves, so their
    /// Retry stays reachable) and the full list behind "Show all".
    func refreshRecent() {
        let all = store.allSessions()
        allRecordings = all
        recent = LibraryRules.recent(all)
        clearableCount = RecordingCleaner.candidates(in: store).count
    }

    func isSaving(_ stored: StoredSession) -> Bool {
        savingIDs.contains(stored.id)
    }

    func isCurrent(_ stored: StoredSession) -> Bool {
        session?.metadata.id == stored.id || (isDemo && demoCurrentID == stored.id)
    }

    // MARK: Permissions & settings

    func refreshPermissions() {
        guard !isDemo else { return }
        micPermission = Permissions.microphoneStatus()
        systemAudioPermission = Permissions.systemAudioStatus()
    }

    func requestMicrophoneAccess() {
        if micPermission == .notDetermined {
            Task {
                _ = await Permissions.requestMicrophone()
                refreshPermissions()
            }
        } else {
            Permissions.openMicrophoneSettings()
        }
    }

    func requestSystemAudioAccess() {
        if systemAudioPermission == .notDetermined {
            Task {
                _ = await Permissions.requestSystemAudio()
                refreshPermissions()
            }
        } else {
            Permissions.openSystemAudioSettings()
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard !isDemo else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            showError("Could not change Launch at Login: \(error.localizedDescription)")
        }
        refreshLaunchAtLogin()
    }

    private func refreshLaunchAtLogin() {
        guard !isDemo else { return }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: - Private

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                self.tick(count: ticks)
                ticks += 1
            }
        }
    }

    private func tick(count: Int) {
        guard phase == .recording, let session else { return }

        // Clock time since the start (for the hints and the safety net); the timer
        // shows what was recorded, which stands still while paused.
        let elapsed = session.secondsSinceStart
        let seconds = Int(session.recordedSeconds)
        if seconds != elapsedSeconds { elapsedSeconds = seconds }

        if session.isPaused {
            // Nothing is kept while paused, so there is nothing to warn about. The
            // writers keep metering the audio, so the hints are right again on Resume.
            _ = session.systemWriter.readMeter()
            _ = session.micWriter?.readMeter()
            if systemLevel != 0 { systemLevel = 0 }
            if micLevel != 0 { micLevel = 0 }
            if systemAudioHint != nil { systemAudioHint = nil }
            if micHint != nil { micHint = nil }
            if micHintIsPermission { micHintIsPermission = false }
        } else {
            updateLevelsAndHints(session, elapsed: elapsed)
        }

        if let error = session.systemWriter.currentError ?? session.micWriter?.currentError {
            stopRecording(reason: "Recording stopped because audio could not be written: \(error)")
            errorMessage = infoMessage
            infoMessage = nil
            return
        }

        // Every 5 s: disk space and maximum length (by the clock, so a recording left
        // paused is stopped too).
        guard count % 50 == 0 else { return }
        if let free = Self.freeDiskSpace(at: session.folder), free < 300_000_000 {
            stopRecording(reason: "Recording stopped because the disk is almost full.")
        } else if elapsed > maxRecordingHours * 3600 {
            stopRecording(reason: "Recording stopped automatically after \(Int(maxRecordingHours)) hours.")
        }
    }

    private func updateLevelsAndHints(_ session: RecordingSession, elapsed: Double) {
        // A silence that began before a pause is only counted from the Resume, so a
        // long break does not raise "no sound for N s" the moment recording resumes.
        let sinceResume = resumedAt.map { Date().timeIntervalSince($0) } ?? .infinity
        let system = session.systemWriter.readMeter()
        systemLevel = max(AudioMath.meterLevel(peak: system.peak), systemLevel * 0.8)

        // Microphone hints. Silence is judged by how long it has lasted, not by "was
        // there ever sound", so a microphone that dies mid-meeting is noticed too.
        var newMicHint: String?
        var newMicHintIsPermission = false
        if let micWriter = session.micWriter {
            let mic = micWriter.readMeter()
            micLevel = max(AudioMath.meterLevel(peak: mic.peak), micLevel * 0.8)
            if let problem = session.micHealth?.problem {
                newMicHint = Self.sentence(problem) + " Recording continues and picks it up again when it is back."
            } else if elapsed >= 12 && mic.buffers == 0 {
                newMicHint = "No microphone audio is arriving."
            } else if elapsed >= 12 && mic.maxPeak == 0 {
                // Exact zeros: a real microphone always picks up some noise.
                newMicHint = "The microphone is sending pure silence. Check that MeetScribe is allowed under Privacy & Security > Microphone."
                newMicHintIsPermission = true
            } else if let quiet = mic.secondsSinceSound.map({ min($0, sinceResume) }), quiet >= 60 {
                newMicHint = "No sound from your microphone for \(Int(quiet)) s. If you have been talking, check the microphone."
            }
        }
        if newMicHint != micHint { micHint = newMicHint }
        if newMicHintIsPermission != micHintIsPermission { micHintIsPermission = newMicHintIsPermission }

        // Meeting-audio hints: a pause in the conversation is normal, so only a long
        // silence (or a tap that never heard anything) offers Reconnect.
        let hint: String?
        if let problem = session.systemHealth?.problem {
            hint = Self.sentence(problem)
        } else if elapsed < 12 {
            hint = nil
        } else if system.buffers == 0 {
            hint = "No meeting audio is arriving yet. It starts when an app plays sound."
        } else if !system.hasSound {
            hint = system.maxPeak == 0 && systemAudioPermission != .granted
                ? "Meeting audio is pure silence. If people are talking, allow System Audio Recording for MeetScribe."
                : "Meeting audio is silent so far. If people are talking, press Reconnect."
        } else if let quiet = system.secondsSinceSound.map({ min($0, sinceResume) }), quiet >= 45 {
            hint = "No meeting audio for \(Int(quiet)) s. If people are talking, press Reconnect."
        } else {
            hint = nil
        }
        if hint != systemAudioHint { systemAudioHint = hint }
    }

    /// Saves a recording in the background while holding its folder lock.
    private func finalize(_ stored: StoredSession, recovering: Bool, lock: FolderLock?) {
        let id = stored.id
        guard finalizeTasks[id] == nil else {
            lock?.release()
            return
        }
        savingIDs.insert(id)
        refreshRecent()
        let store = self.store

        finalizeTasks[id] = Task {
            let updated = await Task.detached(priority: .utility) {
                FinalizeJob.run(stored, store: store, recovering: recovering)
            }.value
            lock?.release()
            if updated.status == .empty {
                FinalizeJob.discardEmptyRecording(stored.folder)
            }
            savingIDs.remove(id)
            finalizeTasks[id] = nil
            refreshRecent()
            switch updated.status {
            case .failed:
                showError("Could not completely save \"\(updated.title)\". The raw audio was kept; use Retry in Recent recordings.", recording: id)
            case .recovered:
                showInfo("Recovered \"\(updated.title)\" after an unexpected stop.")
            case .empty:
                showInfo("Nothing was recorded in \"\(updated.title)\", so it was discarded.")
            default:
                if errorRecordingID == id { dismissMessages() }
            }
            // Next step of the pipeline: the conversation transcript. A recording that
            // already has one (a retried save) keeps it unless a run was asked for.
            let saved = StoredSession(folder: stored.folder, metadata: updated)
            let requested = transcribeWhenSaved.removeValue(forKey: id)
            if transcriptionAvailable,
               updated.status == .ready || updated.status == .recovered || (updated.status == .failed && requested != nil) {
                if let requested {
                    transcribe(saved, language: requested)
                } else if autoTranscribe && !hasTranscript(saved) {
                    transcribe(saved, language: retryLanguage(for: saved))
                }
            }
        }
    }

    /// Saves recordings whose capture or saving never finished (crash, forced quit,
    /// power loss). A folder whose lock is held belongs to a live recording or save
    /// (here or in another MeetScribe) and is left alone.
    private func recoverIncompleteSessions() {
        for stored in store.allSessions() {
            if stored.metadata.status.isIncomplete {
                guard !isCurrent(stored), finalizeTasks[stored.id] == nil else { continue }
                guard let lock = FolderLock(folder: stored.folder) else {
                    Log.app.notice("Skipping \(stored.folder.lastPathComponent, privacy: .public): in use")
                    continue
                }
                Log.app.notice("Recovering \(stored.folder.lastPathComponent, privacy: .public)")
                finalize(stored, recovering: true, lock: lock)
            } else {
                FinalizeJob.removeLeftoverRawFiles(stored)
            }
        }
    }

    /// Runs saving again for a recording whose save failed (raw audio was kept).
    func retry(_ stored: StoredSession) {
        guard stored.metadata.status == .failed, !isSaving(stored) else { return }
        guard !isTranscribing(stored) else {
            showError("\"\(stored.metadata.title)\" is being transcribed; retry saving when that finishes.")
            return
        }
        guard let lock = FolderLock(folder: stored.folder) else {
            showError("\"\(stored.metadata.title)\" is in use by another copy of MeetScribe.")
            return
        }
        dismissMessages()
        finalize(stored, recovering: false, lock: lock)
    }

    private func observeSystemEvents() {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AppModel.shared.stopRecording(reason: "Recording stopped because the Mac went to sleep.")
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AppModel.shared.refreshPermissions()
            }
        })
    }

    private static func freeDiskSpace(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    static func format(seconds: Int) -> String {
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Text as one sentence ending in a single period.
    static func sentence(_ text: String) -> String {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix(".") { trimmed.removeLast() }
        return trimmed + "."
    }

    static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) s" }
        let h = total / 3600
        let m = (total % 3600) / 60
        return h > 0 ? "\(h) h \(m) min" : "\(m) min"
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }
}
