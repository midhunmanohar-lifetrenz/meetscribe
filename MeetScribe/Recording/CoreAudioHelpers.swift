import CoreAudio
import Foundation

struct CoreAudioError: LocalizedError {
    let operation: String
    let status: OSStatus

    var errorDescription: String? {
        "\(operation) failed (\(CoreAudioHelpers.describe(status)))"
    }
}

/// Thin wrappers around the Core Audio HAL property API.
enum CoreAudioHelpers {
    static func check(_ status: OSStatus, _ operation: @autoclosure () -> String) throws {
        guard status == noErr else { throw CoreAudioError(operation: operation(), status: status) }
    }

    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    /// Reads a fixed-size property value.
    static func read<T>(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        initial: T
    ) throws -> T {
        var address = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
        }
        try check(status, "Reading '\(fourCC(selector))'")
        return value
    }

    /// Reads an array of AudioObjectIDs (process lists, stream lists, ...).
    static func readObjectList(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) throws -> [AudioObjectID] {
        var address = address(selector, scope: scope)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size), "Sizing '\(fourCC(selector))'")
        let count = Int(size) / MemoryLayout<AudioObjectID>.stride
        guard count > 0 else { return [] }
        var items = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
        try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &items), "Reading '\(fourCC(selector))'")
        return Array(items.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride))
    }

    /// Reads a CFString property (the HAL returns it retained).
    static func readString(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) throws -> String {
        var address = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        try withUnsafeMutablePointer(to: &value) { pointer in
            try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer), "Reading '\(fourCC(selector))'")
        }
        return value?.takeRetainedValue() as String? ?? ""
    }

    static func defaultDevice(_ selector: AudioObjectPropertySelector) throws -> AudioDeviceID {
        let device: AudioDeviceID = try read(AudioObjectID(kAudioObjectSystemObject), selector, initial: kAudioObjectUnknown)
        guard device != kAudioObjectUnknown else {
            throw CoreAudioError(operation: "Finding the default audio device", status: kAudioHardwareBadDeviceError)
        }
        return device
    }

    static func defaultOutputDevice() throws -> AudioDeviceID {
        try defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
    }

    static func defaultInputDevice() throws -> AudioDeviceID {
        try defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
    }

    static func deviceUID(_ device: AudioDeviceID) throws -> String {
        try readString(device, kAudioDevicePropertyDeviceUID)
    }

    static func name(of object: AudioObjectID) -> String? {
        let name = try? readString(object, kAudioObjectPropertyName)
        return (name?.isEmpty ?? true) ? nil : name
    }

    static func defaultInputDeviceName() -> String? {
        guard let device = try? defaultInputDevice() else { return nil }
        return name(of: device)
    }

    static func defaultOutputDeviceName() -> String? {
        guard let device = try? defaultOutputDevice() else { return nil }
        return name(of: device)
    }

    /// The Core Audio process object for a PID (kAudioObjectUnknown if it has none yet).
    static func processObject(for pid: pid_t) -> AudioObjectID {
        var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pidValue = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pidValue,
            &size,
            &object
        )
        return status == noErr ? object : AudioObjectID(kAudioObjectUnknown)
    }

    static func nominalSampleRate(_ device: AudioDeviceID) -> Double {
        (try? read(device, kAudioDevicePropertyNominalSampleRate, initial: Float64(0))) ?? 0
    }

    /// Sets a device's nominal rate and waits (bounded) until it reads back: the HAL
    /// applies property changes asynchronously, and anything that reads the rate
    /// before then (the IOProc's labelling, for one) would get the old value.
    @discardableResult
    static func setNominalSampleRate(_ device: AudioDeviceID, to rate: Double, timeout: TimeInterval = 1) -> Double {
        var current = nominalSampleRate(device)
        guard abs(current - rate) > 0.5 else { return current }
        var value = Float64(rate)
        var address = address(kAudioDevicePropertyNominalSampleRate)
        let status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float64>.size), &value)
        guard status == noErr else {
            Log.audio.error("Could not set the rate to \(rate, privacy: .public): \(describe(status), privacy: .public)")
            return current
        }
        let deadline = Date().addingTimeInterval(timeout)
        while abs(current - rate) > 0.5 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
            current = nominalSampleRate(device)
        }
        if abs(current - rate) > 0.5 {
            Log.audio.error("Rate change to \(rate, privacy: .public) did not complete; device runs at \(current, privacy: .public)")
        }
        return current
    }

    /// Virtual (loopback, "share computer sound") and aggregate devices are never a
    /// real microphone.
    static func isVirtualOrAggregate(_ device: AudioDeviceID) -> Bool {
        let transport: UInt32 = (try? read(device, kAudioDevicePropertyTransportType, initial: UInt32(0))) ?? 0
        return transport == kAudioDeviceTransportTypeVirtual
            || transport == kAudioDeviceTransportTypeAggregate
            || transport == kAudioDeviceTransportTypeAutoAggregate
    }

    static func isAlive(_ device: AudioDeviceID) -> Bool {
        let alive: UInt32 = (try? read(device, kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0))) ?? 0
        return alive != 0
    }

    /// Channels per input buffer, exactly as an IOProc on this device will receive them
    /// (kAudioDevicePropertyStreamConfiguration, input scope). Empty if unreadable.
    static func inputBufferLayout(_ device: AudioDeviceID) -> [UInt32] {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: max(Int(size), MemoryLayout<AudioBufferList>.size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return [] }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.map(\.mNumberChannels)
    }

    static func tapFormat(_ tap: AudioObjectID) throws -> AudioStreamBasicDescription {
        try read(tap, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
    }

    static func fourCC(_ value: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
        if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return String(decoding: bytes, as: UTF8.self)
        }
        return String(value)
    }

    static func describe(_ status: OSStatus) -> String {
        let code = UInt32(bitPattern: status)
        let text = fourCC(code)
        return text == String(code) ? "error \(status)" : "'\(text)' \(status)"
    }
}
