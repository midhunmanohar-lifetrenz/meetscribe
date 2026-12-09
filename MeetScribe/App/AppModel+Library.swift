import AppKit
import Foundation

/// A message shown under one recording row, optionally with a button.
struct RowNotice: Equatable {
    enum Action: Equatable {
        case connectClaude
        case transcribe
    }

    let id: UUID
    let text: String
    let action: Action?
    let token: Int
}

struct LanguageOption: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let installed: Bool
}

/// Transcripts, Claude, and managing recordings (Phase 2). The decisions themselves
/// live in LibraryRules, ClaudeStatus and ClaudeRequests, which are unit tested.
@MainActor
extension AppModel {
    var transcriptionAvailable: Bool {
        if isDemo { return true }
        if #available(macOS 26.0, *) { return true }
        return false
    }

    var effectiveMyName: String {
        let name = myName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Me" : name
    }

    static func parseNames(_ text: String) -> [String] {
        LibraryRules.parseNames(text)
    }

    /// Busy recordings cannot be moved to the Trash, renamed or transcribed again.
    func isBusy(_ stored: StoredSession) -> Bool {
        isCurrent(stored) || isSaving(stored) || isTranscribing(stored)
    }

    /// Being transcribed now or waiting in the queue.
    func isTranscribing(_ stored: StoredSession) -> Bool {
        transcribingID == stored.id || queuedTranscriptions.contains(stored.id)
    }

    /// Recorded and saved (or saved in part), so it can be played and transcribed.
    func isSaved(_ stored: StoredSession) -> Bool {
        !isSaving(stored) && !isCurrent(stored)
            && [.ready, .recovered, .failed].contains(stored.metadata.status)
    }

    func hasTranscript(_ stored: StoredSession) -> Bool {
        stored.transcriptMarkdownURL != nil
    }

    func documents(of stored: StoredSession) -> [String] {
        store.documents(in: stored.folder)
    }

    var sharedWithClaudeCount: Int {
        allRecordings.filter(\.metadata.isSharedWithClaude).count
    }

    // MARK: - Messages

    /// Shows an info or success message, clearing an older error (which would hide it).
    /// Shows an info message, clearing an older error (which would hide it). Messages
    /// stay until dismissed: most arrive while the panel is closed (why a recording
    /// stopped, a recovery). `autoHide` is only for direct feedback to a click made
    /// in the open panel; its countdown does not run while the Mac sleeps.
    func showInfo(_ text: String, autoHide: Bool = false) {
        errorMessage = nil
        errorRecordingID = nil
        infoMessage = text
        infoToken += 1
        Log.app.notice("Info shown: \(text, privacy: .public)")
        guard autoHide, !isDemo else { return }
        let token = infoToken
        Task {
            try? await Task.sleep(for: .seconds(20), clock: .suspending)
            if infoToken == token { infoMessage = nil }
        }
    }

    /// Shows an error; `recording` ties it to a recording, so a later success for that
    /// recording clears it.
    func showError(_ text: String, recording: UUID? = nil) {
        infoMessage = nil
        errorMessage = text
        errorRecordingID = recording
        Log.app.error("Error shown: \(text, privacy: .public)")
    }

    // MARK: - Transcription

    func transcriptState(for stored: StoredSession) -> TranscriptState {
        LibraryRules.transcriptState(
            metadata: stored.metadata,
            hasTranscriptFile: hasTranscript(stored),
            progress: transcriptionProgress[stored.id],
            queued: queuedTranscriptions.contains(stored.id),
            transcriptionAvailable: transcriptionAvailable
        )
    }

        /// The language a recording is (re)transcribed in: the last one asked for, else
    /// the one chosen when it was recorded (nil: the current default). Every path without an
    /// explicit language uses it, so a recording keeps its own language.
    func retryLanguage(for stored: StoredSession) -> String? {
        stored.metadata.transcript.map { $0.requestedLanguage ?? $0.language } ?? stored.metadata.language
    }

    /// Queues a recording for transcription (one at a time, in the background). A
    /// recording that is still being recorded or saved is transcribed once it is saved.
    func transcribe(_ stored: StoredSession, language: String? = nil) {
        guard transcriptionAvailable else {
            showError(TranscriptionError.unavailable.localizedDescription)
            return
        }
        let chosen = language ?? retryLanguage(for: stored) ?? transcriptLanguage
        if isCurrent(stored) || isSaving(stored) {
            transcribeWhenSaved[stored.id] = chosen
            return
        }
        guard !isTranscribing(stored) else { return }
        guard stored.metadata.status != .empty else {
            showError("\"\(stored.metadata.title)\" has no audio to transcribe.")
            return
        }
        _ = try? store.update(folder: stored.folder) { metadata in
            var info = metadata.transcript ?? TranscriptInfo(status: .pending, language: chosen)
            info.status = .pending
            info.requestedLanguage = chosen
            info.error = nil
            metadata.transcript = info
        }
        transcriptionQueue.append((stored, chosen))
        queuedTranscriptions.insert(stored.id)
        refreshRecent()
        processTranscriptionQueue()
    }

    /// `meetscribe://transcribe[?id=…][&language=…][&force=1]`: says what happened.
    func requestTranscription(reference: String?, language: String?, force: Bool, speakers: Bool? = nil) {
        guard transcriptionAvailable else {
            showError(TranscriptionError.unavailable.localizedDescription)
            return
        }
        guard let stored = LibraryRules.resolve(reference, in: store.allSessions()) else {
            showError("No recording matches \"\(reference ?? "latest")\".")
            return
        }
        let title = stored.metadata.title
        let decision = LibraryRules.transcribeDecision(
            metadata: stored.metadata,
            hasTranscriptFile: hasTranscript(stored),
            isRecordingOrSaving: isCurrent(stored) || isSaving(stored),
            isQueuedOrRunning: isTranscribing(stored),
            force: force || language != nil || speakers != nil
        )
        if let speakers, decision == .transcribe || decision == .afterSave { speakersOverride[stored.id] = speakers }
        switch decision {
        case .transcribe:
            transcribe(stored, language: language)
            if isTranscribing(stored) { showInfo("Transcribing \"\(title)\".") }
        case .afterSave:
            transcribeWhenSaved[stored.id] = language ?? retryLanguage(for: stored) ?? transcriptLanguage
            showInfo("\"\(title)\" is still being recorded or saved; it is transcribed as soon as it is saved.")
        case .alreadyQueued:
            showInfo("\"\(title)\" is already being transcribed.")
        case .alreadyTranscribed:
            showInfo("\"\(title)\" already has a transcript. To redo it, use More > Transcribe Again (or add force=1 to the link).")
        case .nothingToTranscribe:
            showError("\"\(title)\" has no audio to transcribe.")
        }
    }

    func processTranscriptionQueue() {
        guard transcriptionJob == nil, !transcriptionQueue.isEmpty, !isDemo else { return }
        guard #available(macOS 26.0, *) else { return }

        let (stored, language) = transcriptionQueue.removeFirst()
        guard FileManager.default.fileExists(atPath: stored.folder.path) else {
            queuedTranscriptions.remove(stored.id)
            processTranscriptionQueue()
            return
        }
        guard let lock = FolderLock(folder: stored.folder) else {
            // Still in use (for example by another copy of MeetScribe): try again shortly.
            transcriptionQueue.append((stored, language))
            Task {
                try? await Task.sleep(for: .seconds(3))
                processTranscriptionQueue()
            }
            return
        }

        let id = stored.id
        queuedTranscriptions.remove(id)
        transcribingID = id
        transcriptionProgress[id] = .transcribing(0)
        let options = TranscribeJob.Options(
            language: language,
            myName: effectiveMyName,
            hintWords: Self.parseNames(hintWords),
            separateSpeakers: speakersOverride.removeValue(forKey: id) ?? separateSpeakers
        )
        let store = self.store
        let model = self
        let job = Task.detached(priority: .utility) { () -> SessionMetadata in
            await TranscribeJob.run(stored, store: store, transcriber: AppleSpeechTranscriber(), options: options, separator: FluidSpeakerSeparator()) { progress in
                Task { @MainActor in model.updateTranscriptionProgress(id, progress) }
            }
        }
        transcriptionJob = job

        Task {
            let updated = await job.value
            lock.release()
            transcriptionJob = nil
            transcribingID = nil
            transcriptionProgress[id] = nil
            refreshRecent()
            // A language model may have been downloaded: "(downloads once)" goes away.
            loadLanguageOptions()
            switch updated.transcript?.status {
            case .failed?:
                let kept = StoredSession(folder: stored.folder, metadata: updated).transcriptMarkdownURL != nil
                showError(
                    "Could not transcribe \"\(updated.title)\": \(updated.transcript?.error ?? "unknown error")"
                        + (kept ? " The previous transcript was kept." : ""),
                    recording: id
                )
            case .ready?:
                if errorRecordingID == id {
                    errorMessage = nil
                    errorRecordingID = nil
                }
            default:
                break
            }
            // Names changed while this run was going: run again with them.
            if rerunAfterTranscription.remove(id) != nil, updated.transcript?.status != .running,
               let fresh = try? store.load(folder: stored.folder) {
                transcribe(StoredSession(folder: stored.folder, metadata: fresh), language: language)
            }
            processTranscriptionQueue()
        }
    }

    /// Progress from the running job; republished only when the whole percentage or
    /// the phase changes, so the panel does not redraw for every result.
    func updateTranscriptionProgress(_ id: UUID, _ progress: TranscribeJob.Progress) {
        guard transcribingID == id else { return }  // a late update after the job ended
        if let current = transcriptionProgress[id], Self.samePercent(current, progress) { return }
        transcriptionProgress[id] = progress
    }

    private static func samePercent(_ a: TranscribeJob.Progress, _ b: TranscribeJob.Progress) -> Bool {
        switch (a, b) {
        case (.downloading(let x), .downloading(let y)), (.transcribing(let x), .transcribing(let y)):
            return Int(x * 100) == Int(y * 100)
        default:
            return false
        }
    }

    /// Recordings whose transcription was interrupted by a quit carry on at launch.
    func resumeInterruptedTranscriptions() {
        guard transcriptionAvailable, !isDemo else { return }
        for stored in store.allSessions() {
            guard let info = stored.metadata.transcript, info.status == .running || info.status == .pending else { continue }
            transcribe(stored, language: info.requestedLanguage ?? info.language)
        }
    }

    /// Stops transcribing (used when quitting); unfinished work resumes next launch.
    func cancelTranscriptions() {
        transcriptionQueue.removeAll()
        queuedTranscriptions.removeAll()
        transcriptionJob?.cancel()
    }

    func loadLanguageOptions() {
        guard !isDemo, #available(macOS 26.0, *) else { return }
        Task {
            let available = await AppleSpeechTranscriber.availableLanguages()
            languageOptions = available.map {
                LanguageOption(id: $0.identifier, name: TranscriptFormatter.languageName($0.identifier), installed: $0.installed)
            }
        }
    }

    func openTranscript(_ stored: StoredSession) {
        guard let url = stored.transcriptMarkdownURL else { return }
        openTextFile(url)
    }

    func openDocument(_ stored: StoredSession, name: String) {
        let url = stored.folder
            .appendingPathComponent(RecordingStore.documentsFolderName, isDirectory: true)
            .appendingPathComponent(name)
        openTextFile(url)
    }

    /// Markdown opens in TextEdit: readable as plain text and always present (the
    /// default app for .md may be a code editor).
    private func openTextFile(_ url: URL) {
        if let textEdit = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Participant names

    func beginEditingNames(_ stored: StoredSession) {
        namesDraft = (stored.metadata.participants ?? []).joined(separator: ", ")
        editingNamesID = stored.id
    }

    /// Saves the names and redoes an existing transcript with them (after the current
    /// run, when one is going).
    func saveParticipantNames(_ stored: StoredSession) {
        editingNamesID = nil
        let parsed = Self.parseNames(namesDraft)
        let updated: SessionMetadata
        do {
            updated = try store.update(folder: stored.folder) { $0.participants = parsed.isEmpty ? nil : parsed }
        } catch {
            showError("Could not save the names: \(error.localizedDescription)")
            return
        }
        refreshRecent()
        // Only a recording that has (or tried to get) a transcript is redone.
        guard transcriptionAvailable, updated.transcript != nil, isSaved(stored) || isTranscribing(stored) else { return }
        if transcribingID == stored.id {
            rerunAfterTranscription.insert(stored.id)
            showInfo("Names saved. The transcript is redone with them when the current run finishes.", autoHide: true)
        } else if !queuedTranscriptions.contains(stored.id) {
            // A queued run reads the names when it starts; otherwise start one now.
            transcribe(StoredSession(folder: stored.folder, metadata: updated), language: updated.transcript?.language)
        }
    }

    // MARK: - Trash

    /// Moves one recording's folder to the Trash (recoverable from Finder).
    @discardableResult
    func moveToTrash(_ stored: StoredSession) -> Bool {
        confirmingTrashID = nil
        guard !isBusy(stored) else {
            showError("\"\(stored.metadata.title)\" is still being recorded, saved or transcribed.")
            return false
        }
        // Not locked by anyone (this app or another copy) right now.
        guard let lock = FolderLock(folder: stored.folder) else {
            showError("\"\(stored.metadata.title)\" is in use.")
            return false
        }
        lock.release()
        do {
            try FileManager.default.trashItem(at: stored.folder, resultingItemURL: nil)
            Log.store.notice("Moved \(stored.folder.lastPathComponent, privacy: .public) to the Trash")
            refreshRecent()
            return true
        } catch {
            showError("Could not move \"\(stored.metadata.title)\" to the Trash: \(error.localizedDescription)")
            return false
        }
    }

    /// "Clear…" in Recent recordings: every recording folder that is not in use goes to the Trash.
    func clearAllRecordings() {
        confirmingClearAll = false
        let busy = Set(recent.filter { isBusy($0) }.map(\.id))
            .union(queuedTranscriptions)
            .union(savingIDs)
            .union([transcribingID, session?.metadata.id].compactMap { $0 })
        let result = RecordingCleaner.clearAll(store: store, isBusy: { busy.contains($0) })
        refreshRecent()
        if result.failed > 0 {
            showError(result.message)
        } else {
            showInfo(result.message, autoHide: true)
        }
    }

    // MARK: - Claude

    func refreshClaudeStatus() {
        guard !isDemo else { return }
        Task {
            let status = await Task.detached(priority: .utility) { ClaudeConnection.status() }.value
            claudeStatus = status
        }
    }

    /// Registers the MeetScribe connector with the Claude desktop app and Claude Code.
    func connectClaude() {
        guard !isConnectingClaude, !isDemo else { return }
        isConnectingClaude = true
        Task {
            let (result, after) = await Task.detached(priority: .userInitiated) { () -> (ClaudeConnection.ConnectResult, ClaudeStatus) in
                let before = ClaudeConnection.status()
                let result = ClaudeConnection.connect()
                // A registration that already pointed at this app needs no reload.
                ClaudeConnection.noteConnected(
                    desktop: result.desktop && before.desktop != .connected,
                    code: result.code && before.code != .connected
                )
                return (result, ClaudeConnection.status())
            }.value
            isConnectingClaude = false
            claudeStatus = after
            let message = ClaudeRequests.connectedMessage(
                desktop: result.desktop,
                code: result.code,
                desktopNeedsRestart: after.desktopNeedsRestart,
                codeNeedsNewSession: after.codeNeedsNewSession
            )
            if result.problems.isEmpty {
                showInfo(message)
            } else if result.desktop || result.code {
                showError(message + " Not everything worked: " + result.problems.joined(separator: " "))
            } else {
                showError("Could not connect to Claude. " + result.problems.joined(separator: " "))
            }
            refreshClaudeStatus()
        }
    }

    /// Shows `text` under the row of `id` for a while.
    func showRowNotice(_ id: UUID, _ text: String, action: RowNotice.Action? = nil, seconds: Double = 20) {
        rowNoticeToken += 1
        let token = rowNoticeToken
        rowNotice = RowNotice(id: id, text: text, action: action, token: token)
        guard !isDemo else { return }
        Log.app.notice("Row notice: \(text, privacy: .public)")
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if rowNotice?.token == token { rowNotice = nil }
        }
    }

    /// "Send to Claude" (the sparkles button): lets the connector show this meeting to
    /// Claude, puts a request for the minutes on the clipboard and, when the Claude
    /// app has loaded MeetScribe, opens a new chat with the request typed in. The row
    /// always says what happened and what is missing.
    func sendToClaude(_ stored: StoredSession) {
        if !hasTranscript(stored) && !transcriptionAvailable {
            showRowNotice(stored.id, "Transcripts need macOS 26 or later, so Claude can't prepare minutes for this recording on this Mac.")
            return
        }
        guard sendingToClaude.insert(stored.id).inserted else { return }
        Task {
            // Decide on fresh status (Claude may have been restarted since the last
            // check), worked out off the main thread.
            let status = await Task.detached(priority: .userInitiated) { ClaudeConnection.status() }.value
            sendingToClaude.remove(stored.id)
            claudeStatus = status
            send(stored, outcome: status.sendOutcome(hasTranscript: hasTranscript(stored)))
        }
    }

    private func send(_ stored: StoredSession, outcome: ClaudeSendOutcome) {
        guard outcome != .needsTranscript else {
            let working = transcriptState(for: stored).isWorking
            showRowNotice(
                stored.id,
                working ? "The transcript is being made; press the sparkles again when it is ready." : ClaudeRequests.sendNotice(outcome),
                action: working || !isSaved(stored) ? nil : .transcribe
            )
            return
        }
        let shared: SessionMetadata
        do {
            shared = try store.update(folder: stored.folder) {
                $0.sharedWithClaude = true
                $0.sharedAt = Date()
            }
        } catch {
            showError("Could not share \"\(stored.metadata.title)\": \(error.localizedDescription)")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ClaudeRequests.minutesRequest(for: shared), forType: .string)
        refreshRecent()

        switch outcome {
        case .openDesktopChat:
            ClaudeConnection.openNewChat(request: ClaudeRequests.minutesRequest(for: shared))
            showRowNotice(stored.id, ClaudeRequests.sendNotice(outcome), seconds: 25)
        case .notConnected:
            showRowNotice(stored.id, ClaudeRequests.sendNotice(outcome), action: .connectClaude, seconds: 30)
        default:
            showRowNotice(stored.id, ClaudeRequests.sendNotice(outcome), seconds: 30)
        }
    }

    func stopSharing(_ stored: StoredSession) {
        do {
            try store.update(folder: stored.folder) {
                $0.sharedWithClaude = false
                $0.sharedAt = nil
            }
        } catch {
            showError("Could not update \"\(stored.metadata.title)\": \(error.localizedDescription)")
        }
        refreshRecent()
    }

    /// Stops sharing every meeting with Claude (Settings > Claude).
    func stopSharingAll() {
        var count = 0
        for stored in store.allSessions() where stored.metadata.isSharedWithClaude {
            let done = try? store.update(folder: stored.folder) {
                $0.sharedWithClaude = false
                $0.sharedAt = nil
            }
            if done != nil { count += 1 }
        }
        refreshRecent()
        showInfo(count == 0 ? "No meetings were shared with Claude." : "Stopped sharing \(count) meeting\(count == 1 ? "" : "s") with Claude.", autoHide: true)
    }

    /// Copies the Claude Code registration command (when the claude command was not found).
    func copyManualCodeCommand() {
        guard let tool = ClaudeConnection.toolPath else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ClaudeRequests.manualCodeCommand(toolPath: tool), forType: .string)
        showInfo("Copied. Paste it into Terminal and press Return, then start a new Claude Code session.", autoHide: true)
    }
}
