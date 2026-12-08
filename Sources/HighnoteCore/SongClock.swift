import Foundation

/// One reading of a take's pitch line in song time. It encodes as `[song, midi]`, with null for an unvoiced
/// reading, the way a session trace stores points.
public struct SongPoint: Codable, Sendable, Equatable {
    public var song: Double
    public var midi: Double?

    public init(song: Double, midi: Double?) {
        self.song = song
        self.midi = midi
    }

    public init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        song = try container.decode(Double.self)
        midi = try container.decodeNil() ? nil : container.decode(Double.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode((song * 1e4).rounded() / 1e4)
        if let midi {
            try container.encode((midi * 1e3).rounded() / 1e3)
        } else {
            try container.encodeNil()
        }
    }
}

/// Where in the song each moment of a take falls. It pairs the song position Music reported while paused with
/// the host time of the first tap sample after `play`, so it lives in the tap's frame: the host time at which
/// the tap's input saw the audio, before the output device delayed it on its way to the ear.
///
/// Target readings are stamped in that frame already. A singer reading is stamped when the mic captured it, and
/// the voice left the mouth `inputLatency` earlier. The singer was hearing the song `outputLatency` after the
/// tap saw it, so a voice that matches the song at tap time `h` is captured at `h + outputLatency + inputLatency`.
/// Mapping a singer reading back subtracts both.
public struct SongClock: Codable, Sendable, Equatable {
    public var anchorTapHost: Double
    public var anchorSong: Double

    public init(anchorTapHost: Double, anchorSong: Double) {
        self.anchorTapHost = anchorTapHost
        self.anchorSong = anchorSong
    }

    public func song(tapHost: Double) -> Double {
        anchorSong + (tapHost - anchorTapHost)
    }

    public func tapHost(song: Double) -> Double {
        anchorTapHost + (song - anchorSong)
    }

    public func song(singerHost: Double, inputLatency: Double, outputLatency: Double) -> Double {
        song(tapHost: singerHost - inputLatency - outputLatency)
    }

    /// The song position the listener is hearing at `now`.
    public func heardSong(now: Double, outputLatency: Double) -> Double {
        song(tapHost: now - outputLatency)
    }
}
