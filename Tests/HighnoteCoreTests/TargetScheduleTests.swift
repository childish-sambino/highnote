import Testing

@testable import HighnoteCore

@Suite struct TargetScheduleTests {
    @Test func everyFrameOnceAtLeast150MillisecondsBehind() {
        var schedule = TargetSchedule()
        var published: [Int64] = []
        var end: Int64 = 20_320
        for step in [0, 800, 960, 640, 0, 1120, 160, 800, 3200] as [Int64] {
            end += step
            let frames = schedule.framesToPublish(windowEnd: end)
            for (frame, center) in frames {
                #expect(center <= end - 2400, "center \(center) is less than 150 ms behind end \(end)")
                #expect(center == end - 20_320 + Int64(frame) * 160)
            }
            published += frames.map(\.center)
        }
        #expect(published == Array(stride(from: Int64(0), through: end - 2400, by: 160)))
    }

    @Test func noFramesBeforeTheSegment() {
        var schedule = TargetSchedule()
        let frames = schedule.framesToPublish(windowEnd: 3200)
        #expect(frames.map(\.center) == [0, 160, 320, 480, 640, 800])
    }

    @Test func stallSkipsUnreadableFramesWithoutRepeats() {
        var schedule = TargetSchedule()
        let first = schedule.framesToPublish(windowEnd: 40_000)
        #expect(first.last?.center == 37_600)
        let second = schedule.framesToPublish(windowEnd: 80_000)
        #expect(second.first?.center == 59_680)
        #expect(second.last?.center == 77_600)
        #expect(second.count == 113)
    }
}
