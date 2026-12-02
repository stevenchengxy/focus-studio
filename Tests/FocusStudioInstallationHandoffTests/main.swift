import Foundation

/// The inventory is simulated. These tests never quit an instance or change
/// a user's Applications directory.
@main
private enum InstallationHandoffTests {
    static func main() async throws {
        try checkDestinationPaths()
        try checkReusePolicy()
        checkCanonicalProcessOwnership()
        try await checkWaiting()
        print("Installation handoff regression tests passed.")
    }

    private static let canonical = URL(fileURLWithPath: "/Applications/Focus Studio.app")
    private static let download = URL(fileURLWithPath: "/Volumes/Installer/Focus Studio.app")

    private static func checkDestinationPaths() throws {
        for path in [canonical.path, "/Applications/Other/../Focus Studio.app", canonical.path + "/"] {
            precondition(AppInstallationLaunchPolicy.isInstalled(URL(fileURLWithPath: path), at: canonical))
        }
        for path in [download.path, "/Users/me/Applications/Focus Studio.app",
                     "/private/var/folders/fixture/AppTranslocation/id/d/Focus Studio.app", "/build/debug/FocusStudio"] {
            precondition(!AppInstallationLaunchPolicy.isInstalled(URL(fileURLWithPath: path), at: canonical))
        }
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let app = fixture.appendingPathComponent("real.app")
        let linked = fixture.appendingPathComponent("link.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: app)
        precondition(AppInstallationLaunchPolicy.isInstalled(linked, at: app))
        print("PASS: canonical paths, directory flags and symlinks")
    }

    private static func checkReusePolicy() throws {
        func bundle(_ version: String, _ build: String, _ hash: String, at url: URL) throws -> InstalledApp {
            InstalledApp(url: url, release: try AppRelease(version: version, build: build), fingerprint: hash)
        }
        let source = try bundle("1.14", "10", "same", at: download)
        let installed = try bundle("1.14", "10", "same", at: canonical)
        let old = try bundle("1.9", "38", "old", at: canonical)
        let newer = try bundle("1.14", "11", "new", at: canonical)
        let conflict = try bundle("1.14", "10", "other", at: canonical)
        let cases: [(String, InstalledApp?, [InstalledApp], Bool)] = [
            ("fresh install", nil, [], false),
            ("matching download reuses installed app", installed, [installed], true),
            ("matching legacy copy needs no repair", installed, [installed, installed], true),
            ("stale idle legacy copy does not force setup", installed, [old, installed], true),
            ("older download opens newest installed app", newer, [newer, old], true),
            ("installed earlier build needs upgrade", old, [old], false),
            ("same version with conflicting contents cannot be substituted", conflict, [conflict], false),
            ("equal build conflicts elsewhere cannot be hidden", installed, [installed, conflict], false),
            ("canonical must be at least as recent as other copies", installed, [installed, newer], false),
            ("only a verified canonical app can be reused", nil, [newer], false)
        ]
        for (name, destination, inventory, expected) in cases {
            precondition(AppInstallationLaunchPolicy.canReuse(source: source, installed: destination,
                                                              copies: inventory) == expected, name)
            print("PASS: \(name)")
        }
    }

    private static func checkCanonicalProcessOwnership() {
        let start = Date()
        let later = start.addingTimeInterval(1)
        precondition(AppInstallationLaunchPolicy.installedOwner([]) == nil)
        precondition(AppInstallationLaunchPolicy.installedOwner([(20, start)]) == 20)
        precondition(AppInstallationLaunchPolicy.installedOwner([(20, start), (10, later)]) == 20)
        precondition(AppInstallationLaunchPolicy.installedOwner([(10, later), (20, start)]) == 20)
        precondition(AppInstallationLaunchPolicy.installedOwner([(20, start), (10, start)]) == 10)
        precondition(AppInstallationLaunchPolicy.installedOwner([(20, nil), (10, nil)]) == 10)
        print("PASS: even forced launches select one installed workspace regardless of inventory order")
    }

    @MainActor
    private static func checkWaiting() async throws {
        var live: [Int32] = [100]
        var reads = 0
        let handoff = AppInstallationHandoff(currentProcessID: 100, runningProcessIDs: {
            reads += 1
            return live
        }, pollInterval: .milliseconds(1))
        precondition(!handoff.hasPeers)
        try await handoff.waitForOtherCopiesToClose()
        live = [100, 101]
        precondition(handoff.hasPeers)
        let wait = Task { try await handoff.waitForOtherCopiesToClose() }
        while reads < 4 { await Task.yield() }
        live = [100, 102]
        let before = reads
        while reads == before { await Task.yield() }
        precondition(handoff.hasPeers, "Another running recorder must also finish before installation.")
        live = [100]
        try await wait.value
        print("PASS: setup waits for all open peers to finish naturally, including newcomers")
        live = [100, 103]
        let cancel = Task { try await handoff.waitForOtherCopiesToClose() }
        let firstRead = reads
        while reads == firstRead { await Task.yield() }
        cancel.cancel()
        do {
            try await cancel.value
            preconditionFailure("Cancelled install unexpectedly resumed")
        } catch is CancellationError {}
        precondition(live == [100, 103])
        print("PASS: cancelling setup leaves other running work alone")
    }
}
