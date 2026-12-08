import AppKit
import HighnoteCore
import HighnoteUI
import SwiftUI

/// A key the renderer sends into its own offscreen window.
struct Key {
    var name: String
    var characters: String
    var code: UInt16
    var flags: NSEvent.ModifierFlags = []

    static let space = Key(name: "Space", characters: " ", code: 49)
    static let `return` = Key(name: "Return", characters: "\r", code: 36)
    static let down = Key(
        name: "Down", characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), code: 125, flags: [.numericPad, .function])
}

extension OffscreenWindow {
    /// Sends the key down and up to the window, as the system would, and lets the view react.
    func press(_ key: Key) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard
                let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: key.flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false,
                    keyCode: key.code)
            else { continue }
            window.sendEvent(event)
        }
        settle(passes: 4)
    }
}

/// One keyboard check: the keys, in order, sent to one state, and the actions the screen should have been asked for.
struct KeyCheck {
    var state: String
    var note = ""
    var keys: [Key]
    /// Changes the built state before the keys are sent.
    var configure: (@MainActor (FixtureScreen) -> Void)?
    var expected: @MainActor (FixtureScreen) -> [String]
}

@MainActor
enum KeyChecks {
    /// The rows of the keyboard rule: Space presses the run button that is showing, Return presses the default
    /// action, and Down moves through the parts.
    static var all: [KeyCheck] {
        func practiceOrder(_ screen: FixtureScreen) -> [Int] {
            screen.report.map { TakeReport.practiceOrder($0.rows).map(\.id) } ?? []
        }
        return [
            KeyCheck(state: "idle-nothing-learned", keys: [.space]) { _ in ["startTake"] },
            KeyCheck(state: "idle-model-loading", note: "no take can start", keys: [.space]) { _ in [] },
            KeyCheck(state: "report-stopped-run", note: "list focused", keys: [.space, .return]) {
                ["startTake", "retry \(practiceOrder($0)[0])"]
            },
            KeyCheck(state: "report-stopped-run", keys: [.down, .return]) { ["retry \(practiceOrder($0)[1])"] },
            KeyCheck(state: "take-inside", keys: [.space]) { _ in ["stopTake"] },
            KeyCheck(state: "learning-mid", keys: [.space]) { _ in ["stopTake"] },
            KeyCheck(state: "take-preparing", note: "no run button", keys: [.space]) { _ in [] },
            KeyCheck(
                state: "report-stopped-run", note: "no take can start", keys: [.space, .return],
                configure: { $0.pitchModelReady = false }
            ) { _ in [] },
            KeyCheck(
                state: "take-inside", note: "finishing, no run button", keys: [.space],
                configure: { $0.phase = .finishing }
            ) { _ in [] },
        ]
    }

    /// Runs every check at the half size in the dark appearance. Returns whether all passed.
    static func run() -> Bool {
        var passed = true
        for check in all {
            guard let state = States.all.first(where: { $0.name == check.state }) else {
                print("FAIL \(check.state): no such state")
                passed = false
                continue
            }
            let screen = state.build()
            check.configure?(screen)
            let offscreen = OffscreenWindow(
                HighnoteWindow(source: screen), size: CGSize(width: 850, height: 872), appearance: .darkAqua)
            offscreen.settle()
            for key in check.keys { offscreen.press(key) }
            offscreen.close()
            let expected = check.expected(screen)
            let ok = screen.actions == expected
            passed = passed && ok
            let keys = check.keys.map(\.name).joined(separator: ", ")
            let note = check.note.isEmpty ? "" : " (\(check.note))"
            print("\(ok ? "PASS" : "FAIL") \(check.state)\(note): \(keys) -> \(screen.actions), expected \(expected)")
        }
        return passed
    }
}
