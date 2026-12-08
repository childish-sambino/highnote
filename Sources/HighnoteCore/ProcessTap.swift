import AVFoundation
import CoreAudio
import Foundation
import os

public struct CoreAudioError: Error, CustomStringConvertible {
    public let what: String
    public let status: OSStatus

    public init(what: String, status: OSStatus) {
        self.what = what
        self.status = status
    }

    public var description: String { "\(what) failed with status \(status)" }
}

/// A Core Audio process tap on a set of processes, delivered through a private aggregate device.
public final class ProcessTap: @unchecked Sendable {
    public typealias IOBlock = @Sendable (UnsafePointer<AudioBufferList>, UnsafePointer<AudioTimeStamp>) -> Void

    /// What the system says the tap is, read back after it was created: the mute behavior (0 unmuted, 1 muted, 2 muted
    /// while tapped) and whether the tap is private. Nil when the system didn't answer.
    public struct Configuration: Sendable, Equatable {
        public var muteBehavior: Int
        public var isPrivate: Bool
    }

    public let format: AVAudioFormat
    public let configuration: Configuration?
    private let tapUUID: UUID
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var started = false

    /// The audio process objects for `bundleID`, or none when they can't be read.
    public static func processObjects(bundleID: String) -> [AudioObjectID] {
        var addr = AudioDevices.address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioDevices.systemObject, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioDevices.systemObject, &addr, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids.filter { AudioDevices.stringProperty($0, kAudioProcessPropertyBundleID) == bundleID }
    }

    public static func isPlaying(_ objects: [AudioObjectID]) -> Bool {
        objects.contains { AudioDevices.uint32Property($0, kAudioProcessPropertyIsRunningOutput) == 1 }
    }

    private static let logger = Logger(subsystem: "io.github.childish-sambino.highnote", category: "tap")

    /// The tap a run asks for: a stereo mixdown of `processes`, visible only to this process. A muted tap silences
    /// the processes' own output for as long as this process reads the tap, and only then, so a crash or a kill
    /// leaves them audible.
    static func makeDescription(processes: [AudioObjectID], muted: Bool) -> CATapDescription {
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.muteBehavior = muted ? .mutedWhenTapped : .unmuted
        description.isPrivate = true
        return description
    }

    public init(processes: [AudioObjectID], muted: Bool) throws {
        let description = Self.makeDescription(processes: processes, muted: muted)
        tapUUID = description.uuid

        var tap = AudioObjectID(kAudioObjectUnknown)
        let created = AudioHardwareCreateProcessTap(description, &tap)
        guard created == noErr else { throw CoreAudioError(what: "creating the tap", status: created) }
        configuration = Self.readConfiguration(of: tap)

        var stream = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioDevices.address(kAudioTapPropertyFormat)
        let read = AudioObjectGetPropertyData(tap, &addr, 0, nil, &size, &stream)
        guard read == noErr else {
            AudioHardwareDestroyProcessTap(tap)
            throw CoreAudioError(what: "reading the tap format", status: read)
        }
        guard let format = AVAudioFormat(streamDescription: &stream) else {
            AudioHardwareDestroyProcessTap(tap)
            throw CoreAudioError(what: "reading the tap format", status: kAudioHardwareUnspecifiedError)
        }
        self.format = format
        tapID = tap
    }

    /// Reads the tap's description back from the system and logs the two settings that decide who hears what, as
    /// numbers.
    private static func readConfiguration(of tap: AudioObjectID) -> Configuration? {
        var address = AudioDevices.address(kAudioTapPropertyDescription)
        var object: Unmanaged<CATapDescription>?
        var size = UInt32(MemoryLayout<Unmanaged<CATapDescription>?>.size)
        let status = AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &object)
        guard status == noErr, let description = object?.takeRetainedValue() else {
            logger.debug("couldn't read the tap's description back: status \(status)")
            return nil
        }
        let configuration = Configuration(muteBehavior: description.muteBehavior.rawValue, isPrivate: description.isPrivate)
        logger.debug(
            "tap created: mute behavior \(configuration.muteBehavior), private \(configuration.isPrivate ? 1 : 0)")
        return configuration
    }

    public func start(aggregateName: String, queue: DispatchQueue, ioBlock: @escaping IOBlock) throws {
        guard !started else { return }
        guard let output = AudioDevices.defaultOutputDevice(), let outputUID = AudioDevices.uid(output) else {
            throw CoreAudioError(what: "finding the output device", status: kAudioHardwareBadDeviceError)
        }

        // A tap delivers audio only through an aggregate device that lists it.
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: aggregateName,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: tapUUID.uuidString]
            ],
        ]
        var status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard status == noErr else {
            aggregateID = AudioObjectID(kAudioObjectUnknown)
            throw CoreAudioError(what: "creating the aggregate device", status: status)
        }

        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, inputTime, _, _ in
            ioBlock(input, inputTime)
        }
        guard status == noErr else {
            procID = nil
            teardown()
            throw CoreAudioError(what: "creating the IO proc", status: status)
        }

        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else {
            teardown()
            throw CoreAudioError(what: "starting the device", status: status)
        }
        started = true
    }

    /// Stops the device and destroys the IO proc, the aggregate device, and the tap. Safe to call more than once.
    public func stop() {
        teardown()
    }

    private func teardown() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
        started = false
    }

    deinit { teardown() }
}
