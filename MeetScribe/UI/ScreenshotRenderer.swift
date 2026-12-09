import AppKit
import SwiftUI

/// Renders the panel in each of its states to PNG files, for the tutorial, the
/// training videos and visual checks:
///
///     MeetScribe.app/Contents/MacOS/MeetScribe --render-screenshots <folder>
///
/// Everything is staged from demo recordings in a temporary folder and a separate
/// defaults domain: it never reads or changes the real recordings, permissions,
/// Claude settings or the network, and quits when done.
@MainActor
enum ScreenshotRenderer {
    static let argument = "--render-screenshots"

    static func outputFolderFromArguments() -> URL? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: argument), index + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    }

    // MARK: - Run

    static func run(to output: URL) {
        // Controls draw in their active colours only in the active app (the real panel
        // is active while open). The windows stay far off screen.
        NSApp.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps: true)
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("MeetScribe-screens-\(UUID().uuidString)", isDirectory: true)
        let suite = "com.lifetrenz.meetscribe.screenshots"
        defer {
            try? fm.removeItem(at: work)
            UserDefaults().removePersistentDomain(forName: suite)
        }
        do {
            try fm.createDirectory(at: output, withIntermediateDirectories: true)
            let demo = try DemoLibrary(root: work.appendingPathComponent("Recordings", isDirectory: true))
            let duringCall = try DemoLibrary(root: work.appendingPathComponent("DuringCall", isDirectory: true), recordingNow: true)
            let empty = RecordingStore(root: work.appendingPathComponent("Empty", isDirectory: true))
            var rendered: [String] = []

            func model(_ store: RecordingStore? = nil) -> AppModel {
                UserDefaults().removePersistentDomain(forName: suite)
                let model = AppModel(store: store ?? demo.store, defaults: UserDefaults(suiteName: suite)!, isDemo: true)
                model.myName = "Midhun"
                model.transcriptLanguage = "en_IN"
                model.hintWords = "Lifetrenz, LIS, Vandha"
                model.captureSource = .allSystemAudio
                model.recordMicrophone = true
                model.micPermission = .granted
                model.systemAudioPermission = .granted
                model.launchAtLogin = true
                model.languageOptions = [
                    LanguageOption(id: "en_IN", name: "English (India)", installed: true),
                    LanguageOption(id: "en_US", name: "English (United States)", installed: true),
                    LanguageOption(id: "en_GB", name: "English (United Kingdom)", installed: false),
                    LanguageOption(id: "mul_IN", name: "Mixed Indian languages", installed: false),
                    LanguageOption(id: "ml_IN", name: "Malayalam (India)", installed: false),
                    LanguageOption(id: "hi_IN", name: "Hindi (India)", installed: false),
                ]
                model.claudeStatus = demo.claudeInUse
                model.refreshRecent()
                return model
            }

            func shot(_ name: String, _ model: AppModel, keepBottom: CGFloat? = nil) {
                do {
                    try write(PanelFrame { MenuContentView() }.environment(model), name: name, to: output, keepBottom: keepBottom)
                    rendered.append(name)
                } catch {
                    Log.app.error("Screenshot \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                }
            }

            // 1. First launch: nothing recorded, permissions not asked yet.
            do {
                let m = model(empty)
                m.micPermission = .notDetermined
                m.systemAudioPermission = .notDetermined
                m.claudeStatus = ClaudeStatus(desktop: .notConnected, code: .notConnected)
                shot("01-first-launch", m)
            }
            // 2. Ready to record, with a title and the other participant typed in.
            do {
                let m = model()
                m.draftTitle = "Lab release sync"
                m.participantsDraft = "Vandha"
                shot("02-ready-to-record", m)
            }
            // 3. Recording.
            do {
                let m = model(duringCall.store)
                m.demoCurrentID = duringCall.current
                m.phase = .recording
                m.currentTitle = "Lab release sync"
                m.elapsedSeconds = 754
                m.systemLevel = 0.58
                m.micLevel = 0.34
                m.micActive = true
                shot("03-recording", m)
            }
            // 4. Recording, meeting audio silent: Reconnect offered.
            do {
                let m = model(duringCall.store)
                m.demoCurrentID = duringCall.current
                m.phase = .recording
                m.currentTitle = "Lab release sync"
                m.elapsedSeconds = 95
                m.systemLevel = 0
                m.micLevel = 0.3
                m.micActive = true
                m.systemAudioHint = "Meeting audio is silent so far. If people are talking, press Reconnect."
                shot("04-recording-silent-meeting-audio", m)
            }
            // 5. Saving one recording while another is transcribed and a third waits.
            do {
                let m = model()
                m.savingIDs = [demo.newest]
                m.transcribingID = demo.vendor
                m.transcriptionProgress = [demo.vendor: .transcribing(0.45)]
                m.queuedTranscriptions = [demo.demoCall]
                shot("05-saving-and-transcribing", m)
            }
            // 6. First use of a language: the speech model downloads once.
            do {
                let m = model()
                m.transcribingID = demo.vendor
                m.transcriptionProgress = [demo.vendor: .downloading(0.3)]
                shot("06-downloading-speech-model", m)
            }
            // 7-10. Send to Claude in its different situations.
            for (name, outcome) in [
                ("07-claude-chat-opened", ClaudeSendOutcome.openDesktopChat),
                ("08-claude-not-connected", .notConnected),
                ("09-claude-restart-needed", .needsReload(desktop: true, code: false)),
                ("10-claude-code-paste", .pasteIntoCode),
            ] {
                let m = model()
                m.showRowNotice(demo.labSync, ClaudeRequests.sendNotice(outcome), action: outcome == .notConnected ? .connectClaude : nil)
                shot(name, m)
            }
            // 10b. The sparkles on a recording without a transcript.
            do {
                let m = model()
                m.showRowNotice(demo.oneToOne, ClaudeRequests.sendNotice(.needsTranscript), action: .transcribe)
                shot("10b-claude-needs-transcript", m)
            }
            // 11. Participant names.
            do {
                let m = model()
                m.editingNamesID = demo.oneToOne
                m.namesDraft = "Arun"
                shot("11-participant-names", m)
            }
            // 12. Move one recording to the Trash.
            do {
                let m = model()
                m.confirmingTrashID = demo.standup
                shot("12-move-to-trash", m)
            }
            // 13. Clear all.
            do {
                let m = model()
                m.confirmingClearAll = true
                shot("13-clear-all", m)
            }
            // 14. All recordings, searched.
            do {
                let m = model()
                m.showingAllRecordings = true
                m.recordingSearch = "sync"
                shot("14-all-recordings-search", m)
            }
            // 15. Settings with Claude connected and in use.
            do {
                let m = model()
                m.settingsExpanded = true
                shot("15-settings", m, keepBottom: settingsCrop)
            }
            // 16. Settings: Claude not connected yet.
            do {
                let m = model()
                m.settingsExpanded = true
                m.claudeStatus = ClaudeStatus(desktop: .notConnected, code: .notConnected)
                shot("16-settings-claude-not-connected", m, keepBottom: settingsCrop)
            }
            // 17. Settings: connected, the Claude app must be restarted once.
            do {
                let m = model()
                m.settingsExpanded = true
                m.claudeStatus = demo.claudeWaitingForRestart
                m.showInfo(ClaudeRequests.connectedMessage(desktop: true, code: true, desktopNeedsRestart: true, codeNeedsNewSession: true))
                shot("17-settings-claude-restart", m, keepBottom: settingsCrop)
            }
            // 18. A failed re-run keeps the previous transcript.
            do {
                let m = model(demo.storeWithFailedRerun())
                m.showError("Could not transcribe \"Vendor call: printer drivers\": Hindi (India) is not supported for transcription on this Mac. The previous transcript was kept.", recording: demo.vendor)
                shot("18-transcription-failed-previous-kept", m)
            }
            // 22. Recording paused.
            do {
                let m = model(duringCall.store)
                m.demoCurrentID = duringCall.current
                m.phase = .recording
                m.isPaused = true
                m.currentTitle = "Lab release sync"
                m.elapsedSeconds = 1_312
                m.micActive = true
                shot("22-recording-paused", m)
            }
            // 19-21 are illustrations with their own light colours (menu bar, TextEdit),
            // the same in both appearances: rendered for the light set only.
            if !dark {
            // 19. The menu bar icon in its states.
            do {
                try write(MenuBarStrip(), name: "19-menu-bar-icons", to: output)
                rendered.append("19-menu-bar-icons")
            } catch {
                Log.app.error("Menu bar strip failed: \(error.localizedDescription, privacy: .public)")
            }
            // 20. A transcript and the minutes, as they look in TextEdit.
            for (name, title, text) in [
                ("20-transcript", "transcript.md", DemoLibrary.transcriptMarkdown(demo.labSyncMetadata)),
                ("21-minutes", "MOM - Lab release sync.md", DemoLibrary.minutes),
            ] {
                do {
                    try write(DocumentCard(title: title, text: text), name: name, to: output)
                    rendered.append(name)
                } catch {
                    Log.app.error("Document \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            }
            let list = rendered.joined(separator: "\n") + "\n"
            try? Data(list.utf8).write(to: output.appendingPathComponent("rendered.txt"))
        } catch {
            Log.app.error("Screenshots failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Height limit for the panel's scrolling middle: whole sections by default;
    /// MEETSCRIBE_PANEL_LIMIT=<points> renders as on a small screen.
    private static var panelLimit: CGFloat {
        ProcessInfo.processInfo.environment["MEETSCRIBE_PANEL_LIMIT"].flatMap(Double.init).map { CGFloat($0) } ?? 4_000
    }

    /// Lays `view` out at its natural size in an off-screen window and writes it as a
    /// PNG at the screen's resolution (2x on Retina).
    /// MEETSCRIBE_RENDER_APPEARANCE=dark renders the dark menu (as with Dark Mode on).
    private static var dark: Bool {
        ProcessInfo.processInfo.environment["MEETSCRIBE_RENDER_APPEARANCE"] == "dark"
    }

    /// Settings shots show the bottom of the panel (the Settings card and the footer), so
    /// they can be shown at full size in the guide.
    private static let settingsCrop: CGFloat = 520

    private static func write<V: View>(_ view: V, name: String, to folder: URL, keepBottom: CGFloat? = nil) throws {
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.controlActiveState, .key)
            .environment(\.panelMaxHeight, panelLimit))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = ActiveLookingWindow(
            contentRect: NSRect(x: -30_000, y: -30_000, width: 500, height: 900),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        var size = host.fittingSize
        size.width = ceil(size.width)
        size.height = ceil(size.height)
        window.setContentSize(size)
        host.frame = NSRect(origin: .zero, size: size)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)  // no focus ring or selected text
        // Let SwiftUI and AppKit finish laying out and drawing.
        for _ in 0..<4 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)
        var output = rep
        if let keepBottom, let image = rep.cgImage {
            let scale = CGFloat(rep.pixelsHigh) / host.bounds.height
            let keep = min(CGFloat(image.height), (keepBottom * scale).rounded())
            if let cropped = image.cropping(to: CGRect(x: 0, y: CGFloat(image.height) - keep, width: CGFloat(image.width), height: keep)) {
                output = NSBitmapImageRep(cgImage: cropped)
            }
        }
        guard let png = output.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
    }
}

// MARK: - Frames

/// Draws controls as in the real panel, which is the key window while it is open
/// (inactive windows draw switches, checkboxes and prominent buttons in grey).
private final class ActiveLookingWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

/// The panel as it hangs from the menu bar: a rounded window on a backdrop.
private struct PanelFrame<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .background(colorScheme == .dark ? Color(white: 0.17) : Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.14), lineWidth: 1)
            )
            .padding(16)
            .background(colorScheme == .dark ? Color(white: 0.08) : Color(red: 0.93, green: 0.94, blue: 0.96))
    }
}

/// An illustration of the right end of the menu bar with MeetScribe's icon in its
/// three states (not a capture of the real menu bar).
private struct MenuBarStrip: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row(label: "Ready", icon: Image(systemName: Symbols.idle), detail: nil, color: .primary)
            row(label: "Recording", icon: Image(systemName: Symbols.recording), detail: "12:34", color: .primary)
            row(label: "Paused", icon: Image(systemName: Symbols.paused), detail: "21:52", color: .primary)
            row(label: "Saving", icon: Image(systemName: Symbols.saving), detail: nil, color: .primary)
        }
        .padding(16)
        .background(Color(red: 0.93, green: 0.94, blue: 0.96))
    }

    private func row(label: String, icon: Image, detail: String?, color: Color) -> some View {
        HStack(spacing: 14) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
            HStack(spacing: 16) {
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                HStack(spacing: 4) {
                    icon
                    if let detail {
                        Text(detail).monospacedDigit()
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.1)))
                Image(systemName: "magnifyingglass")
                Text("Thu 3 Dec  10:30")
            }
            .font(.system(size: 13))
            .foregroundStyle(color)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(Color.white.opacity(0.85))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// A text document as TextEdit shows a Markdown file (plain text).
private struct DocumentCard: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Circle().fill(Color(red: 1, green: 0.37, blue: 0.34)).frame(width: 11, height: 11)
                Circle().fill(Color(red: 1, green: 0.74, blue: 0.18)).frame(width: 11, height: 11)
                Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25)).frame(width: 11, height: 11)
                Spacer()
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Color.clear.frame(width: 45, height: 1)
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Color(white: 0.94))
            Divider()
            Text(text)
                .font(.system(size: 12, design: .monospaced))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 620, alignment: .leading)
                .padding(16)
                .background(Color.white)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.black.opacity(0.15)))
        .padding(16)
        .background(Color(red: 0.93, green: 0.94, blue: 0.96))
    }
}

// MARK: - Demo recordings

/// Made-up recordings for the screenshots (no real meeting or patient data).
@MainActor
private struct DemoLibrary {
    let store: RecordingStore
    /// The recording in progress (only with `recordingNow`).
    let current: UUID?
    let newest: UUID
    let labSync: UUID
    let vendor: UUID
    let demoCall: UUID
    let oneToOne: UUID
    let standup: UUID
    let labSyncMetadata: SessionMetadata

    let claudeInUse: ClaudeStatus
    let claudeWaitingForRestart: ClaudeStatus

    /// `recordingNow`: the library while "Lab release sync" is being recorded (before
    /// it was saved, transcribed and sent to Claude).
    init(root: URL, recordingNow: Bool = false) throws {
        store = RecordingStore(root: root)
        try store.ensureRoot()
        let now = Date()
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }

        var ids: [String: UUID] = [:]
        var lab: SessionMetadata?
        var specs: [(String, Double, Double, [String], Spec)] = [
            ("Sprint planning", 0.4, 22, [], .plain),
            ("Lab release sync", 2, 32, ["Vandha"], .transcribed(shared: true, mom: true)),
            ("Vendor call: printer drivers", 5, 45, [], .transcribed(shared: false, mom: false)),
            ("Phlebotomy module demo", 26, 28, [], .plain),
            ("1:1 with Arun", 30, 21, [], .plain),
            ("Weekly QA standup", 50, 18, [], .transcribed(shared: false, mom: false)),
            ("Integration sync", 74, 25, [], .transcribed(shared: true, mom: true)),
            ("LIS interface review", 98, 40, ["Priya"], .transcribed(shared: false, mom: false)),
            ("Weekly QA standup", 122, 15, [], .transcribed(shared: false, mom: false)),
            ("Customer onboarding sync", 170, 35, [], .transcribed(shared: false, mom: false)),
            ("Release retro", 220, 30, [], .failedSave),
        ]
        if recordingNow {
            specs.removeAll { $0.0 == "Lab release sync" || $0.0 == "Sprint planning" }
            specs.insert(("Lab release sync", 754.0 / 3600, 0, ["Vandha"], .recording), at: 0)
        }
        for (title, hoursAgo, minutes, participants, spec) in specs {
            let metadata = try Self.make(store: store, title: title, startedAt: ago(hoursAgo), minutes: minutes, participants: participants, spec: spec)
            ids[title] = ids[title] ?? metadata.id
            if title == "Lab release sync" { lab = metadata }
        }
        current = recordingNow ? ids["Lab release sync"] : nil
        newest = ids["Sprint planning"] ?? UUID()
        labSync = ids["Lab release sync"] ?? UUID()
        vendor = ids["Vendor call: printer drivers"] ?? UUID()
        demoCall = ids["Phlebotomy module demo"] ?? UUID()
        oneToOne = ids["1:1 with Arun"] ?? UUID()
        standup = ids["Weekly QA standup"] ?? UUID()
        labSyncMetadata = lab ?? SessionMetadata(title: "Lab release sync", startedAt: now, captureSource: "", microphoneEnabled: true, tracks: [], appVersion: "")

        let connected = now.addingTimeInterval(-86_400)
        claudeInUse = ClaudeStatus(
            desktop: .connected, code: .connected,
            desktopLastSeen: now.addingTimeInterval(-1_800), codeLastSeen: now.addingTimeInterval(-3_600),
            desktopConnectedAt: connected, codeConnectedAt: connected
        )
        claudeWaitingForRestart = ClaudeStatus(
            desktop: .connected, code: .connected,
            desktopLastSeen: nil, codeLastSeen: nil,
            desktopConnectedAt: now, codeConnectedAt: now
        )
    }

    enum Spec: Equatable {
        case plain
        case recording
        case failedSave
        case transcribed(shared: Bool, mom: Bool)
    }

    private static func make(store: RecordingStore, title: String, startedAt: Date, minutes: Double, participants: [String], spec: Spec) throws -> SessionMetadata {
        let folder = try store.makeSessionFolder(title: title, startedAt: startedAt)
        var metadata = SessionMetadata(
            title: title, startedAt: startedAt, captureSource: "All Mac audio", microphoneEnabled: true,
            tracks: [TrackMetadata(kind: .system), TrackMetadata(kind: .mic)], appVersion: AppModel.appVersion,
            participants: participants.isEmpty ? nil : participants
        )
        metadata.duration = minutes * 60
        metadata.endedAt = startedAt.addingTimeInterval(minutes * 60)
        metadata.mixedFile = "meeting.m4a"
        switch spec {
        case .recording:
            metadata.status = .recording
            metadata.mixedFile = nil
            metadata.duration = nil
            metadata.endedAt = nil
        case .failedSave:
            metadata.status = .failed
        default:
            metadata.status = .ready
        }
        for name in ["meeting.m4a", "system.m4a", "mic.m4a"] where spec != .recording {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        if case .transcribed(let shared, let mom) = spec {
            metadata.transcript = TranscriptInfo(status: .ready, language: "en_IN", engine: "Apple Speech",
                                                 markdownFile: TranscriptFiles.markdown, jsonFile: TranscriptFiles.json,
                                                 updatedAt: metadata.endedAt, turns: 6, words: 180)
            try Data(transcriptMarkdown(metadata).utf8).write(to: folder.appendingPathComponent(TranscriptFiles.markdown))
            try Data("{}".utf8).write(to: folder.appendingPathComponent(TranscriptFiles.json))
            if shared {
                metadata.sharedWithClaude = true
                metadata.sharedAt = metadata.endedAt
            }
            if mom {
                let documents = folder.appendingPathComponent(RecordingStore.documentsFolderName, isDirectory: true)
                try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
                try Data(Self.minutes.utf8).write(to: documents.appendingPathComponent("MOM - Lab release sync.md"))
            }
        }
        try store.save(metadata, in: folder)
        return metadata
    }

    /// The same library, but the vendor call's latest re-run failed (previous transcript kept).
    func storeWithFailedRerun() -> RecordingStore {
        if let vendorSession = store.allSessions().first(where: { $0.id == vendor }) {
            _ = try? store.update(folder: vendorSession.folder) {
                $0.transcript?.status = .failed
                $0.transcript?.requestedLanguage = "hi_IN"
                $0.transcript?.error = "Hindi (India) is not supported for transcription on this Mac."
            }
        }
        return store
    }

    static func transcriptMarkdown(_ metadata: SessionMetadata) -> String {
        let turns: [(Double, String, String)] = [
            (5, "Midhun", "Good morning, Vandha. Shall we go through the lab release first?"),
            (12, "Vandha", "Morning! Yes. QA finished the phlebotomy module yesterday. Two issues are still open on the barcode labels."),
            (31, "Midhun", "Which printer are they seeing it on?"),
            (36, "Vandha", "Only the Zebra printers in the sample collection room. The label is cut off at the bottom."),
            (52, "Midhun", "Okay. I'll ask the vendor for the updated driver today. Can we still release on Friday?"),
            (61, "Vandha", "If the driver comes by Wednesday, yes. Otherwise we move it to Monday."),
        ]
        let document = TranscriptDocument(
            meetingID: metadata.id, title: metadata.title, startedAt: metadata.startedAt, duration: metadata.duration,
            language: "en_IN", engine: "Apple Speech", myName: "Midhun", othersName: "Vandha", participants: ["Vandha"],
            turns: turns.map { TranscriptTurn(role: $0.1 == "Midhun" ? .me : .others, speaker: $0.1, start: $0.0, end: $0.0 + 6, text: $0.2) },
            segments: [], removedEchoLines: 2, correctedNames: 1, createdAt: metadata.endedAt ?? metadata.startedAt
        )
        return TranscriptFormatter.markdown(document)
    }

    static let minutes = """
    # Minutes of Meeting: Lab release sync

    **Date:** 3 Dec 2026, 08:30 · **Duration:** 32 min
    **Attendees:** Midhun, Vandha

    ## Discussion
    - QA finished the phlebotomy module. Two issues remain on barcode labels.
    - Labels are cut off on the Zebra printers in the sample collection room.

    ## Decisions
    - Release stays on Friday if the updated printer driver arrives by Wednesday;
      otherwise it moves to Monday.

    ## Action items
    | Action                               | Owner   | Due       |
    |--------------------------------------|---------|-----------|
    | Ask the vendor for the updated driver | Midhun  | Today     |
    | Retest labels with the new driver     | Vandha  | Wednesday |

    ## Open questions
    - [unclear] Whether the label size setting also needs a change.
    """
}
