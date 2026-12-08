import CoreAudio
import Foundation

/// Property reads on Core Audio devices, plus the lookups the app needs.
public enum AudioDevices {
    public static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    public static func address(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    public static func stringProperty(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> String? {
        var addr = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    public static func uint32Property(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var addr = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var value: UInt32 = 0
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    public static func float64Property(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> Double? {
        var addr = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<Double>.size)
        var value: Double = 0
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    /// The device Music plays through. This is the default output, not the alerts device.
    public static func defaultOutputDevice() -> AudioDeviceID? {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &device) == noErr,
            device != kAudioObjectUnknown
        else { return nil }
        return device
    }

    public static func uid(_ device: AudioDeviceID) -> String? {
        stringProperty(device, kAudioDevicePropertyDeviceUID)
    }

    public static func name(_ device: AudioDeviceID) -> String? {
        stringProperty(device, kAudioObjectPropertyName)
    }

    /// Seconds from a sample leaving the app to it leaving the device, as the device reports it:
    /// device latency, safety offset, and the first output stream's latency, over the nominal rate.
    public static func reportedOutputLatency(_ device: AudioDeviceID) -> Double {
        let output = kAudioObjectPropertyScopeOutput
        let frames = latencyFrames(device, scope: output)
            + Double(uint32Property(device, kAudioDevicePropertySafetyOffset, scope: output) ?? 0)
        let rate = float64Property(device, kAudioDevicePropertyNominalSampleRate) ?? 0
        return rate > 0 ? frames / rate : 0
    }

    /// Seconds from sound reaching the mic to the host time on its samples, as the device reports it: device
    /// latency and the first input stream's latency, over the nominal rate. An IO proc's input time already
    /// accounts for the safety offset.
    public static func reportedInputLatency(_ device: AudioDeviceID) -> Double {
        let rate = float64Property(device, kAudioDevicePropertyNominalSampleRate) ?? 0
        return rate > 0 ? latencyFrames(device, scope: kAudioObjectPropertyScopeInput) / rate : 0
    }

    private static func latencyFrames(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> Double {
        var frames = Double(uint32Property(device, kAudioDevicePropertyLatency, scope: scope) ?? 0)
        var addr = address(kAudioDevicePropertyStreams, scope: scope)
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 {
            var streams = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
            if AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &streams) == noErr, let first = streams.first {
                frames += Double(uint32Property(first, kAudioStreamPropertyLatency) ?? 0)
            }
        }
        return frames
    }

    /// Whether the device is playing into the room, where the mic hears the song along with the singer: the
    /// built-in speakers, a display's speakers, or an AirPlay speaker, unless muted or turned all the way down.
    public static func playsIntoTheRoom(_ device: AudioDeviceID) -> Bool {
        let output = kAudioObjectPropertyScopeOutput
        if uint32Property(device, kAudioDevicePropertyMute, scope: output) == 1 { return false }
        var addr = address(kAudioDevicePropertyVolumeScalar, scope: output)
        var volume: Float32 = 1
        var size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &volume) == noErr, volume == 0 { return false }

        switch uint32Property(device, kAudioDevicePropertyTransportType) {
        case kAudioDeviceTransportTypeBuiltIn: return uid(device) == "BuiltInSpeakerDevice"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeAirPlay:
            return true
        default: return false
        }
    }

    public static func defaultInputDevice() -> AudioDeviceID? {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &device) == noErr,
            device != kAudioObjectUnknown
        else { return nil }
        return device
    }

    /// The device's input stream format, when it is 32-bit float PCM.
    public static func floatInputFormat(_ device: AudioDeviceID) -> AudioStreamBasicDescription? {
        var addr = address(kAudioDevicePropertyStreamFormat, scope: kAudioObjectPropertyScopeInput)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &format) == noErr,
            format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
            format.mBitsPerChannel == 32, format.mSampleRate > 0
        else { return nil }
        return format
    }

    /// The first built-in device with input streams, so a Bluetooth headset's mic stays out of call-quality mode.
    public static func builtInInputDevice() -> AudioDeviceID? {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &addr, 0, nil, &size) == noErr else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &devices) == noErr else { return nil }
        return devices.first { device in
            guard uint32Property(device, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn else {
                return false
            }
            var streams = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
            var streamsSize: UInt32 = 0
            return AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &streamsSize) == noErr && streamsSize > 0
        }
    }
}

/// Calls `onChange` on `queue` whenever the default output device changes.
public final class DefaultOutputObserver: @unchecked Sendable {
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock
    private let lock = NSLock()
    private var registered = false

    public init(queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) {
        self.queue = queue
        self.block = { _, _ in onChange() }
        var addr = AudioDevices.address(kAudioHardwarePropertyDefaultOutputDevice)
        if AudioObjectAddPropertyListenerBlock(AudioDevices.systemObject, &addr, queue, block) == noErr {
            registered = true
        }
    }

    public func cancel() {
        lock.lock()
        defer { lock.unlock() }
        guard registered else { return }
        registered = false
        var addr = AudioDevices.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectRemovePropertyListenerBlock(AudioDevices.systemObject, &addr, queue, block)
    }

    deinit { cancel() }
}
