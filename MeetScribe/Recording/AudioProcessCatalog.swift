import AppKit
import CoreAudio

/// A process that Core Audio knows about (it has an audio connection open).
struct AudioProcessInfo: Sendable, Hashable {
    let objectID: AudioObjectID
    let pid: pid_t
    /// Empty for daemons without a bundle (e.g. FaceTime's avconferenced).
    let bundleID: String
    /// Output IO is registered. This does NOT mean the process is audible right now.
    let isRunningOutput: Bool
    let isRunningInput: Bool
}

/// Lists Core Audio processes and picks out browsers and meeting apps.
enum AudioProcessCatalog {
    /// Apps whose audio counts as "meeting audio". Matching follows Chromium's rule:
    /// the bundle ID itself or any sub-bundle ("<id>."), because browsers play audio
    /// from helper processes: Chrome's audio service is com.google.Chrome.helper,
    /// Safari's media runs in com.apple.WebKit.GPU, Electron apps use <id>.helper.
    /// FaceTime call audio is rendered by the avconferenced daemon (listed below; not
    /// yet confirmed in a real call, so "All Mac audio" is the safe choice for FaceTime).
    static let meetingAppBundleIDs: [String] = [
        "com.google.Chrome",            // also .helper and installed web apps such as the Google Meet app
        "com.google.Chrome.beta",
        "com.google.Chrome.canary",
        "com.apple.WebKit.GPU",         // Safari and other WebKit apps
        "com.apple.WebKit.WebContent",
        "com.apple.Safari",
        "com.microsoft.edgemac",
        "com.brave.Browser",
        "company.thebrowser.Browser",   // Arc
        "company.thebrowser.dia",
        "org.mozilla.firefox",
        "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi",
        "us.zoom.xos",
        "com.microsoft.teams2",
        "com.microsoft.teams",
        "com.tinyspeck.slackmacgap",
        "com.cisco.webexmeetingsapp",
        "Cisco-Systems.Spark",          // Webex
        "com.hnc.Discord",
        "net.whatsapp.WhatsApp",
        "com.skype.skype",
        "com.apple.FaceTime",
        "com.apple.avconferenced",      // FaceTime call audio
    ]

    static func allProcesses() -> [AudioProcessInfo] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard let objects = try? CoreAudioHelpers.readObjectList(system, kAudioHardwarePropertyProcessObjectList) else {
            return []
        }
        return objects.compactMap { object in
            let pid: pid_t = (try? CoreAudioHelpers.read(object, kAudioProcessPropertyPID, initial: pid_t(-1))) ?? -1
            guard pid > 0 else { return nil }
            let bundleID = (try? CoreAudioHelpers.readString(object, kAudioProcessPropertyBundleID)) ?? ""
            let output: UInt32 = (try? CoreAudioHelpers.read(object, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) ?? 0
            let input: UInt32 = (try? CoreAudioHelpers.read(object, kAudioProcessPropertyIsRunningInput, initial: UInt32(0))) ?? 0
            return AudioProcessInfo(objectID: object, pid: pid, bundleID: bundleID, isRunningOutput: output != 0, isRunningInput: input != 0)
        }
    }

    /// Chromium's IsSameOrSubBundle: exact match or "<main>." prefix.
    static func isSameOrSubBundle(_ candidate: String, of main: String) -> Bool {
        candidate == main || candidate.hasPrefix(main + ".")
    }

    static func isMeetingApp(bundleID: String) -> Bool {
        guard !bundleID.isEmpty else { return false }
        return meetingAppBundleIDs.contains { isSameOrSubBundle(bundleID, of: $0) }
    }

    /// Meeting-app processes connected to Core Audio (excluding MeetScribe).
    static func meetingProcesses() -> [AudioProcessInfo] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return allProcesses().filter { $0.pid != ownPID && isMeetingApp(bundleID: $0.bundleID) }
    }

    /// Input devices that a meeting app is recording from right now.
    static func meetingInputDevices() -> [AudioDeviceID] {
        var devices: [AudioDeviceID] = []
        for process in meetingProcesses() where process.isRunningInput {
            let inUse = (try? CoreAudioHelpers.readObjectList(process.objectID, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput)) ?? []
            for device in inUse where !devices.contains(device) {
                devices.append(device)
            }
        }
        return devices
    }

    /// Short, readable app names for the session notes ("Google Chrome, Zoom").
    static func displayNames(for processes: [AudioProcessInfo]) -> [String] {
        var names: [String] = []
        for process in processes {
            let name = appName(for: process)
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    private static func appName(for process: AudioProcessInfo) -> String {
        let id = process.bundleID
        if id.hasPrefix("com.google.Chrome") { return "Google Chrome" }
        if id.hasPrefix("com.apple.WebKit") || id.hasPrefix("com.apple.Safari") { return "Safari" }
        if id.hasPrefix("com.microsoft.teams") { return "Microsoft Teams" }
        if id.hasPrefix("us.zoom") { return "Zoom" }
        if id.hasPrefix("com.tinyspeck.slackmacgap") { return "Slack" }
        if let app = NSRunningApplication(processIdentifier: process.pid), let name = app.localizedName {
            return name
        }
        return id.isEmpty ? "pid \(process.pid)" : id
    }
}
