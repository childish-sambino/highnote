import AppKit
import HighnoteCore
import HighnoteUI
import SwiftUI

/// Runs one window through idle, a running take, and idle again, which no fresh-window render does, and checks the
/// ground each time: the stage is Ink whatever the system looks like, and the desk follows the system.
@MainActor
enum Transitions {
    private static let size = CGSize(width: 850, height: 872)

    /// The brightness of the window's ground, sampled away from every control and line of text.
    private static func ground(_ offscreen: OffscreenWindow) throws -> Double {
        let rep = try offscreen.capture()
        guard let color = rep.colorAt(x: 40, y: rep.pixelsHigh * 2 / 3)?.usingColorSpace(.deviceRGB) else {
            throw RenderError.noImage
        }
        return Double(color.brightnessComponent)
    }

    private static func startTake(_ screen: FixtureScreen) {
        screen.phase = .running
        screen.purpose = .take(.fullRun(from: 0))
        screen.runTrack = Fixtures.lantern
        screen.heardSong = 45
        screen.listening = true
    }

    private static func stopTake(_ screen: FixtureScreen) {
        screen.phase = .idle
        screen.purpose = nil
        screen.runTrack = nil
        screen.heardSong = nil
        screen.listening = false
    }

    /// Runs the walk under the given system appearance. `expectsLight` says, for idle, take, idle, whether the
    /// ground is light.
    private static func run(system: NSAppearance.Name, expectsLight: [Bool]) throws -> Bool {
        NSApplication.shared.appearance = NSAppearance(named: system)
        defer { NSApplication.shared.appearance = nil }
        let screen = States.idleNothingLearned()
        let offscreen = OffscreenWindow(HighnoteWindow(source: screen), size: size, appearance: nil)
        defer { offscreen.close() }
        offscreen.settle()

        var seen: [Double] = [try ground(offscreen)]
        startTake(screen)
        offscreen.settle()
        seen.append(try ground(offscreen))
        let darkTitleBar = offscreen.window.appearance?.name == .darkAqua
        stopTake(screen)
        offscreen.settle()
        seen.append(try ground(offscreen))

        let light = seen.map { $0 > 0.5 }
        let restored = offscreen.window.appearance == nil
        let ok = light == expectsLight && restored && darkTitleBar
        let names = ["idle", "take", "idle"]
        let steps = zip(names, seen).map { "\($0) \(String(format: "%.2f", $1))" }.joined(separator: ", ")
        print("\(ok ? "PASS" : "FAIL") \(system == .aqua ? "light" : "dark") system: \(steps); window appearance \(darkTitleBar ? "dark on the stage" : "not dark on the stage"), \(restored ? "restored" : "left set") after")
        return ok
    }

    static func runAll() -> Bool {
        do {
            let light = try run(system: .aqua, expectsLight: [true, false, true])
            let dark = try run(system: .darkAqua, expectsLight: [false, false, false])
            return light && dark
        } catch {
            print("FAIL transitions: \(error)")
            return false
        }
    }
}
