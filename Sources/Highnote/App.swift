import AppKit
import HighnoteUI
import SwiftUI

@main
struct HighnoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Highnote", id: "main") {
            HighnoteWindow(source: delegate.session)
                .frame(minWidth: 820, minHeight: 480)
        }
        .defaultSize(width: 1100, height: 640)
        .commands { HighnoteCommands(source: delegate.session) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let session = SingSession()

    func applicationDidFinishLaunching(_ notification: Notification) {
        session.start()
    }

    /// A take in progress ends, and Music pauses, before the app quits, so the song never plays on without a
    /// listener. Quitting while a take is still getting Music ready asks it to stop and unwind.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let takes = session.takes
        switch takes.phase {
        case .idle:
            return .terminateNow
        case .waitingForPermission, .preparing, .running, .finishing:
            Task {
                if takes.phase == .running || takes.phase == .finishing {
                    await takes.stopNow()
                } else {
                    takes.requestStop()
                }
                // The take is over once the controller is idle again. A permission prompt that nobody answers
                // can't hold the quit for long.
                for _ in 0..<200 where takes.phase != .idle {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
