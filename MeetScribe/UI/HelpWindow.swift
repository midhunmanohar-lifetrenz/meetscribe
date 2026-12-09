import AppKit
import SwiftUI
import WebKit

/// MeetScribe's built-in help: the guide with screenshots and the training videos,
/// bundled in the app (Contents/Resources/Help, built by scripts/docs/build-help.sh),
/// shown in a window of its own. Works offline; links to web pages open in the browser.
@MainActor
enum HelpWindow {
    /// Sections of the guide that the app links to (heading ids in Help/index.html).
    enum Section: String {
        case top = ""
        case videos
        case recording = "record-a-meeting"
        case transcripts = "the-transcript"
        case claude = "minutes-with-claude"
        case recordings = "managing-recordings"
        case settings
        case troubleshooting
    }

    private static var window: NSWindow?
    private static let state = HelpState()

    static var helpFolder: URL? {
        Bundle.main.url(forResource: "Help", withExtension: nil)
    }

    static func show(_ section: Section = .top) {
        show(anchor: section.rawValue)
    }

    /// Opens the guide at a heading id ("" = the top).
    static func show(anchor: String) {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 940, height: 760),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "MeetScribe Help"
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 640, height: 480)
            window.center()
            window.setFrameAutosaveName("MeetScribeHelp")
            // Closing releases the page, which also stops a video that is playing.
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { _ in
                MainActor.assumeIsolated { HelpWindow.window?.contentView = nil }
            }
            self.window = window
        }
        Log.app.notice("Help opened\(anchor.isEmpty ? "" : " at \(anchor)", privacy: .public)")
        // The window goes on screen first and the app is brought forward: WebKit starts
        // the page's process only for a visible window of an active app, which left the
        // window blank when MeetScribe was opened from the background.
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        if window?.contentView == nil {
            if let folder = helpFolder, FileManager.default.fileExists(atPath: folder.appendingPathComponent("index.html").path) {
                window?.contentView = state.makeWebView(folder: folder, anchor: anchor)
            } else {
                window?.contentView = NSHostingView(rootView: HelpMissingView())
            }
        } else {
            state.scroll(to: anchor)
        }
        state.anchor = anchor
        // The menu-bar panel is still closing and takes the focus back with it, which can
        // leave the window behind or inactive (blank until clicked). Bring it forward
        // again, and rebuild the page if it still has not loaded.
        for delay in [0.25, 0.8] {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                guard let window, window.isVisible else { return }
                if !NSApp.isActive || !window.isKeyWindow {
                    window.makeKeyAndOrderFront(nil)
                    NSApp.activate()
                }
            }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.0))
            guard let window, window.isVisible, !state.isLoaded, let folder = helpFolder else { return }
            Log.app.notice("Help page not loaded yet; rebuilding it")
            window.contentView = state.makeWebView(folder: folder, anchor: state.anchor)
        }
    }

    /// Help's videos must not play into a recording (MeetScribe records what the Mac
    /// plays): pause them when a recording starts and keep them paused until it ends.
    static func recordingChanged(isRecording: Bool) {
        state.isRecording = isRecording
        guard let webView = state.webView else { return }
        if isRecording { webView.pauseAllMediaPlayback(completionHandler: nil) }
        webView.setAllMediaPlaybackSuspended(isRecording, completionHandler: nil)
    }

    private static var closeObserver: NSObjectProtocol?
}

/// Owns the guide's web view: loads it, scrolls to a heading, and keeps videos from
/// playing into a recording.
@MainActor
final class HelpState: NSObject, WKNavigationDelegate {
    var anchor = ""
    var isRecording = false
    weak var webView: WKWebView?
    private(set) var loaded = false
    var isLoaded: Bool { loaded }
    private var pendingAnchor = ""

    func makeWebView(folder: URL, anchor: String) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.navigationDelegate = self
        view.allowsMagnification = true
        webView = view
        loaded = false
        pendingAnchor = anchor
        if isRecording { view.setAllMediaPlaybackSuspended(true, completionHandler: nil) }
        view.loadFileURL(folder.appendingPathComponent("index.html"), allowingReadAccessTo: folder)
        return view
    }

    func scroll(to anchor: String) {
        guard let view = webView else { return }
        guard loaded else { pendingAnchor = anchor; return }
        let script = anchor.isEmpty
            ? "window.scrollTo(0, 0)"
            : "var e = document.getElementById('\(anchor)'); if (e) { e.scrollIntoView({behavior: 'smooth'}) }"
        view.evaluateJavaScript(script, completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Log.app.error("Help page failed: \(error.localizedDescription, privacy: .public)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Log.app.error("Help page could not load: \(error.localizedDescription, privacy: .public)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Log.app.error("Help page process ended; reloading")
        loaded = false
        webView.reload()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Log.app.notice("Help page loaded")
        loaded = true
        scroll(to: pendingAnchor)
    }

    /// The guide stays in the window; web links open in the default browser.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if let url = navigationAction.request.url, let scheme = url.scheme, ["http", "https", "mailto"].contains(scheme) {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }
}

private struct HelpMissingView: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: Symbols.help).font(.largeTitle).foregroundStyle(.secondary)
            Text("The help files are missing from this copy of MeetScribe.")
            Text("Rebuild it with scripts/build.sh (it runs scripts/docs/build-help.sh).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
