import SwiftUI

/// The icon (and timer while recording) shown in the menu bar.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.phase {
        case .recording, .stopping:
            HStack(spacing: 4) {
                Image(systemName: model.isPaused ? Symbols.paused : Symbols.recording)
                Text(model.elapsedText)
                    .monospacedDigit()
            }
        case .starting:
            Image(systemName: Symbols.starting)
        case .idle:
            Image(systemName: model.isSaving ? Symbols.saving : Symbols.idle)
        }
    }
}
