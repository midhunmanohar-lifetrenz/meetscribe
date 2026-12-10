import SwiftUI

/// Tallest the scrolling middle of the panel may be (nil: fit the screen). The
/// screenshot renderer lifts it to show whole sections.
private struct PanelMaxHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var panelMaxHeight: CGFloat? {
        get { self[PanelMaxHeightKey.self] }
        set { self[PanelMaxHeightKey.self] = newValue }
    }
}

/// Height of the panel's scrolling content, reported by the content itself.
private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A rounded group in the panel, readable on the light and the dark (glass) menu.
private struct Card<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
            )
    }
}

/// The panel that opens from the menu bar icon. The header, messages and footer stay
/// put; the middle scrolls when it would not fit on the screen (for example with
/// Settings open on a 13-inch Mac).
struct MenuContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.panelMaxHeight) private var panelMaxHeight
    /// Natural height of the scrolling middle, measured from its content.
    @State private var contentHeight: CGFloat = 520

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if let error = model.errorMessage {
                MessageBanner(text: error, isError: true) { model.dismissMessages() }
            } else if let info = model.infoMessage {
                MessageBanner(text: info, isError: false) { model.dismissMessages() }
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 10) {
                        Card {
                            switch model.phase {
                            case .idle, .starting:
                                StartSection()
                            case .recording, .stopping:
                                RecordingSection()
                            }
                        }

                        if needsPermissionRows {
                            Card { PermissionSection() }
                        }

                        Card { RecentSection() }
                        Card { SettingsSection() }.id(Self.settingsID)
                    }
                    .padding(.vertical, 1)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: ContentHeightKey.self, value: geometry.size.height)
                    })
                }
                .scrollIndicators(.automatic)
                // An explicit height: the menu bar panel does not size a scroll view by its
                // content, so without it the middle collapsed to a sliver. Taller content
                // than the screen allows scrolls.
                .frame(height: min(max(contentHeight, 80), middleMaxHeight))
                .onPreferenceChange(ContentHeightKey.self) { height in
                    MainActor.assumeIsolated { contentHeight = height }
                }
                // Keep a row's notice, editor or confirmation in view when it opens.
                .onChange(of: model.rowNotice?.id) { _, id in scroll(proxy, to: id) }
                .onChange(of: model.editingNamesID) { _, id in scroll(proxy, to: id) }
                .onChange(of: model.confirmingTrashID) { _, id in scroll(proxy, to: id) }
                // Opening Settings at the bottom of a full panel: bring it into view.
                .onChange(of: model.settingsExpanded) { _, open in
                    guard open else { return }
                    DispatchQueue.main.async {
                        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(Self.settingsID, anchor: .bottom) }
                    }
                }
            }

            footer
        }
        .padding(14)
        .frame(width: 400)
        .onAppear {
            model.refreshPermissions()
            model.refreshRecent()
            model.refreshClaudeStatus()
        }
    }

    /// Room for the scrolling middle: the visible screen height minus the header,
    /// a message, the footer and the margins.
    private var middleMaxHeight: CGFloat {
        if let panelMaxHeight { return panelMaxHeight }
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return max(320, screen - 215)
    }

    private static let settingsID = "settings"

    private func scroll(_ proxy: ScrollViewProxy, to id: UUID?) {
        guard let id else { return }
        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) }
    }

    private var needsPermissionRows: Bool {
        (model.recordMicrophone && model.micPermission != .granted)
            || model.systemAudioPermission == .denied
            || model.systemAudioPermission == .notDetermined
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: Symbols.appIcon)
                .font(.system(size: 26))
                .foregroundStyle(model.phase == .recording ? (model.isPaused ? Color.orange : Color.red) : Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("MeetScribe")
                    .font(.headline)
                Text(statusLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.phase == .recording {
                Text(model.elapsedText)
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(model.isPaused ? Color.secondary : Color.red)
                    .help(model.isPaused ? "Recorded so far (the clock is stopped while paused)" : "Recorded so far")
            }
            Button {
                HelpWindow.show()
            } label: {
                Image(systemName: Symbols.help)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Help: how to record, transcripts, minutes with Claude, and short videos")
        }
    }

    private var statusLine: String {
        switch model.phase {
        case .idle:
            model.isSaving ? "Saving recording…"
                : model.transcriptionProgress.values.contains(where: { if case .downloading = $0 { true } else { false } })
                    ? "Downloading the speech model…"
                : !model.transcriptionProgress.isEmpty ? "Transcribing…"
                : "Ready to record"
        case .starting: "Starting…"
        case .recording: model.isPaused ? "Paused" : "Recording"
        case .stopping: "Stopping…"
        }
    }

    private var footer: some View {
        HStack {
            Toggle("Launch at login", isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.checkbox)
            .font(.callout)
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
                .controlSize(.small)
        }
    }
}

// MARK: - Start

private struct StartSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            Text("New recording")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("Meeting title (optional)", text: $model.draftTitle)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.startRecording() }
                .disabled(model.phase != .idle)

            TextField("With (optional), e.g. Vandha", text: $model.participantsDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.startRecording() }
                .disabled(model.phase != .idle)
                .help("The other participants. In a 1-to-1 call their name replaces \"Others\" in the transcript; names also help spelling.")

            if model.transcriptionAvailable {
                TranscriptLanguagePicker(title: "Spoken language")
                    .disabled(model.phase != .idle)
                    .help("The language of this meeting, for its transcript. For meetings that mix English with Malayalam, Hindi, Tamil and other Indian languages, choose \"Mixed Indian languages\". Stays selected for the next meetings (also in Settings).")
            }

            Button {
                model.startRecording()
            } label: {
                HStack {
                    if model.phase == .starting {
                        ProgressView().controlSize(.small)
                        Text("Starting…")
                    } else {
                        Image(systemName: Symbols.startButton)
                        Text("Start Recording")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            .disabled(model.phase != .idle)

            Picker("Capture", selection: $model.captureSource) {
                ForEach(CaptureSource.allCases) { source in
                    Text(source.label).tag(source)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help(model.captureSource.help)

            Text(model.captureSource.help)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("Also record my microphone", isOn: $model.recordMicrophone)
                .toggleStyle(.checkbox)
        }
    }
}

/// The default transcript language, shown on the Start card and in Settings. Languages
/// whose speech model is not on this Mac yet download once, on first use.
private struct TranscriptLanguagePicker: View {
    @Environment(AppModel.self) private var model
    let title: String

    var body: some View {
        @Bindable var model = model
        Picker(title, selection: $model.transcriptLanguage) {
            if !model.languageOptions.contains(where: { $0.id == model.transcriptLanguage }) {
                Text(TranscriptFormatter.languageName(model.transcriptLanguage)).tag(model.transcriptLanguage)
            }
            ForEach(model.languageOptions) { option in
                Text(option.installed ? option.name : "\(option.name) (downloads once)").tag(option.id)
            }
        }
        .font(.callout)
    }
}

// MARK: - Recording

private struct RecordingSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.currentTitle)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)

            if model.isPaused {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: Symbols.paused)
                        .font(.title3)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Paused")
                            .font(.callout.weight(.semibold))
                        Text("Nothing is recorded until you resume. The paused part is left out of the recording and the transcript.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    LevelMeterRow(title: "Meeting audio", systemImage: Symbols.meetingAudio, level: model.systemLevel)
                    // Always available: a flat meter while people are clearly talking is
                    // reason enough to reconnect, without waiting for the warning.
                    Button {
                        model.reconnectSystemAudio()
                    } label: {
                        Image(systemName: Symbols.retry)
                            .font(.callout)
                    }
                    .buttonStyle(.borderless)
                    .help("Reconnect the meeting audio")
                }
                if model.micActive {
                    LevelMeterRow(title: "Microphone", systemImage: Symbols.microphone, level: model.micLevel)
                }
            }

            if let hint = model.systemAudioHint {
                HintRow(text: hint) {
                    HStack {
                        Button("Reconnect") { model.reconnectSystemAudio() }
                        if model.systemAudioPermission != .granted {
                            Button("Open Privacy Settings") { Permissions.openSystemAudioSettings() }
                        }
                    }
                    .controlSize(.small)
                }
            }
            if let hint = model.micHint {
                HintRow(text: hint) {
                    if model.micHintIsPermission {
                        Button("Open Privacy Settings") { Permissions.openMicrophoneSettings() }
                            .controlSize(.small)
                    }
                }
            }

            HStack(spacing: 8) {
                if model.isPaused {
                    Button {
                        model.resumeRecording()
                    } label: {
                        Label("Resume", systemImage: Symbols.resumeButton)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .help("Continue recording")
                } else {
                    Button {
                        model.pauseRecording()
                    } label: {
                        Label("Pause", systemImage: Symbols.pauseButton)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .help("Pause: nothing is recorded until you resume")
                }
                Button {
                    model.stopRecording()
                } label: {
                    Label("Stop & Save", systemImage: Symbols.stopButton)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            .disabled(model.phase != .recording)
        }
    }
}

private struct HintRow<Actions: View>: View {
    let text: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: Symbols.warning)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                actions()
            }
        }
    }
}

private struct LevelMeterRow: View {
    let title: String
    let systemImage: String
    let level: Float

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .frame(width: 16)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.callout)
                .frame(width: 104, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.18))
                    Capsule()
                        .fill(color)
                        .frame(width: max(0, proxy.size.width * CGFloat(level)))
                        .animation(.linear(duration: 0.1), value: level)
                }
            }
            .frame(height: 7)
        }
    }

    private var color: Color {
        level > 0.92 ? .red : level > 0.75 ? .orange : .green
    }
}

// MARK: - Permissions

private struct PermissionSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Permissions")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            PermissionRow(
                title: "System audio",
                detail: "Hear the other people in the meeting",
                status: model.systemAudioPermission,
                action: { model.requestSystemAudioAccess() }
            )
            if model.recordMicrophone {
                PermissionRow(
                    title: "Microphone",
                    detail: "Record your own voice",
                    status: model.micPermission,
                    action: { model.requestMicrophoneAccess() }
                )
            }
            if model.systemAudioPermission == .denied || model.micPermission == .denied {
                Text("After switching a permission on in System Settings, quit and reopen MeetScribe.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let status: PermissionStatus
    let action: () -> Void

    var body: some View {
        HStack {
            Image(systemName: status == .granted ? Symbols.granted : Symbols.notGranted)
                .foregroundStyle(status == .granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.callout.weight(.medium))
                Text(status == .granted ? "Allowed" : detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if status != .granted {
                Button(status == .notDetermined ? "Allow…" : "Open Settings", action: action)
                    .controlSize(.small)
            }
        }
    }
}

// MARK: - Recent recordings

private struct RecentSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(model.showingAllRecordings ? "All recordings" : "Recent recordings")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    model.openRecordingsFolder()
                } label: {
                    Label("Open Folder", systemImage: Symbols.folder)
                        .font(.callout)
                }
                .buttonStyle(.borderless)
                Button {
                    model.confirmingClearAll = true
                } label: {
                    Label("Clear…", systemImage: Symbols.trash)
                        .font(.callout)
                }
                .buttonStyle(.borderless)
                .disabled(model.clearableCount == 0)
                .help("Move all recordings to the Trash")
            }

            if model.confirmingClearAll {
                ConfirmRow(
                    text: "Move all \(model.clearableCount) recording\(model.clearableCount == 1 ? "" : "s") to the Trash?"
                        + (model.clearableCount > model.allRecordings.count ? " (\(model.clearableCount - model.allRecordings.count) of them can't be read.)" : "")
                        + " Recordings in use are kept; Finder can still put them back from the Trash.",
                    action: "Move to Trash",
                    confirm: { model.clearAllRecordings() },
                    cancel: { model.confirmingClearAll = false }
                )
            }

            if model.allRecordings.isEmpty {
                Text("Nothing recorded yet.")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            } else if model.showingAllRecordings {
                TextField("Search by title, name or date", text: $model.recordingSearch)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                let matches = LibraryRules.search(model.allRecordings, query: model.recordingSearch)
                if matches.isEmpty {
                    Text("No recording matches \"\(model.recordingSearch)\".")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                } else {
                    // The whole panel scrolls, so every row and its notice stay reachable.
                    ForEach(matches) { stored in
                        RecordingRow(stored: stored).id(stored.id)
                    }
                }
            } else {
                ForEach(model.recent) { stored in
                    RecordingRow(stored: stored).id(stored.id)
                }
            }

            if model.showingAllRecordings || model.allRecordings.count > model.recent.count {
                Button(model.showingAllRecordings ? "Show recent only" : "Show all \(model.allRecordings.count) recordings…") {
                    model.showingAllRecordings.toggle()
                    model.recordingSearch = ""
                }
                .buttonStyle(.borderless)
                .font(.callout)
            }
        }
    }
}

private struct RecordingRow: View {
    @Environment(AppModel.self) private var model
    let stored: StoredSession

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(stored.metadata.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text(dateLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let status = statusLine {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(statusIsWarning ? Color.warningText : Color.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 4)
                saveButton
                if !model.isSaving(stored), stored.mixedFileURL != nil {
                    iconButton(Symbols.play, help: "Play the recording (meeting.m4a)") { model.play(stored) }
                }
                if model.isSaved(stored) {
                    transcriptButton
                    claudeButton
                }
                moreMenu
            }

            if model.editingNamesID == stored.id {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        TextField("Other participants, e.g. Vandha", text: $model.namesDraft)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .onSubmit { model.saveParticipantNames(stored) }
                        Button("Save") { model.saveParticipantNames(stored) }.controlSize(.small)
                        Button("Cancel") { model.editingNamesID = nil }.controlSize(.small)
                    }
                    Text(stored.metadata.transcript == nil
                         ? "In a 1-to-1 call the name replaces \"Others\" in the transcript."
                         : "In a 1-to-1 call the name replaces \"Others\". The transcript is redone with the new names.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let notice = model.rowNotice, notice.id == stored.id {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: Symbols.claude).foregroundStyle(.purple)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(notice.text)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        switch notice.action {
                        case .connectClaude?:
                            Button("Connect to Claude") {
                                model.rowNotice = nil
                                model.connectClaude()
                            }
                            .controlSize(.small)
                        case .transcribe?:
                            Button("Transcribe Now") {
                                model.rowNotice = nil
                                model.transcribe(stored)
                            }
                            .controlSize(.small)
                            .disabled(!model.transcriptionAvailable || model.isTranscribing(stored))
                        case nil:
                            EmptyView()
                        }
                    }
                    Spacer(minLength: 0)
                    Button {
                        model.rowNotice = nil
                    } label: {
                        Image(systemName: Symbols.dismiss).font(.caption)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.purple.opacity(0.08)))
            }

            if model.confirmingTrashID == stored.id {
                ConfirmRow(
                    text: "Move \"\(stored.metadata.title)\" to the Trash?",
                    action: "Move to Trash",
                    confirm: { model.moveToTrash(stored) },
                    cancel: { model.confirmingTrashID = nil }
                )
            }
        }
    }

    // MARK: Buttons

    private var hasTranscript: Bool { model.hasTranscript(stored) }

    @ViewBuilder private var saveButton: some View {
        if model.isSaving(stored) {
            ProgressView().controlSize(.mini).help("Saving…")
        } else if stored.metadata.status == .failed {
            iconButton(Symbols.retry, help: "Try saving again") { model.retry(stored) }
                .disabled(model.isTranscribing(stored))
        }
    }

    @ViewBuilder private var transcriptButton: some View {
        switch model.transcriptState(for: stored) {
        case .ready:
            iconButton(Symbols.transcriptReady, help: "Open the transcript") { model.openTranscript(stored) }
        case .running(let progress):
            ProgressRing(progress: progress, color: .primary)
                .help("Transcribing… \(Int(progress * 100))%")
        case .downloading(let progress):
            ProgressRing(progress: progress, color: .accentColor)
                .help("Downloading the \(TranscriptFormatter.languageName(stored.metadata.transcript?.requestedLanguage ?? model.transcriptLanguage)) speech model (once per language)… \(Int(progress * 100))%")
        case .queued:
            ProgressView().controlSize(.mini).help("Waiting to be transcribed")
        case .failed(let message):
            if hasTranscript {
                iconButton(
                    Symbols.transcriptReady,
                    help: "Open the transcript. Transcribing it again failed (\(message ?? "unknown error")), so the previous transcript was kept.",
                    tint: .orange
                ) { model.openTranscript(stored) }
            } else {
                iconButton(Symbols.transcribe, help: "Transcription failed: \(message ?? "unknown error"). Click to try again.", tint: .orange) {
                    model.transcribe(stored, language: model.retryLanguage(for: stored))
                }
                .disabled(!model.transcriptionAvailable)
            }
        case .none:
            iconButton(Symbols.transcribe, help: model.transcriptionAvailable ? "Transcribe" : "Transcripts need macOS 26 or later") {
                model.transcribe(stored)
            }
            .disabled(!model.transcriptionAvailable)
        }
    }

    /// Always clickable: without a transcript it explains what is missing (and offers
    /// to transcribe) instead of silently doing nothing.
    private var claudeButton: some View {
        let shared = stored.metadata.isSharedWithClaude
        return iconButton(
            Symbols.claude,
            help: !hasTranscript ? "Send to Claude (needs a transcript first)"
                : shared ? "Shared with Claude. Click to ask Claude for the minutes again." : "Send to Claude: prepare the minutes (MOM) and a summary",
            tint: shared ? .purple : nil,
            dimmed: !hasTranscript
        ) {
            model.sendToClaude(stored)
        }
    }

    private var moreMenu: some View {
        Menu {
            Button("Show in Finder") { model.reveal(stored) }
            if hasTranscript {
                Button("Open Transcript") { model.openTranscript(stored) }
            }
            let documents = model.documents(of: stored)
            if !documents.isEmpty {
                Section("Documents") {
                    ForEach(documents, id: \.self) { name in
                        Button("Open \(name)") { model.openDocument(stored, name: name) }
                    }
                }
            }
            Divider()
            Button("Participant Names…") { model.beginEditingNames(stored) }
                .disabled(model.isCurrent(stored))
            if model.transcriptionAvailable && model.isSaved(stored) {
                Button(hasTranscript ? "Transcribe Again" : "Transcribe") {
                    model.transcribe(stored, language: model.retryLanguage(for: stored))
                }
                .disabled(model.isTranscribing(stored))
                if !model.languageOptions.isEmpty {
                    Menu("Transcribe Again In") {
                        ForEach(model.languageOptions) { option in
                            Button(option.installed ? option.name : "\(option.name) (downloads once)") {
                                model.transcribe(stored, language: option.id)
                            }
                        }
                    }
                    .disabled(model.isTranscribing(stored))
                }
            }
            if stored.metadata.isSharedWithClaude {
                if model.shareAllWithClaude {
                    Button("Stop Sharing (Share all is on in Settings)") {}
                        .disabled(true)
                } else {
                    Button("Stop Sharing with Claude") { model.stopSharing(stored) }
                }
            }
            Divider()
            Button("Move to Trash…", role: .destructive) { model.confirmingTrashID = stored.id }
                .disabled(model.isBusy(stored))
        } label: {
            Image(systemName: Symbols.more)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
    }

    private func iconButton(_ symbol: String, help: String, tint: Color? = nil, dimmed: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            IconLabel(symbol: symbol, tint: tint, dimmed: dimmed)
        }
        .buttonStyle(.borderless)
        .help(help)
    }

    // MARK: Subtitle

    /// "3 Dec, 10:30 AM · 32 min": when and how long.
    private var dateLine: String {
        var parts = [Self.shortDate(stored.metadata.startedAt)]
        if let duration = stored.metadata.duration, stored.metadata.status == .ready || stored.metadata.status == .recovered {
            parts.append(AppModel.formatDuration(duration))
        }
        return parts.joined(separator: " · ")
    }

    /// What is happening or worth knowing, on its own line so it is never cut off.
    private var statusLine: String? {
        if model.isCurrent(stored) { return model.isPaused ? "Paused" : "Recording…" }
        if model.isSaving(stored) { return "Saving…" }
        var parts: [String] = []
        switch stored.metadata.status {
        case .failed:
            parts.append("Not fully saved, raw audio kept")
        case .empty:
            return "Nothing recorded"
        case .recording, .finalizing:
            return "Waiting to be saved"
        case .ready, .recovered:
            if stored.metadata.status == .recovered { parts.append("Recovered") }
        }
        switch model.transcriptState(for: stored) {
        case .running(let progress):
            parts.append("Transcribing \(Int(progress * 100))%")
        case .downloading(let progress):
            parts.append("Downloading speech model \(Int(progress * 100))%")
        case .queued:
            parts.append(hasTranscript ? "Re-transcription queued" : "Transcript queued")
        case .failed:
            parts.append(hasTranscript ? "Re-transcription failed, previous kept" : "Transcript failed")
        case .ready, .none:
            break
        }
        let documents = model.documents(of: stored)
        let hasMOM = documents.contains { $0.lowercased().hasPrefix("mom") }
        let hasSummary = documents.contains { $0.lowercased().hasPrefix("summary") }
        if hasMOM || hasSummary {
            parts.append([hasMOM ? "MOM ✓" : nil, hasSummary ? "Summary ✓" : nil].compactMap { $0 }.joined(separator: " "))
        } else if !documents.isEmpty {
            parts.append("\(documents.count) doc\(documents.count == 1 ? "" : "s")")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "3 Dec, 10:30 AM" (with the year only for other years), short enough to leave
    /// room for the status in the row.
    static func shortDate(_ date: Date) -> String {
        let sameYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        let style = Date.FormatStyle.dateTime.day().month(.abbreviated).hour().minute()
        return date.formatted(sameYear ? style : style.year())
    }

    private var statusIsWarning: Bool {
        if stored.metadata.status == .failed { return true }
        if case .failed = model.transcriptState(for: stored) { return true }
        return false
    }
}

/// A row icon that looks disabled when its button is (or when `dimmed`): explicit
/// colours would otherwise keep a disabled button looking clickable.
private struct IconLabel: View {
    @Environment(\.isEnabled) private var isEnabled
    let symbol: String
    let tint: Color?
    let dimmed: Bool

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(tint ?? Color.primary)
            .opacity(isEnabled && !dimmed ? 1 : 0.35)
    }
}

/// A small determinate progress ring, visible in both appearances.
private struct ProgressRing: View {
    let progress: Double
    let color: Color

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(0.03, min(1, progress)))
                .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 14, height: 14)
        .padding(.horizontal, 2)
    }
}

extension Color {
    /// Warning text: systemOrange is too light on a light background (about 2:1), so
    /// a darker orange in Light Mode.
    static let warningText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .systemOrange
            : NSColor(srgbRed: 0.66, green: 0.33, blue: 0.0, alpha: 1)
    })
}

private struct ConfirmRow: View {
    let text: String
    let action: String
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).controlSize(.small)
                Button(action, role: .destructive, action: confirm)
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.08)))
    }
}

// MARK: - Settings

private struct SettingsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        DisclosureGroup(isExpanded: $model.settingsExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Your name in transcripts") {
                    TextField("Me", text: $model.myName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 140)
                }
                .font(.callout)

                VStack(alignment: .leading, spacing: 2) {
                    Button("Show log file") { model.showLog() }
                        .font(.callout)
                    Text("What MeetScribe did and any errors, with times (no transcript text). Handy when something looks wrong.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if model.transcriptionAvailable {
                    TranscriptLanguagePicker(title: "Transcript language")

                    Toggle("Transcribe after each meeting", isOn: $model.autoTranscribe)
                        .toggleStyle(.checkbox)
                        .font(.callout)

                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Separate speakers (experimental)", isOn: $model.separateSpeakers)
                            .toggleStyle(.checkbox)
                            .font(.callout)
                        Text("Tells the people on the meeting side apart by their voices (Speaker 1, 2, 3). Works on this Mac, offline. Names are not known, and short replies can go to the wrong speaker. Applies to the next transcript.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Names and terms to recognise").font(.callout)
                        TextField("Lifetrenz, LIS, Vandha", text: $model.hintWords)
                            .textFieldStyle(.roundedBorder)
                            .font(.callout)
                        Text("Comma separated. Helps the transcriber, and fixes near-miss spellings of names (\"Vanda\" → \"Vandha\").")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("Transcripts need macOS 26 or later.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Divider()
                ClaudeSettings()
            }
            .padding(.top, 6)
        } label: {
            Text("Settings")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .onChange(of: model.settingsExpanded) { _, isOpen in
            if isOpen {
                model.refreshClaudeStatus()
                model.loadLanguageOptions()
            }
        }
    }
}

private struct ClaudeSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let status = model.claudeStatus
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: Symbols.claude).foregroundStyle(.purple)
                Text("Claude").font(.subheadline.weight(.semibold))
                Spacer()
                if model.isConnectingClaude {
                    ProgressView().controlSize(.mini)
                }
                Button(connectTitle) { model.connectClaude() }
                    .controlSize(.small)
                    .disabled(model.isConnectingClaude || nothingToConnect)
            }
            Text("Claude app: \(describeDesktop()) · Claude Code: \(describeCode())")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if status.desktopNeedsRestart {
                HintRow(text: "Quit and reopen the Claude app once so it loads MeetScribe.") { EmptyView() }
            }
            if status.code == .notInstalled {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Use Claude Code? Its claude command was not found; add MeetScribe to it by hand.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Copy Command") { model.copyManualCodeCommand() }
                        .controlSize(.mini)
                }
            }
            Toggle("Share all meetings with Claude", isOn: $model.shareAllWithClaude)
                .toggleStyle(.checkbox)
                .font(.callout)
                .help("When off, Claude can read only the meetings you send with the sparkles button.")
            if !model.shareAllWithClaude {
                HStack(spacing: 6) {
                    let count = model.sharedWithClaudeCount
                    Text(count == 0 ? "No meetings shared with Claude." : "\(count) meeting\(count == 1 ? "" : "s") shared with Claude.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if count > 0 {
                        Button("Stop Sharing All") { model.stopSharingAll() }
                            .controlSize(.mini)
                    }
                }
            }
            Text("Press ✨ next to a meeting to share it and ask Claude for the minutes and a summary. You can also ask Claude: \"Prepare the MOM and summary for my latest meeting\" ("
                 + (model.shareAllWithClaude ? "your newest recording, unless you sent another meeting after it" : "the meeting you sent last")
                 + "). Claude reads the transcript through the MeetScribe connector and saves the MOM and the summary next to the recording.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("How it works…") { HelpWindow.show(.claude) }
                .buttonStyle(.link)
                .font(.caption)
        }
    }

    private var nothingToConnect: Bool {
        model.claudeStatus.desktop == .notInstalled && model.claudeStatus.code == .notInstalled
    }

    private var connectTitle: String {
        model.claudeStatus.needsAttention || !model.claudeStatus.anyConnected ? "Connect to Claude" : "Reconnect"
    }

    private func describeDesktop() -> String {
        let status = model.claudeStatus
        guard status.desktop == .connected else { return describe(status.desktop) }
        if status.desktopNeedsRestart { return "connected, waiting for Claude to restart" }
        if let seen = status.desktopLastSeen {
            return "in use (loaded \(seen.formatted(date: .omitted, time: .shortened)))"
        }
        return "connected"
    }

    private func describeCode() -> String {
        let status = model.claudeStatus
        guard status.code == .connected else { return describe(status.code) }
        if status.codeNeedsNewSession { return "connected, for new sessions" }
        if let seen = status.codeLastSeen {
            return "in use (loaded \(seen.formatted(date: .omitted, time: .shortened)))"
        }
        return "connected"
    }

    private func describe(_ link: ClaudeConnection.Link) -> String {
        switch link {
        case .notInstalled: "not found"
        case .notConnected: "not connected"
        case .connected: "connected"
        case .outdated: "needs reconnecting"
        }
    }
}

// MARK: - Banner

private struct MessageBanner: View {
    let text: String
    let isError: Bool
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: isError ? Symbols.error : Symbols.info)
                .foregroundStyle(isError ? .red : .blue)
            Text(text)
                .font(.callout)
                .lineLimit(4)
                .truncationMode(.tail)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .help(text)
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: Symbols.dismiss)
                    .font(.caption)
            }
            .buttonStyle(.borderless)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill((isError ? Color.red : Color.blue).opacity(0.1))
        )
    }
}
