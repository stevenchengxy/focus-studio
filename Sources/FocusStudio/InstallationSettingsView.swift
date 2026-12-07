import AppKit
import FocusStudioAutomation
import SwiftUI

@MainActor
final class AppInstallationCoordinator: ObservableObject {
    static let shared = AppInstallationCoordinator()
    enum LaunchState { case checking, needsSetup, ready }
    @Published private(set) var launchState: LaunchState = .checking
    @Published private(set) var current: InstalledApp?
    @Published private(set) var installed: InstalledApp?
    @Published private(set) var discovered: [InstalledApp] = []
    @Published private(set) var isWorking = false
    @Published var errorMessage: String?
    @Published private(set) var statusMessage: String?
    @Published private(set) var backupPath: String?
    @Published private(set) var waitingForOtherCopies = false
    @Published private(set) var showsCompletion = false
    private var waitTask: Task<Void, Error>?
    private var mustRepairIdenticalCopy = false
    private var refreshGeneration: UInt64 = 0
    private var preparation: Task<Void, Never>?

    var isCanonical: Bool { AppInstallationLaunchPolicy.isInstalled(Bundle.main.bundleURL, at: AppInstaller.canonicalURL) }
    var hasNewerInstalledCopy: Bool {
        guard let current else { return false }
        return discovered.contains { $0.release > current.release }
    }
    var canInstallCurrent: Bool {
        guard !isCanonical, current != nil else { return false }
        return !hasNewerInstalledCopy && !hasConflictingBuild
    }
    var hasConflictingBuild: Bool {
        guard let current else { return false }
        return discovered.contains { $0.release == current.release && $0.fingerprint != current.fingerprint }
    }
    var primaryActionTitle: String {
        if isCanonical { return "Continue with this copy" }
        if let current, AppInstallationLaunchPolicy.canReuse(source: current, installed: installed, copies: discovered), !mustRepairIdenticalCopy { return "Open Focus Studio" }
        return discovered.isEmpty ? "Install and open" : "Update and open"
    }
    var canPerformPrimaryAction: Bool {
        !hasConflictingBuild && (isCanonical || installed != nil || canInstallCurrent || hasNewerInstalledCopy)
    }

    nonisolated private static func installer() -> AppInstaller {
        AppInstaller(isRunning: { target in
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.local.focusstudio").contains {
                !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path
            }
        }, prepareVerifiedCopy: { candidate, source in
            // Only a copy of this already-running app, after the user explicitly
            // chose Install. External CLI sources keep their quarantine metadata.
            guard source.url.resolvingSymlinksInPath().path == Bundle.main.bundleURL.resolvingSymlinksInPath().path else { return }
            try AppInstaller.prepareVerifiedSelfCopyForLaunch(candidate)
        })
    }

    private static func runningCopies() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.local.focusstudio")
            .filter { !$0.isTerminated }
    }

    private var handoff: AppInstallationHandoff {
        AppInstallationHandoff(currentProcessID: ProcessInfo.processInfo.processIdentifier,
                               runningProcessIDs: { Self.runningCopies().map(\.processIdentifier) })
    }

    func prepareForLaunch() async {
        if let preparation { await preparation.value; return }
        let task = Task { @MainActor in
            let source = Bundle.main.bundleURL
            guard source.pathExtension == "app" else { launchState = .ready; return }
            let environment = ProcessInfo.processInfo.environment
            let sender = environment["FOCUS_STUDIO_INSTALL_HANDOFF_PID"].flatMap(Int32.init)
            if isCanonical {
                let currentProcess = NSRunningApplication.current
                let running = Self.runningCopies()
                let installedCopies = running.filter { app in
                    app.bundleURL.map { AppInstallationLaunchPolicy.isInstalled($0, at: AppInstaller.canonicalURL) } == true
                }
                let ownerPID = AppInstallationLaunchPolicy.installedOwner(
                    (installedCopies + [currentProcess]).map { ($0.processIdentifier, $0.launchDate) }
                )
                if ownerPID != currentProcess.processIdentifier,
                   let owner = installedCopies.first(where: { $0.processIdentifier == ownerPID }) {
                    owner.activate(options: [.activateAllWindows])
                    AppTermination.request()
                    return
                }
                // A handed-off installer owns no workspace or control server.
                // The installed app can show its library immediately. Idle
                // bundles on disk are dealt with by install, not at each launch.
                let peers = running.filter {
                    guard $0.processIdentifier != currentProcess.processIdentifier else { return false }
                    let isSource = $0.processIdentifier == sender && $0.bundleURL.map {
                        !AppInstallationLaunchPolicy.isInstalled($0, at: AppInstaller.canonicalURL)
                    } == true
                    return !isSource
                }
                if peers.isEmpty {
                    showsCompletion = environment["FOCUS_STUDIO_DID_INSTALL"] == "1"
                    launchState = .ready
                    if let sender, environment["FOCUS_STUDIO_FINISH_INSTALL_CLEANUP"] == "1" {
                        Task { await finishCleanup(after: sender) }
                    }
                    return
                }
            } else if sender != nil {
                // Launch Services returned a translocated target. Its caller
                // will display the error; never send it back into setup again.
                AppTermination.request()
                return
            }
            await refresh()
            if !isCanonical, errorMessage == nil, let current,
               AppInstallationLaunchPolicy.canReuse(source: current, installed: installed, copies: discovered) {
                do {
                    try await openCanonicalApplication()
                    AppTermination.request()
                    return
                } catch {
                    // If an identical preexisting target was translocated, the
                    // primary action can repair the verified copy explicitly.
                    mustRepairIdenticalCopy = installed?.fingerprint == current.fingerprint
                    report(error)
                }
            }
            launchState = .needsSetup
            resumeInstalledWorkspaceIfPossible()
        }
        preparation = task
        await task.value
    }

    func resumeInstalledWorkspaceIfPossible() {
        if launchState == .needsSetup, isCanonical, !isWorking, !handoff.hasPeers {
            launchState = .ready
        }
    }

    private func finishCleanup(after sender: Int32) async {
        // When installation moved a legacy copy from ~/Applications, its
        // source can be archived only after its process exits. This work must
        // never bring the installation screen back over the user's library.
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while Self.runningCopies().contains(where: { $0.processIdentifier == sender }) {
            guard ContinuousClock.now < deadline else { return }
            try? await Task.sleep(for: .milliseconds(150))
        }
        do {
            let result = try await Task.detached { try Self.installer().install(from: AppInstaller.canonicalURL) }.value
            if let backup = result.backupURL { backupPath = backup.deletingLastPathComponent().path }
        } catch { report(error) }
    }

    func dismissCompletion() { showsCompletion = false }

    func cancelWait() { waitTask?.cancel() }

    func refresh() async {
        guard !isWorking else { return }
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let source = Bundle.main.bundleURL
        let result = await Task.detached { () -> (InstalledApp?, InstalledApp?, [InstalledApp], Error?) in
            let installer = Self.installer()
            let current = try? installer.inspect(source)
            do {
                let copies = try installer.discoverInstalledApps(excluding: source)
                let installed = source.standardizedFileURL.path == AppInstaller.canonicalURL.path
                    ? current : copies.first { $0.url.standardizedFileURL.path == AppInstaller.canonicalURL.path }
                return (current, installed, copies, nil)
            } catch { return (current, nil, [], error) }
        }.value
        guard !isWorking, generation == refreshGeneration else { return }
        current = result.0
        installed = result.1
        discovered = result.2
        if let error = result.3 { report(error) }
        else if current == nil && source.pathExtension == "app" {
            errorMessage = L10n.tr("The app signature could not be verified. Download a fresh copy from a trusted source.")
        } else { errorMessage = nil }
    }

    /// One explicit action handles first install, upgrade and opening an existing
    /// newer copy. No library, recording or control server starts in this copy
    /// until the startup decision has finished.
    func performPrimaryAction(isBusyNow: @escaping @MainActor () -> Bool) async {
        guard !isWorking else { return }
        guard !isBusyNow() else { reportBusy(); return }
        isWorking = true
        refreshGeneration &+= 1
        errorMessage = nil
        statusMessage = "Checking installed versions…"
        defer { isWorking = false }
        do {
            let sourceURL = Bundle.main.bundleURL
            let inventory = try await Task.detached { () -> (InstalledApp, [InstalledApp]) in
                let installer = Self.installer()
                return (try installer.inspect(sourceURL), try installer.discoverInstalledApps(excluding: sourceURL))
            }.value
            current = inventory.0
            discovered = inventory.1
            installed = isCanonical ? current : discovered.first { AppInstallationLaunchPolicy.isInstalled($0.url, at: AppInstaller.canonicalURL) }
            if !isCanonical, !mustRepairIdenticalCopy,
               AppInstallationLaunchPolicy.canReuse(source: inventory.0, installed: installed, copies: inventory.1) {
                statusMessage = "Opening installed copy…"
                try await openCanonicalApplication()
                isWorking = false
                AppTermination.request()
                return
            }
            let newest = ([inventory.0] + inventory.1).max { $0.release < $1.release }!
            if isCanonical && newest.release > inventory.0.release {
                throw AppInstallationError(key: "Open the newer Focus Studio copy to complete this update.", detail: newest.url.path)
            }
            guard !hasConflictingBuild else {
                throw AppInstallationError(key: "This version and build are already installed with different contents. Use a newer build to update.")
            }
            if handoff.hasPeers {
                waitingForOtherCopies = true
                let task = Task { try await handoff.waitForOtherCopiesToClose() }
                waitTask = task
                defer { waitingForOtherCopies = false; waitTask = nil }
                try await task.value
            }
            guard !isBusyNow() else { throw busyError }
            statusMessage = "Installing…"
            let repair = mustRepairIdenticalCopy && installed?.fingerprint == inventory.0.fingerprint
            let installSource = inventory.0.release == newest.release ? sourceURL : newest.url
            let result = try await Task.detached {
                try Self.installer().install(from: installSource, preservingRunningSource: sourceURL,
                                             reinstallIdenticalCopy: repair)
            }.value
            installed = result.app
            backupPath = result.backupURL?.deletingLastPathComponent().path
            if isCanonical {
                launchState = .ready
                statusMessage = nil
                return
            }
            guard !isBusyNow() else { throw busyError }
            statusMessage = "Opening installed copy…"
            let sourceIsInApplications = Self.installer().searchDirectories.contains {
                AppInstallationLaunchPolicy.isInstalled(sourceURL.deletingLastPathComponent(), at: $0)
            }
            try await openCanonicalApplication(didInstall: result.didInstall, cleanupSource: sourceIsInApplications)
            isWorking = false
            AppTermination.request()
        } catch is CancellationError {
            statusMessage = nil
        } catch {
            statusMessage = nil
            report(error)
        }
    }

    private func openCanonicalApplication(didInstall: Bool = false, cleanupSource: Bool = false) async throws {
        let target = AppInstaller.canonicalURL
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        // Reuse a running instance at this specific path. Substitution would
        // send the open back to the DMG; forcing a new instance restarts an editor.
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        configuration.environment = ["FOCUS_STUDIO_INSTALL_HANDOFF_PID": String(ProcessInfo.processInfo.processIdentifier),
                                     "FOCUS_STUDIO_DID_INSTALL": didInstall ? "1" : "0",
                                     "FOCUS_STUDIO_FINISH_INSTALL_CLEANUP": cleanupSource ? "1" : "0"]
        let app = try await NSWorkspace.shared.openApplication(at: target, configuration: configuration)
        guard !app.isTerminated, let url = app.bundleURL, AppInstallationLaunchPolicy.isInstalled(url, at: target) else {
            throw AppInstallationError(key: "The installed app did not open from Applications. Quit all copies, move the app to another folder and back to Applications using Finder, then open it again.")
        }
    }

    func showInstalledInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([installed?.url ?? discovered.max { $0.release < $1.release }?.url ?? AppInstaller.canonicalURL])
    }

    private var busyError: AppInstallationError {
        AppInstallationError(key: "Finish recording, exporting, and assistant tasks before managing installation.")
    }
    private func reportBusy() { report(busyError) }
    private func report(_ error: Error) {
        if let failure = error as? AppInstallationError {
            errorMessage = [L10n.tr(failure.key), failure.detail].compactMap { $0 }.joined(separator: "\n")
        } else { errorMessage = error.localizedDescription }
    }
}

struct InstallationStartupView: View {
    @ObservedObject private var installation = AppInstallationCoordinator.shared
    @ObservedObject private var localization = AppLocalization.shared
    let isBusyNow: @MainActor () -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if installation.launchState == .checking {
                ProgressView("Opening Focus Studio…")
                    .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
                    Text(LocalizedStringKey(installation.isCanonical ? "Open Focus Studio" :
                         installation.discovered.isEmpty ? "Install Focus Studio" : "Update Focus Studio"))
                        .font(.title2.bold())
                }
                if let current = installation.current {
                    LabeledContent("Version", value: current.release.version)
                }
                if installation.waitingForOtherCopies {
                    Text("Close Focus Studio when you finish your work. Setup will continue automatically.")
                    HStack {
                        ProgressView().controlSize(.small)
                        Spacer()
                        Button("Cancel") { installation.cancelWait() }
                    }
                } else if installation.isWorking {
                    ProgressView(LocalizedStringKey(installation.statusMessage ?? "Installing…"))
                } else {
                    if let error = installation.errorMessage {
                        Text(verbatim: error).foregroundStyle(.red).textSelection(.enabled)
                        Button("Show installed app in Finder") { installation.showInstalledInFinder() }
                    } else if installation.hasConflictingBuild {
                        Text("This version and build are already installed with different contents. Use a newer build to update.")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Quit", role: .cancel) { AppTermination.request() }
                        Spacer()
                        Button(LocalizedStringKey(installation.primaryActionTitle)) {
                            Task { await installation.performPrimaryAction(isBusyNow: isBusyNow) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!installation.canPerformPrimaryAction)
                        .accessibilityIdentifier("installation.startup.install")
                    }
                }
            }
        }
        .padding(28)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(StudioTheme.canvas)
        .task { await installation.prepareForLaunch() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            installation.resumeInstalledWorkspaceIfPossible()
        }
    }
}

struct InstallationSettingsView: View {
    let blockReason: String?
    /// Read again when a button is clicked: an AI call or job can start or
    /// end without this view rendering again.
    let isBusyNow: @MainActor () -> Bool
    @ObservedObject private var installation = AppInstallationCoordinator.shared
    @ObservedObject private var localization = AppLocalization.shared

    var body: some View {
        Form {
            AppUpdateSettingsSection(blockReason: installation.isWorking ? "Finish the current task before installing the update." : blockReason,
                                     isBusyNow: { isBusyNow() || installation.isWorking })
            Section("Application details") {
                if let current = installation.current {
                    LabeledContent("Version", value: "\(current.release.version) (\(current.release.build))")
                }
                Text(verbatim: Bundle.main.bundleURL.path).font(.caption).textSelection(.enabled)
                Button("Show installed app in Finder") { installation.showInstalledInFinder() }
                if let backup = installation.backupPath {
                    LabeledContent("Previous app recovery folder") { Text(verbatim: backup).textSelection(.enabled) }
                }
                if let error = installation.errorMessage {
                    Text(verbatim: error).foregroundStyle(.red).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 650, minHeight: 540)
        .task { await installation.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await installation.refresh() }
        }
    }
}

struct InstallationNoticeView: View {
    @ObservedObject private var installation = AppInstallationCoordinator.shared

    var body: some View {
        if installation.showsCompletion {
            Label("Focus Studio is ready.", systemImage: "checkmark.circle.fill")
                .font(.callout)
                .frame(maxWidth: .infinity)
                .padding(8)
                .background(StudioTheme.panel)
                .task {
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    installation.dismissCompletion()
                }
        }
    }
}
