import AppKit
import Foundation
import HighnoteUI
import SwiftUI

// Never activates, never shows a window, and never takes focus. Nothing here opens the microphone or talks to Music.
// It reads nothing but a song folder named with `--stored`, and writes nothing but the PNGs under the output folder.
NSApplication.shared.setActivationPolicy(.prohibited)

let usage =
    "usage: highnote-screens [--out DIR] [--only TEXT] [--sizes half,full,short] [--appearances light,dark] [--stored SONG_FOLDER [--take ID]] [--keys] [--transitions] [--bench]"

struct Size {
    let name: String
    let content: CGSize
}

let allSizes = [
    Size(name: "half", content: CGSize(width: 850, height: 872)),
    Size(name: "full", content: CGSize(width: 1500, height: 872)),
    Size(name: "short", content: CGSize(width: 850, height: 492)),
]
let allAppearances: [(name: String, appearance: NSAppearance.Name)] = [
    ("light", .aqua), ("dark", .darkAqua),
]

var out = "tmp/screenshots/latest"
var only: String?
var sizeNames = allSizes.map(\.name)
var appearanceNames = allAppearances.map(\.name)
var checksKeys = false
var checksTransitions = false
var runsBench = false
var storedFolder: String?
var storedTake: String?

var arguments = CommandLine.arguments.dropFirst()
while let flag = arguments.popFirst() {
    func value() -> String {
        guard let next = arguments.popFirst() else {
            print(usage)
            exit(2)
        }
        return next
    }
    switch flag {
    case "--out": out = value()
    case "--only": only = value()
    case "--sizes": sizeNames = value().split(separator: ",").map(String.init)
    case "--appearances": appearanceNames = value().split(separator: ",").map(String.init)
    case "--stored": storedFolder = value()
    case "--take": storedTake = value()
    case "--keys": checksKeys = true
    case "--transitions": checksTransitions = true
    case "--bench": runsBench = true
    default:
        print(usage)
        exit(2)
    }
}

if storedTake != nil && storedFolder == nil {
    print(usage)
    exit(2)
}

if runsBench {
    // Timing only: it draws nothing. A release build exits 1 when the median is over the budget; a debug build prints
    // its numbers and exits 0.
    exit(Bench.run() ? 0 : 1)
}

if checksTransitions || checksKeys {
    var passed = true
    if checksTransitions {
        let ok = Transitions.runAll()
        print(ok ? "transitions: all passed" : "transitions: failures")
        passed = passed && ok
    }
    if checksKeys {
        let ok = KeyChecks.run()
        print(ok ? "keys: all passed" : "keys: failures")
        passed = passed && ok
    }
    exit(passed ? 0 : 1)
}

let sizes = allSizes.filter { sizeNames.contains($0.name) }
let appearances = allAppearances.filter { appearanceNames.contains($0.name) }
let pool: [ScreenState]
if let storedFolder {
    do {
        pool = try Stored.states(folder: URL(fileURLWithPath: storedFolder, isDirectory: true), take: storedTake)
    } catch {
        print("stored: \(error)")
        exit(2)
    }
} else {
    pool = States.all
}
let states = pool.filter { only == nil || $0.name.contains(only!) }
guard !sizes.isEmpty, !appearances.isEmpty, !states.isEmpty else {
    print("nothing to render. \(usage)")
    exit(2)
}

let root = URL(fileURLWithPath: out, isDirectory: true)
var files = 0
var failures = 0

for appearance in appearances {
    for size in sizes {
        var tiles: [(name: String, image: NSBitmapImageRep)] = []
        for state in states where !state.halfOnly || size.name == "half" {
            let url = root.appending(path: "\(appearance.name)/\(size.name)/\(state.name).png")
            do {
                // The pool drains each render's AppKit objects now, since nothing here runs an app event loop to do
                // it between renders.
                try autoreleasepool {
                    let screen = state.build()
                    let rep: NSBitmapImageRep
                    if state.timingPanel {
                        let panel = TimingPanel(source: screen)
                        rep = try capture(panel, size: naturalSize(of: panel), appearance: appearance.appearance)
                    } else {
                        rep = try capture(
                            HighnoteWindow(source: screen), size: size.content, appearance: appearance.appearance)
                    }
                    if isFlat(rep) { throw RenderError.blank(state.name) }
                    try writePNG(rep, to: url)
                    if let small = quarterScale(rep) { tiles.append((state.name, small)) }
                }
                files += 1
                print(url.path)
            } catch {
                print("FAIL \(appearance.name)/\(size.name)/\(state.name): \(error)")
                failures += 1
            }
        }
        if let sheet = contactSheet(tiles) {
            let url = root.appending(path: "sheet-\(appearance.name)-\(size.name).png")
            do {
                try writePNG(sheet, to: url)
                files += 1
                print(url.path)
            } catch {
                print("FAIL \(url.lastPathComponent): \(error)")
                failures += 1
            }
        }
    }
}

print("\(files) files, \(failures) failures")
exit(failures == 0 ? 0 : 1)
