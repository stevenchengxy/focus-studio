import Foundation

/// Installation decisions use the verified bundles and the actual running
/// processes, so a download can return to an existing workspace without
/// replacing it or interrupting a recording.
enum AppInstallationLaunchPolicy {
    static func isInstalled(_ url: URL, at destination: URL) -> Bool {
        url.standardizedFileURL.resolvingSymlinksInPath().path
            == destination.standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func canReuse(source: InstalledApp, installed: InstalledApp?, copies: [InstalledApp]) -> Bool {
        guard let installed, installed.release >= source.release,
              installed.release != source.release || installed.fingerprint == source.fingerprint else { return false }
        return copies.allSatisfy {
            $0.release < installed.release || ($0.release == installed.release && $0.fingerprint == installed.fingerprint)
        }
    }

    /// Launch Services clients can explicitly force a second process at the
    /// installed path. Both processes must agree which one owns the workspace.
    static func installedOwner(_ instances: [(pid: Int32, launched: Date?)]) -> Int32? {
        instances.min {
            let first = $0.launched ?? .distantPast
            let second = $1.launched ?? .distantPast
            return first == second ? $0.pid < $1.pid : first < second
        }?.pid
    }
}

@MainActor
struct AppInstallationHandoff {
    let currentProcessID: Int32
    let runningProcessIDs: () -> [Int32]
    var pollInterval: Duration = .milliseconds(250)

    var hasPeers: Bool { runningProcessIDs().contains { $0 != currentProcessID } }

    /// A running editor, recorder or export belongs to the other process.
    /// Wait for the user to finish naturally, including peers opened meanwhile.
    func waitForOtherCopiesToClose() async throws {
        while hasPeers {
            try await Task.sleep(for: pollInterval)
        }
        try Task.checkCancellation()
    }
}
