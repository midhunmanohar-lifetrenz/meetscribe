import CoreAudio
import Foundation

/// Runs an input IOProc on one Core Audio device (a microphone, or the private
/// aggregate device that carries the system-audio tap) and feeds a CaptureRing.
///
/// The IOProc is registered with a nil dispatch queue, so the HAL calls it directly on
/// its real-time IO thread; the block only hands the buffer to the ring. Using the HAL
/// directly (rather than AVAudioEngine) gives one explicit device, a documented
/// timestamp ("the time the first frame was acquired from the hardware") on the same
/// host clock for both tracks, and no Objective-C exceptions.
final class HALInputStream: @unchecked Sendable {
    let device: AudioDeviceID
    let sampleRate: Double
    let channels: Int
    private var procID: AudioDeviceIOProcID?

    /// - Parameter fallbackFormat: used when the device's input stream format cannot be
    ///   read (the tap's own format, for a freshly created tap device).
    init(device: AudioDeviceID, ring: CaptureRing, name: String, fallbackFormat: AudioStreamBasicDescription? = nil) throws {
        self.device = device

        // The IOProc receives each input stream in its virtual format (Float32 for HAL clients).
        let streams = (try? CoreAudioHelpers.readObjectList(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)) ?? []
        let streamFormat = streams.first.flatMap {
            try? CoreAudioHelpers.read($0, kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription())
        }
        guard let format = streamFormat ?? fallbackFormat else {
            throw CoreAudioError(operation: "Opening the \(name) (no input stream)", status: kAudioHardwareBadStreamError)
        }
        if streamFormat == nil {
            Log.audio.notice("\(name, privacy: .public): input stream format unreadable; using the fallback format")
        }
        let nominal = CoreAudioHelpers.nominalSampleRate(device)
        let rate = nominal > 0 ? nominal : format.mSampleRate
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32,
              format.mChannelsPerFrame > 0,
              rate > 0
        else {
            throw CoreAudioError(operation: "Opening the \(name) (unsupported format \(format.mFormatID))", status: kAudioDeviceUnsupportedFormatError)
        }
        sampleRate = rate
        channels = Int(format.mChannelsPerFrame)

        var newProcID: AudioDeviceIOProcID?
        try CoreAudioHelpers.check(
            AudioDeviceCreateIOProcIDWithBlock(&newProcID, device, nil, Self.makeIOBlock(ring: ring, sampleRate: rate)),
            "Creating the \(name) callback"
        )
        guard let newProcID else {
            throw CoreAudioError(operation: "Creating the \(name) callback", status: kAudioHardwareUnspecifiedError)
        }
        let status = AudioDeviceStart(device, newProcID)
        guard status == noErr else {
            AudioDeviceDestroyIOProcID(device, newProcID)
            throw CoreAudioError(operation: "Starting the \(name)", status: status)
        }
        procID = newProcID
    }

    /// Created in a nonisolated context and @Sendable, so it never inherits an actor
    /// (Swift 6 would trap when the HAL calls it on its IO thread). It does nothing but
    /// hand the input to the ring: no allocation, locking, logging or generic Swift
    /// collection code. Output buffers (devices such as headsets have them) need no
    /// care: the HAL zeroes them before every call.
    private static func makeIOBlock(ring: CaptureRing, sampleRate: Double) -> AudioDeviceIOBlock {
        let block: @Sendable (
            UnsafePointer<AudioTimeStamp>,
            UnsafePointer<AudioBufferList>,
            UnsafePointer<AudioTimeStamp>,
            UnsafeMutablePointer<AudioBufferList>,
            UnsafePointer<AudioTimeStamp>
        ) -> Void = { _, inputData, inputTime, _, _ in
            let time = inputTime.pointee
            let hostTime = time.mFlags.contains(.hostTimeValid) ? time.mHostTime : 0
            ring.write(inputData, hostTime: hostTime, sampleRate: sampleRate)
        }
        return block
    }

    /// Stops the IOProc. AudioDeviceStop is synchronous when it succeeds, so no
    /// callback runs after this returns.
    func stop() {
        guard let procID else { return }
        let stopped = AudioDeviceStop(device, procID)
        let destroyed = AudioDeviceDestroyIOProcID(device, procID)
        if stopped != noErr || destroyed != noErr {
            Log.audio.error("Releasing the audio device reported \(CoreAudioHelpers.describe(stopped != noErr ? stopped : destroyed), privacy: .public)")
        }
        self.procID = nil
    }

    deinit {
        stop()
    }
}

/// Core Audio property listeners that are added and removed together. Use from one
/// serial queue. Handlers run on a HAL notification thread and should only hop to
/// the owner's queue.
///
/// This uses the function-pointer listener API on purpose. The block API matches
/// listeners by block pointer, and Swift wraps a closure in a new block on every
/// call, so AudioObjectRemovePropertyListenerBlock never finds the listener it is
/// asked to remove (and still returns noErr).
final class PropertyListeners {
    private final class Registration: @unchecked Sendable {
        let object: AudioObjectID
        var address: AudioObjectPropertyAddress
        let handler: @Sendable () -> Void

        init(object: AudioObjectID, address: AudioObjectPropertyAddress, handler: @escaping @Sendable () -> Void) {
            self.object = object
            self.address = address
            self.handler = handler
        }
    }

    private static let callback: AudioObjectPropertyListenerProc = { _, _, _, clientData in
        guard let clientData else { return noErr }
        Unmanaged<Registration>.fromOpaque(clientData).takeUnretainedValue().handler()
        return noErr
    }

    private var registrations: [(registration: Registration, context: UnsafeMutableRawPointer)] = []

    @discardableResult
    func add(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        _ handler: @escaping @Sendable () -> Void
    ) -> Bool {
        let registration = Registration(
            object: object,
            address: CoreAudioHelpers.address(selector, scope: scope),
            handler: handler
        )
        let context = Unmanaged.passRetained(registration).toOpaque()
        let status = AudioObjectAddPropertyListener(object, &registration.address, Self.callback, context)
        guard status == noErr else {
            Unmanaged<Registration>.fromOpaque(context).release()
            Log.audio.error("Could not watch '\(CoreAudioHelpers.fourCC(selector), privacy: .public)': \(CoreAudioHelpers.describe(status), privacy: .public)")
            return false
        }
        registrations.append((registration, context))
        return true
    }

    func removeAll() {
        for entry in registrations {
            AudioObjectRemovePropertyListener(entry.registration.object, &entry.registration.address, Self.callback, entry.context)
            // A notification can still be running on a HAL thread right now, so the
            // registration is released a little later rather than immediately.
            let bits = UInt(bitPattern: entry.context)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) {
                if let context = UnsafeMutableRawPointer(bitPattern: bits) {
                    Unmanaged<Registration>.fromOpaque(context).release()
                }
            }
        }
        registrations.removeAll()
    }

    deinit {
        removeAll()
    }
}
