import AppKit
import Darwin

/// AppKit spins a nested event loop when a delegate returns .terminateLater.
/// Trigger Quit from a Swift task as the update button does and prove that
/// AppKit can still run the main-actor cleanup which supplies its reply.
@MainActor
private final class RestartAppDelegate: NSObject, NSApplicationDelegate {
    private let refuseFirstAttempt: Bool
    private var requests = 0
    private var completedSave = false

    init(refuseFirstAttempt: Bool) {
        self.refuseFirstAttempt = refuseFirstAttempt
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        requestRestart()
    }

    private func requestRestart() {
        Task { @MainActor in
            AppTermination.request()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        requests += 1
        if refuseFirstAttempt && requests == 1 {
            // A user who finishes their current work can retry in the same process.
            requestRestart()
            return .terminateCancel
        }
        Task { @MainActor in
            await Task.yield()
            completedSave = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        precondition(completedSave && requests == (refuseFirstAttempt ? 2 : 1))
        print("PASS: deferred AppKit termination completed in \(requests) attempt(s).")
    }
}

@main
private enum RestartApp {
    @MainActor static func main() {
        // A stalled main dispatch queue cannot drive its own timeout.
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
            FileHandle.standardError.write(Data("AppKit restart timed out awaiting a termination reply.\n".utf8))
            _exit(1)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let delegate = RestartAppDelegate(refuseFirstAttempt: CommandLine.arguments.contains("--refuse-first"))
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
