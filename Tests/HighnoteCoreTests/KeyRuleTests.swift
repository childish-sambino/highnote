import Foundation
import Testing

@testable import HighnoteCore

@Suite struct KeyRuleTests {
    @Test func spaceFollowsTheRun() {
        let phases: [TakePhase] = [.idle, .waitingForPermission, .preparing, .running, .finishing]
        for canStart in [true, false] {
            for phase in phases {
                let rule = KeyRule.runButton(phase: phase, canStart: canStart)
                switch phase {
                case .idle:
                    #expect(rule?.button == .startTake, "idle, canStart \(canStart)")
                    #expect(rule?.enabled == canStart, "idle, canStart \(canStart)")
                case .running:
                    #expect(rule?.button == .stop, "running, canStart \(canStart)")
                    #expect(rule?.enabled == true, "running, canStart \(canStart)")
                case .waitingForPermission, .preparing, .finishing:
                    #expect(rule == nil, "\(phase), canStart \(canStart)")
                }
            }
        }
    }

    @Test func screenKindFollowsTheRun() {
        let listen = RunPurpose.listen(SongSpan(0, 215))
        let take = RunPurpose.take(.fullRun(from: 0))
        #expect(ScreenKind.of(phase: .preparing, purpose: listen, listening: false, hasReport: false) == .learning)
        #expect(ScreenKind.of(phase: .running, purpose: listen, listening: false, hasReport: true) == .learning)
        #expect(ScreenKind.of(phase: .preparing, purpose: take, listening: false, hasReport: false) == .idle)
        #expect(ScreenKind.of(phase: .preparing, purpose: take, listening: false, hasReport: true) == .report)
        #expect(ScreenKind.of(phase: .running, purpose: take, listening: true, hasReport: true) == .take)
        #expect(ScreenKind.of(phase: .finishing, purpose: take, listening: true, hasReport: true) == .take)
        #expect(ScreenKind.of(phase: .idle, purpose: nil, listening: true, hasReport: true) == .listeningAtLaunch)
        #expect(ScreenKind.of(phase: .idle, purpose: nil, listening: false, hasReport: true) == .report)
        #expect(ScreenKind.of(phase: .idle, purpose: nil, listening: false, hasReport: false) == .idle)
        #expect(ScreenKind.learning.isStage && ScreenKind.take.isStage && ScreenKind.listeningAtLaunch.isStage)
        #expect(!ScreenKind.idle.isStage && !ScreenKind.report.isStage)
    }

    @Test func finishLearningNeedsAnIdleWindowAndATakeThatCanStart() {
        // The idle screen also shows while Music is being readied, so the phase matters as well as `canStart`.
        for phase in [TakePhase.idle, .waitingForPermission, .preparing, .running, .finishing] {
            #expect(KeyRule.canFinishLearning(phase: phase, canStart: true) == (phase == .idle), "\(phase)")
            #expect(!KeyRule.canFinishLearning(phase: phase, canStart: false), "\(phase)")
        }
    }

    @Test func practiceNeedsAnIdleWindowAndTheReportsSong() {
        let song = TrackInfo(title: "A", artist: "B", album: "C", duration: 100, persistentID: "ONE")
        let other = TrackInfo(title: "D", artist: "E", album: "F", duration: 100, persistentID: "TWO")
        #expect(KeyRule.canPractice(phase: .idle, canStart: true, nowPlaying: song, reportTrack: song))
        #expect(!KeyRule.canPractice(phase: .idle, canStart: false, nowPlaying: song, reportTrack: song))
        #expect(!KeyRule.canPractice(phase: .preparing, canStart: true, nowPlaying: song, reportTrack: song))
        #expect(!KeyRule.canPractice(phase: .idle, canStart: true, nowPlaying: other, reportTrack: song))
        #expect(!KeyRule.canPractice(phase: .idle, canStart: true, nowPlaying: nil, reportTrack: song))
    }

    @Test func singNowInsteadIsOfferedOnlyDuringAWholeSongListenThatRuns() {
        let whole = RunPurpose.listen(SongSpan(0, 215))
        let rest = RunPurpose.listen(SongSpan(100, 214))
        let take = RunPurpose.take(.fullRun(from: 0))
        for phase in [TakePhase.idle, .waitingForPermission, .preparing, .running, .finishing] {
            #expect(KeyRule.canSingNowInstead(phase: phase, purpose: whole, duration: 215) == (phase == .running), "\(phase)")
            #expect(!KeyRule.canSingNowInstead(phase: phase, purpose: rest, duration: 215), "finishing listen, \(phase)")
            #expect(!KeyRule.canSingNowInstead(phase: phase, purpose: take, duration: 215), "take, \(phase)")
            #expect(!KeyRule.canSingNowInstead(phase: phase, purpose: nil, duration: 215), "no run, \(phase)")
        }
        // Without the song's length a running listen is taken for a whole-song one.
        #expect(KeyRule.canSingNowInstead(phase: .running, purpose: whole, duration: nil))
    }
}
