import AppKit
import AVFoundation
import os

enum PermissionStatus: Sendable, Equatable {
    case granted
    case denied
    case notDetermined
    /// The status could not be read (the system will ask when recording starts).
    case unknown
}

enum Permissions {
    // MARK: Microphone (public API)

    static func microphoneStatus() -> PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .denied, .restricted: .denied
        case .notDetermined: .notDetermined
        @unknown default: .unknown
        }
    }

    static func requestMicrophone() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    static func openMicrophoneSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    // MARK: System audio recording (TCC service kTCCServiceAudioCapture)
    //
    // There is no public API to read or request this permission. Like AudioCap and
    // other open-source recorders, use the TCC SPI when it is present:
    //   int32_t TCCAccessPreflight(CFStringRef service, CFDictionaryRef options)
    //       0 = granted, 1 = denied, 2 = not asked yet. Never prompts.
    //   void TCCAccessRequest(CFStringRef service, CFDictionaryRef options, void (^)(Boolean))
    //       Prompts if not asked yet. Blocks until answered, so never on the main thread.
    // If the symbols ever disappear the status is .unknown and macOS shows its own
    // prompt the first time the tap device starts. Without the permission macOS does
    // not fail anything: the tap just delivers silence (the panel warns about that).
    // The answer is cached per process: after changing it in System Settings the app
    // has to be quit and reopened.

    private static var audioCaptureService: CFString { "kTCCServiceAudioCapture" as CFString }

    private typealias PreflightFunction = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias RequestFunction = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static let tccFunctions: (preflight: PreflightFunction?, request: RequestFunction?) = {
        // The handle is deliberately never closed.
        guard let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW) else {
            return (nil, nil)
        }
        let preflight = dlsym(handle, "TCCAccessPreflight").map { unsafeBitCast($0, to: PreflightFunction.self) }
        let request = dlsym(handle, "TCCAccessRequest").map { unsafeBitCast($0, to: RequestFunction.self) }
        return (preflight, request)
    }()

    static func systemAudioStatus() -> PermissionStatus {
        guard let preflight = tccFunctions.preflight else { return .unknown }
        switch preflight(audioCaptureService, nil) {
        case 0: return .granted
        case 1: return .denied
        case 2: return .notDetermined
        default: return .unknown
        }
    }

    /// Shows the system prompt if the user has not decided yet. Returns true when granted
    /// (or when the status cannot be determined, so recording can still try and macOS
    /// prompts when the device starts).
    static func requestSystemAudio() async -> Bool {
        guard let request = tccFunctions.request else { return true }
        let resumed = OSAllocatedUnfairLock(initialState: false)
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            @Sendable func finish(_ granted: Bool) {
                let first = resumed.withLock { done -> Bool in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(returning: granted) }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                request(audioCaptureService, nil) { granted in finish(granted) }
            }
            // Never hang a recording start on a prompt that is never answered.
            DispatchQueue.global().asyncAfter(deadline: .now() + 180) {
                finish(systemAudioStatus() == .granted)
            }
        }
    }

    static func openSystemAudioSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")
    }

    private static func open(_ string: String) {
        guard let url = URL(string: string) else { return }
        NSWorkspace.shared.open(url)
    }
}
