import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // A menu-bar-only app has no window for SwiftUI's onOpenURL, so take the
        // Apple Event directly. Registered before launch finishes so a
        // `meetscribe://start` that launches the app is not lost.
        registerURLHandler()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Screenshot mode (tutorial and visual checks): render, then quit. Runs next to
        // a running MeetScribe without touching it or the real recordings.
        if let folder = ScreenshotRenderer.outputFolderFromArguments() {
            ScreenshotRenderer.run(to: folder)
            exit(0)
        }

        // Register again in case SwiftUI installed its own handler during launch.
        registerURLHandler()

        // Only one MeetScribe may run: two copies (say the installed app and a build
        // copy) would both record or recover the same folders.
        let bundleID = Bundle.main.bundleIdentifier ?? "com.lifetrenz.meetscribe"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }
        if !others.isEmpty {
            AppModel.shared.handOffToRunningInstance()
            return
        }
        AppModel.shared.didFinishLaunching()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            AppModel.shared.handle(url: url)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = AppModel.shared
        Log.app.notice("MeetScribe quitting")
        AppLogFile.shared.flush()
        // A copy that is handing over to the running instance never launched fully.
        guard model.hasLaunched else { return .terminateNow }
        guard model.needsCleanShutdown else { return .terminateNow }
        Task { @MainActor in
            await model.prepareForQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func registerURLHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: text)
        else { return }
        AppModel.shared.handle(url: url)
    }
}
