import Foundation
import Testing

@testable import HighnoteCore

@Suite struct OctaveFoldTests {
    /// A singer an octave under the song for 215 s, with a wobble, who drifts 7 semitones lower for a quarter of the
    /// song, drops 5% of the readings, and holds the last note through the song's 10 s rest.
    private static func singer(seed: UInt64) -> [PitchPoint] {
        var random = SeededRandom(seed: seed)
        let count = Int(215 / readingStep)
        var drift = false
        return (0..<count).map { k in
            let time = Double(k) * readingStep
            if k % 47 == 0 { drift = random.unit() < 0.25 }
            guard random.unit() >= 0.05 else { return PitchPoint(time: time, midi: nil) }
            let note = (wholeSongMelody(time) ?? testMelody(119.99)) - 12
            return PitchPoint(time: time, midi: note + 0.3 * sin(time * 3) - (drift ? 7 : 0))
        }
    }

    @Test func displayFoldMatchesTheGraderOnAWholeSong() {
        let singer = Self.singer(seed: 7)
        let line = VoicedLine(wholeSongTarget())
        let matches = BandTrace.matches(singer, target: line)
        let shifts = BandTrace.shifts(singer, matches: matches)
        #expect(singer.count > 40_000)

        var matched = 0
        var held = 0.0
        var gapReadings = 0
        for (index, reading) in singer.enumerated() {
            if let match = matches[index], let midi = reading.midi {
                matched += 1
                let target = line.midis[match.target]
                let folded = TakeScorer.fold((midi - target) * 100) / 100
                #expect(abs(midi + match.shift - target - folded) < 1e-9)
                // A reading in tune is drawn in the octave it matched in. One that isn't may be held in the octave
                // before it for a quarter second (`BandTrace.shiftHoldSeconds`), so a dip between notes doesn't spike.
                if match.inside { #expect(shifts[index] == match.shift) }
                held = shifts[index] ?? held
            } else if reading.midi != nil {
                // No song reading beside it: the last shift carries on.
                #expect(shifts[index] == held)
                if reading.time > 120.05, reading.time < 129.95 {
                    gapReadings += 1
                    #expect(held != 0)
                }
            } else {
                #expect(shifts[index] == nil)
            }
        }
        #expect(matched > 30_000)
        #expect(gapReadings > 1_500)
    }

    @Test func aReadingExactlySixSemitonesOffFoldsTheWayTheGraderFoldsIt() {
        let target = VoicedLine([PitchPoint(time: 10, midi: 66)])
        // The grader folds -600 cents to -600 and +600 to -600, so the display moves the first not at all and the
        // second a whole octave down.
        let below = BandTrace.matches([PitchPoint(time: 10, midi: 60)], target: target)
        #expect(below[0]?.shift == 0)
        #expect(TakeScorer.fold(-600) == -600)
        let above = BandTrace.matches([PitchPoint(time: 10, midi: 72)], target: target)
        #expect(above[0]?.shift == -12)
        #expect(TakeScorer.fold(600) == -600)
    }

    @Test func insideTheBandCountsWhatTheGraderCountsInTune() throws {
        let entries = SyncedLyrics.parse(try Fixture.text("made_up_song.lrc")).entries
        let sections = SongSections.sections(from: SongSections.lineWindows(entries, duration: 215))
        #expect(sections.count == 10)

        let singer = Self.singer(seed: 11)
        let target = wholeSongTarget()
        let record = TakeRecord(
            id: UUID(), date: Date(timeIntervalSince1970: 1_800_000_000), kind: .fullRun(from: 0),
            track: TrackInfo(title: "Lantern Weather", artist: "The Placeholder Band", album: "", duration: 215, persistentID: nil),
            clock: SongClock(anchorTapHost: 1000, anchorSong: 0), songStart: 0, songEnd: 215, inputLatency: 0.004,
            outputLatency: 0.16, singer: singer.map { SongPoint(song: $0.time, midi: $0.midi) },
            target: target.map { SongPoint(song: $0.time, midi: $0.midi) })
        let matches = BandTrace.matches(singer, target: VoicedLine(target))

        var graded = 0
        var insideTotal = 0
        var pairsTotal = 0
        for section in sections {
            guard case .graded(let grade) = TakeScorer.outcome(section, record: record) else { continue }
            graded += 1
            var inside = 0
            for (index, reading) in singer.enumerated() {
                guard section.lines.contains(where: { $0.start <= reading.time && reading.time < $0.end }) else { continue }
                if matches[index]?.inside == true { inside += 1 }
            }
            #expect(inside == Int((grade.inTune * Double(grade.pairs)).rounded()), "part \(section.id)")
            insideTotal += inside
            pairsTotal += grade.pairs
        }
        #expect(graded >= 8)
        // The singer is inside for most readings and outside for the drifting quarter, so neither count is trivial.
        #expect(insideTotal > pairsTotal / 2 && insideTotal < pairsTotal * 9 / 10)
    }
}
