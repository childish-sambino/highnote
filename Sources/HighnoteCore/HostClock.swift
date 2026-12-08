import CoreAudio
import Foundation

/// The Core Audio host clock in seconds, the one timeline the mic, the tap, and the display share.
public enum HostClock {
    public static func seconds(hostTime: UInt64) -> Double {
        Double(AudioConvertHostTimeToNanos(hostTime)) / 1e9
    }

    public static func now() -> Double {
        seconds(hostTime: AudioGetCurrentHostTime())
    }

    /// The timestamp's host time, or the current time when the timestamp doesn't carry one.
    public static func seconds(_ timestamp: UnsafePointer<AudioTimeStamp>) -> Double {
        if timestamp.pointee.mFlags.contains(.hostTimeValid) {
            return seconds(hostTime: timestamp.pointee.mHostTime)
        }
        return now()
    }
}
