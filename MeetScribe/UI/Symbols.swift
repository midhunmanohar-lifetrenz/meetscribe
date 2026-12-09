/// Every SF Symbol the UI uses. A missing name renders as an empty image (in the menu
/// bar that hides the app entirely), so a unit test checks they all exist.
enum Symbols {
    static let idle = "waveform"
    static let saving = "square.and.arrow.down"
    static let starting = "record.circle"
    static let recording = "record.circle.fill"
    static let appIcon = "waveform.circle.fill"
    static let startButton = "record.circle"
    static let stopButton = "stop.circle.fill"
    static let paused = "pause.circle.fill"
    static let pauseButton = "pause.fill"
    static let resumeButton = "record.circle"
    static let meetingAudio = "speaker.wave.2.fill"
    static let microphone = "mic.fill"
    static let warning = "exclamationmark.triangle.fill"
    static let granted = "checkmark.circle.fill"
    static let notGranted = "exclamationmark.circle.fill"
    static let error = "xmark.octagon.fill"
    static let info = "info.circle.fill"
    static let dismiss = "xmark"
    static let folder = "folder"
    static let play = "play.circle"
    static let retry = "arrow.clockwise"
    static let transcribe = "text.bubble"
    static let transcriptReady = "text.bubble.fill"
    static let claude = "sparkles"
    static let more = "ellipsis.circle"
    static let trash = "trash"
    static let document = "doc.text"
    static let participants = "person.2"
    static let help = "questionmark.circle"

    static let all: [String] = [
        idle, saving, starting, recording, appIcon, startButton, stopButton, meetingAudio,
        microphone, warning, granted, notGranted, error, info, dismiss, folder, play, retry,
        transcribe, transcriptReady, claude, more, trash, document, participants, help,
        paused, pauseButton, resumeButton,
    ]
}
