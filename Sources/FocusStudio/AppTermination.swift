import AppKit

@MainActor
enum AppTermination {
    static func request() {
        // terminate() can enter a nested AppKit run loop until the delegate's
        // asynchronous save replies. Leave the current main-queue task first
        // so the main actor can actually perform that save and reply.
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
    }
}
