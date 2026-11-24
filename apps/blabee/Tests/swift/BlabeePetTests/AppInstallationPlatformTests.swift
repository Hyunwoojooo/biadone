import AppKit
import Foundation
import Testing
@testable import BlabeeCoordinator

@Suite("App installation process guard")
struct AppInstallationProcessGuardTests {
    private let application = URL(fileURLWithPath: "/Applications/Blabee.app")

    @Test("every executable inside the installed bundle blocks replacement", arguments: [
        "Contents/MacOS/blabee-coordinator",
        "Contents/Helpers/blabee-service",
        "Contents/Resources/mcp-server",
    ])
    func executableUsersBlock(_ relativePath: String) {
        let executable = application.appendingPathComponent(relativePath)
        let guarder = AppInstallationProcessGuard(snapshot: { [.running(executableURL: executable)] })
        #expect(throws: AppInstallationPlatformError.applicationActive) {
            try guarder.requireInactive(application)
        }
    }

    @Test("source installer and similarly prefixed bundles do not block")
    func excludesOtherBundles() throws {
        let guarder = AppInstallationProcessGuard(snapshot: {
            [
                .running(executableURL: URL(fileURLWithPath:
                    "/Volumes/Blabee/Blabee.app/Contents/MacOS/blabee-coordinator")),
                .running(executableURL: URL(fileURLWithPath:
                    "/Applications/Blabee.app.backup/Contents/MacOS/blabee-coordinator")),
                .running(executableURL: URL(fileURLWithPath: "/usr/libexec/runningboardd")),
                .exited,
            ]
        })
        try guarder.requireInactive(application)
    }

    @Test("unknown process state or invalid executable evidence fails closed")
    func unknownProcessBlocks() {
        let observations: [AppInstallationProcessObservation] = [
            .unavailable,
            .running(executableURL: URL(string: "https://example.invalid/Blabee.app")!),
        ]
        for observation in observations {
            let guarder = AppInstallationProcessGuard(snapshot: { [observation] })
            #expect(throws: AppInstallationPlatformError.processInspectionUnavailable) {
                try guarder.requireInactive(application)
            }
        }
    }

    @Test("a completed snapshot with only stable pathless processes has a distinct recoverable gap")
    func stablePathlessProcessIsIncomplete() {
        let guarder = AppInstallationProcessGuard(snapshot: { [.unresolvedExecutable] })
        #expect(throws: AppInstallationPlatformError.processInspectionIncomplete) {
            try guarder.requireInactive(application)
        }
    }

    @Test("unknown state prevents recovery even alongside stable pathless processes", arguments: [false, true])
    func unavailableStateWinsOverPathGap(unavailableFirst: Bool) {
        let guarder = AppInstallationProcessGuard(snapshot: {
            unavailableFirst ? [.unavailable, .unresolvedExecutable] : [.unresolvedExecutable, .unavailable]
        })
        #expect(throws: AppInstallationPlatformError.processInspectionUnavailable) {
            try guarder.requireInactive(application)
        }
    }

    @Test("known active executable wins over an inspection gap in either order", arguments: [false, true])
    func activeProcessWinsOverGap(activeFirst: Bool) {
        let executable = application.appendingPathComponent("Contents/MacOS/blabee-coordinator")
        let guarder = AppInstallationProcessGuard(snapshot: {
            activeFirst ? [.running(executableURL: executable), .unavailable, .unresolvedExecutable]
                : [.unavailable, .unresolvedExecutable, .running(executableURL: executable)]
        })
        #expect(throws: AppInstallationPlatformError.applicationActive) {
            try guarder.requireInactive(application)
        }
    }

    @Test("process enumeration failures have sanitized errors")
    func enumerationErrorsAreSanitized() {
        let guarder = AppInstallationProcessGuard(snapshot: {
            throw NSError(domain: "/private/sensitive-user/source.app secret-token", code: 1)
        })
        #expect(throws: AppInstallationPlatformError.processInspectionUnavailable) {
            try guarder.requireInactive(application)
        }
        let message = AppInstallationPlatformError.processInspectionUnavailable.localizedDescription
        #expect(!message.contains("sensitive-user"))
        #expect(!message.contains("secret-token"))
    }

    @Test("a thrown snapshot never becomes a completed inspection gap")
    func incompleteEnumerationCannotEnableRecovery() {
        let guarder = AppInstallationProcessGuard(snapshot: {
            throw AppInstallationPlatformError.processInspectionIncomplete
        })
        #expect(throws: AppInstallationPlatformError.processInspectionUnavailable) {
            try guarder.requireInactive(application)
        }
    }

    @Test("canonical bundle paths include symlinked executable aliases")
    func canonicalPathsBlock() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("blabee-install-platform-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("Blabee.app")
        let targetExecutable = target.appendingPathComponent("Contents/MacOS/blabee-coordinator")
        try FileManager.default.createDirectory(
            at: targetExecutable.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("fixture".utf8).write(to: targetExecutable)
        let alias = directory.appendingPathComponent("alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        let executable = alias.appendingPathComponent("Contents/MacOS/blabee-coordinator")
        let guarder = AppInstallationProcessGuard(snapshot: { [.running(executableURL: executable)] })
        #expect(throws: AppInstallationPlatformError.applicationActive) {
            try guarder.requireInactive(target)
        }
    }

    @Test("the process guard can be used as a Sendable installation callback")
    func sendableCallback() throws {
        let guarder = AppInstallationProcessGuard(snapshot: { [] })
        let callback: @Sendable (URL) throws -> Void = guarder.requireInactive
        try callback(application)
    }

    @Test("A deleted executable does not block replacement")
    func deletedExecutableDoesNotBlock() throws {
        let guarder = AppInstallationProcessGuard(snapshot: {
            [
                .executableUnlinked,
                .running(executableURL: URL(fileURLWithPath: "/usr/libexec/runningboardd")),
                .exited,
                .executableUnlinked,
            ]
        })
        try guarder.requireInactive(application)

        // The same result through the reader: both path reads and the signature
        // lookup give nothing, and the deletion is reported twice.
        let token = AppInstallationProcessReader.Token(
            processID: 42, parentProcessID: 1, effectiveUserID: 501
        )
        let unlinkedReads = InstallationLockedSequence([true])
        let reader = AppInstallationProcessReader(
            processIDs: { [42] },
            state: { _ in .running(token) },
            executableURL: { _ in nil },
            protectedExecutableURL: { _ in nil },
            executableUnlinked: { _ in unlinkedReads.next() }
        )
        #expect(try reader.snapshot() == [.executableUnlinked])
        #expect(unlinkedReads.readCount == 2)
        try AppInstallationProcessGuard(snapshot: { try reader.snapshot() }).requireInactive(application)
    }

    @Test("A deleted executable does not hide a process running inside the bundle")
    func deletedExecutableDoesNotHideBundleProcess() {
        let executable = application.appendingPathComponent("Contents/Resources/claude/node/bin/node")
        for observations: [AppInstallationProcessObservation] in [
            [.executableUnlinked, .running(executableURL: executable)],
            [.running(executableURL: executable), .executableUnlinked],
        ] {
            let guarder = AppInstallationProcessGuard(snapshot: { observations })
            #expect(throws: AppInstallationPlatformError.applicationActive) {
                try guarder.requireInactive(application)
            }
        }
        // Unknown state elsewhere keeps failing closed next to a deleted executable.
        let unknown = AppInstallationProcessGuard(snapshot: { [.executableUnlinked, .unavailable] })
        #expect(throws: AppInstallationPlatformError.processInspectionUnavailable) {
            try unknown.requireInactive(application)
        }

        // A reported deletion never overrides a path that was resolved, whether
        // by the signature lookup or by an earlier read of the same process.
        let token = AppInstallationProcessReader.Token(
            processID: 42, parentProcessID: 1, effectiveUserID: 501
        )
        let protected = AppInstallationProcessReader(
            processIDs: { [42] },
            state: { _ in .running(token) },
            executableURL: { _ in nil },
            protectedExecutableURL: { _ in executable },
            executableUnlinked: { _ in true }
        )
        #expect(protected.observe(42) == .running(executableURL: executable))
        #expect(throws: AppInstallationPlatformError.applicationActive) {
            try AppInstallationProcessGuard(snapshot: { try protected.snapshot() })
                .requireInactive(application)
        }
        let paths = InstallationLockedSequence<URL?>([executable, nil])
        let intermittent = AppInstallationProcessReader(
            processIDs: { [42] },
            state: { _ in .running(token) },
            executableURL: { _ in paths.next() },
            protectedExecutableURL: { _ in nil },
            executableUnlinked: { _ in true }
        )
        #expect(intermittent.observe(42) == .unavailable)
    }
}

@Suite("App installation process snapshot")
struct AppInstallationProcessReaderTests {
    private let token = AppInstallationProcessReader.Token(
        processID: 42, parentProcessID: 1, effectiveUserID: 0
    )
    private let executable = URL(fileURLWithPath:
        "/Applications/Blabee.app/Contents/MacOS/blabee-coordinator")

    @Test("non-GUI and other-user executable users are inspected")
    func allExecutableUsers() throws {
        let token = token
        let executable = executable
        let reader = AppInstallationProcessReader(
            processIDs: { [0, 42, 42] },
            state: { _ in .running(token) },
            executableURL: { _ in executable },
            protectedExecutableURL: { _ in nil }
        )
        #expect(try reader.snapshot() == [.running(executableURL: executable)])
    }

    @Test("a PID that exits between path reads does not block")
    func exitedPIDRace() {
        let sequence = InstallationLockedSequence([
            AppInstallationProcessReader.State.running(token), .exited,
        ])
        let executable = executable
        let reader = AppInstallationProcessReader(
            processIDs: { [42] },
            state: { _ in sequence.next() },
            executableURL: { _ in executable },
            protectedExecutableURL: { _ in nil }
        )
        #expect(reader.observe(42) == .exited)
    }

    @Test("changed process identity is retried before using its executable")
    func recycledPIDIsReinspected() {
        let nextToken = AppInstallationProcessReader.Token(
            processID: 42, parentProcessID: 100, effectiveUserID: 501
        )
        let sequence = InstallationLockedSequence([
            AppInstallationProcessReader.State.running(token),
            .running(nextToken), .running(nextToken),
        ])
        let executable = executable
        let reader = AppInstallationProcessReader(
            processIDs: { [42] },
            state: { _ in sequence.next() },
            executableURL: { _ in executable },
            protectedExecutableURL: { _ in nil }
        )
        #expect(reader.observe(42) == .running(executableURL: executable))
        #expect(sequence.readCount == 5)
    }

    @Test("a concurrent exec with unchanged PID is reinspected")
    func concurrentExecIsReinspected() {
        let token = token
        let paths = InstallationLockedSequence<URL?>([
            URL(fileURLWithPath: "/bin/sleep"), executable, executable,
        ])
        let reader = AppInstallationProcessReader(
            processIDs: { [42] },
            state: { _ in .running(token) },
            executableURL: { _ in paths.next() },
            protectedExecutableURL: { _ in nil }
        )
        #expect(reader.observe(42) == .running(executableURL: executable))
        #expect(paths.readCount == 4)
    }

    @Test("stable live state with unreadable paths is distinguished from unknown state")
    func unreadableLivePath() {
        let token = token
        let reader = AppInstallationProcessReader(
            processIDs: { [42] },
            state: { _ in .running(token) },
            executableURL: { _ in nil },
            protectedExecutableURL: { _ in nil }
        )
        #expect(reader.observe(42) == .unresolvedExecutable)
    }

    @Test("an observed executable followed by missing paths cannot enable legacy recovery")
    func intermittentExecutableNeverBecomesPathGap() {
        let token = token
        let paths = InstallationLockedSequence<URL?>([executable, nil])
        let reader = AppInstallationProcessReader(
            processIDs: { [42] },
            state: { _ in .running(token) },
            executableURL: { _ in paths.next() },
            protectedExecutableURL: { _ in nil }
        )
        #expect(reader.observe(42) == .unavailable)
        #expect(paths.readCount == 6)
    }

    @Test("protected unrelated processes can use their dynamic-code executable path")
    func protectedUnrelatedProcess() throws {
        let token = token
        let systemExecutable = URL(fileURLWithPath: "/usr/libexec/runningboardd")
        let reader = AppInstallationProcessReader(
            processIDs: { [42] },
            state: { _ in .running(token) },
            executableURL: { _ in nil },
            protectedExecutableURL: { _ in systemExecutable }
        )
        let guarder = AppInstallationProcessGuard(snapshot: { try reader.snapshot() })
        try guarder.requireInactive(URL(fileURLWithPath: "/Applications/Blabee.app"))
        #expect(reader.observe(42) == .running(executableURL: systemExecutable))
    }

    @Test("unknown process state is not inferred from an executable name")
    func unknownStateFailsClosed() {
        let reader = AppInstallationProcessReader(
            processIDs: { [42] },
            state: { _ in .unavailable },
            executableURL: { _ in URL(fileURLWithPath: "/usr/libexec/runningboardd") },
            protectedExecutableURL: { _ in nil }
        )
        #expect(reader.observe(42) == .unavailable)
    }

    @Test("A live process whose executable file was deleted is observed as unlinked")
    func deletedExecutableIsObservedAsUnlinked() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("blabee-install-platform-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("waiter.c")
        let helper = directory.appendingPathComponent("waiter")
        // The one real process this test starts. It announces that it is
        // running, then waits on its input, so it ends when this test closes
        // the pipe or exits. Compiling uses the existing Xcode toolchain.
        try Data(#"""
        #include <unistd.h>
        int main(void) {
            if (write(1, "ready\n", 6) != 6) return 12;
            char byte;
            (void)read(0, &byte, 1);
            return 0;
        }
        """#.utf8).write(to: source)
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compiler.arguments = ["clang", source.path, "-o", helper.path]
        try compiler.run()
        compiler.waitUntilExit()
        try #require(
            compiler.terminationReason == .exit && compiler.terminationStatus == 0,
            "xcrun clang could not build the helper process"
        )
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = helper
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        // The readiness line is the only synchronisation: the helper is past
        // its first-launch checks and running its own code before the file goes.
        try #require(
            try output.fileHandleForReading.read(upToCount: 6) == Data("ready\n".utf8),
            "the helper process did not start"
        )
        let pid = process.processIdentifier
        let reader = AppInstallationProcessReader.live
        #expect(reader.observe(pid) == .running(
            executableURL: URL(fileURLWithPath: helper.path).resolvingSymlinksInPath().standardizedFileURL
        ))
        #expect(!reader.executableUnlinked(pid))

        try FileManager.default.removeItem(at: helper)

        #expect(reader.executableURL(pid) == nil)
        #expect(reader.executableUnlinked(pid))
        let observation = reader.observe(pid)
        // Liveness is read after the observation: the result describes a
        // process that was still running, not one that exited under the reads.
        var aliveAfterObservation = false
        if case .running(let token) = reader.state(pid), token.processID == pid {
            aliveAfterObservation = process.isRunning
        }
        #expect(observation == .executableUnlinked)
        #expect(aliveAfterObservation)
        try AppInstallationProcessGuard(snapshot: { [observation] })
            .requireInactive(URL(fileURLWithPath: "/Applications/Blabee.app"))
    }

    @Test("A pathless process that is not deleted still makes inspection incomplete", arguments: [
        [false],
        [true, false],
        [false, true],
    ])
    func pathlessProcessThatIsNotDeletedIsIncomplete(_ unlinkedReads: [Bool]) {
        let token = token
        let reads = InstallationLockedSequence(unlinkedReads)
        let reader = AppInstallationProcessReader(
            processIDs: { [42] },
            state: { _ in .running(token) },
            executableURL: { _ in nil },
            protectedExecutableURL: { _ in nil },
            executableUnlinked: { _ in reads.next() }
        )
        let observation = reader.observe(42)
        #expect(observation == .unresolvedExecutable)
        // Deleted executables elsewhere on the Mac do not excuse this one.
        let guarder = AppInstallationProcessGuard(snapshot: { [.executableUnlinked, observation] })
        #expect(throws: AppInstallationPlatformError.processInspectionIncomplete) {
            try guarder.requireInactive(URL(fileURLWithPath: "/Applications/Blabee.app"))
        }
    }

    @Test("a deleted executable is only reported while the process state stays unchanged")
    func unlinkedReadsUnderChangedStateStayUnresolved() {
        let recycled = AppInstallationProcessReader.Token(
            processID: 42, parentProcessID: 100, effectiveUserID: 501
        )
        for last in [AppInstallationProcessReader.State.running(recycled), .exited, .unavailable] {
            let states = InstallationLockedSequence([
                AppInstallationProcessReader.State.running(token), .running(token), .running(token), last,
            ])
            let reader = AppInstallationProcessReader(
                processIDs: { [42] },
                state: { _ in states.next() },
                executableURL: { _ in nil },
                protectedExecutableURL: { _ in nil },
                executableUnlinked: { _ in true }
            )
            #expect(reader.observe(42) == .unresolvedExecutable)
            #expect(states.readCount == 4)
        }
    }

    @Test("the live reader does not report a running or missing process as deleted")
    func liveReaderDoesNotReportOtherFailuresAsDeleted() {
        let reader = AppInstallationProcessReader.live
        // This test process: its executable still has a path.
        #expect(!reader.executableUnlinked(getpid()))
        // Above the kernel's PID range: no such process, which is not a deleted file.
        #expect(!reader.executableUnlinked(Int32.max))
    }
}

@Suite("Installed app opening")
@MainActor
struct AppInstallationApplicationOpenerTests {
    private let identity = "sha256:" + String(repeating: "a", count: 64)
    private let application = URL(fileURLWithPath: "/Applications/Blabee.app")
    private var executable: URL {
        application.appendingPathComponent("Contents/MacOS/blabee-coordinator")
    }

    @Test("presence distinguishes the installed app from its installer and ignores terminated instances")
    func installedApplicationPresence() {
        let installer = URL(fileURLWithPath: "/Volumes/Blabee/Blabee.app")
        let installerExecutable = installer.appendingPathComponent("Contents/MacOS/blabee-coordinator")
        for (bundle, binary, terminated, expected) in [
            (application, executable, false, true),
            (application, executable, true, false),
            (installer, installerExecutable, false, false),
            (application, installerExecutable, false, true),
            (installer, executable, false, true),
        ] {
            let snapshot = AppInstallationRunningApplication.Snapshot(
                processID: 42, bundleURL: bundle, executableURL: binary,
                isTerminated: terminated, isFinishedLaunching: true
            )
            #expect(snapshot.mayUseInstalledLocation(application) == expected)
        }
        let unknown = AppInstallationRunningApplication.Snapshot(
            processID: 42, bundleURL: nil, executableURL: nil,
            isTerminated: false, isFinishedLaunching: false
        )
        #expect(!unknown.mayUseInstalledLocation(application))
    }

    @Test("opens the exact installed app with substitution disabled and verifies it twice")
    func exactLaunch() async throws {
        let workspace = InstallationWorkspaceStub()
        workspace.application = runningApplication()
        var identityReads: [URL] = []
        let executable = executable
        let opener = AppInstallationApplicationOpener(
            workspace: workspace,
            installedIdentity: { url in identityReads.append(url); return identity },
            runningIdentity: { processID, url in
                #expect(processID == 42)
                #expect(url == executable)
                return identity
            },
            processObservation: { _ in .running(executableURL: executable) }
        )
        try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        #expect(workspace.openedURLs == [application])
        #expect(workspace.configuration?.allowsRunningApplicationSubstitution == false)
        #expect(workspace.configuration?.createsNewApplicationInstance == true)
        #expect(workspace.configuration?.activates == true)
        #expect(workspace.configuration?.arguments == ["installed-pet"])
        #expect(identityReads == [executable, executable])
        #expect(workspace.shownFolders.isEmpty)
    }

    @Test("an installed app already running is not forced into a duplicate instance")
    func installedAppAlreadyRunning() async throws {
        let workspace = InstallationWorkspaceStub()
        workspace.installedAppIsRunning = true
        workspace.application = runningApplication()
        try await makeOpener(workspace: workspace).openInstalled(
            applicationURL: application, expectedIdentity: identity
        )
        #expect(workspace.configuration?.createsNewApplicationInstance == false)
        #expect(workspace.configuration?.allowsRunningApplicationSubstitution == false)
    }

    @Test("an existing installed instance must still pass dynamic identity checks")
    func existingAppStillRequiresIdentity() async {
        let workspace = InstallationWorkspaceStub()
        workspace.installedAppIsRunning = true
        workspace.application = runningApplication()
        let executable = executable
        let opener = AppInstallationApplicationOpener(
            workspace: workspace, installedIdentity: { _ in identity },
            runningIdentity: { _, _ in nil },
            processObservation: { _ in .running(executableURL: executable) }
        )
        await #expect(throws: AppInstallationPlatformError.runningIdentityMismatch) {
            try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        }
        #expect(workspace.configuration?.createsNewApplicationInstance == false)
    }

    @Test("changed identity before opening prevents any launch")
    func identityMismatchBeforeLaunch() async {
        let workspace = InstallationWorkspaceStub()
        let opener = AppInstallationApplicationOpener(
            workspace: workspace, installedIdentity: { _ in nil },
            runningIdentity: { _, _ in nil },
            processObservation: { _ in .unavailable }
        )
        await #expect(throws: AppInstallationPlatformError.identityMismatch) {
            try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        }
        #expect(workspace.openedURLs.isEmpty)
    }

    @Test("identity is revalidated after the app finishes launching")
    func identityMismatchAfterLaunch() async {
        let workspace = InstallationWorkspaceStub()
        workspace.application = runningApplication()
        var reads = 0
        let executable = executable
        let opener = AppInstallationApplicationOpener(
            workspace: workspace,
            installedIdentity: { _ in reads += 1; return reads == 1 ? identity : nil },
            runningIdentity: { _, _ in identity },
            processObservation: { _ in .running(executableURL: executable) }
        )
        await #expect(throws: AppInstallationPlatformError.identityMismatch) {
            try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        }
        #expect(workspace.openedURLs.count == 1)
    }

    @Test("a source installer returned for the shared bundle identifier is rejected")
    func substitutedSourceIsRejected() async {
        let workspace = InstallationWorkspaceStub()
        let source = URL(fileURLWithPath: "/Volumes/Blabee/Blabee.app")
        workspace.application = runningApplication(bundleURL: source)
        let opener = makeOpener(workspace: workspace)
        await #expect(throws: AppInstallationPlatformError.launchedApplicationMismatch) {
            try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        }
    }

    @Test("a returned executable outside the exact installed destination is rejected")
    func returnedExecutableMismatch() async {
        let workspace = InstallationWorkspaceStub()
        workspace.application = runningApplication(executableURL: URL(fileURLWithPath: "/bin/sh"))
        let opener = makeOpener(workspace: workspace)
        await #expect(throws: AppInstallationPlatformError.launchedApplicationMismatch) {
            try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        }
    }

    @Test("the kernel executable must also match the returned app")
    func kernelExecutableMismatch() async {
        let workspace = InstallationWorkspaceStub()
        workspace.application = runningApplication()
        let opener = AppInstallationApplicationOpener(
            workspace: workspace, installedIdentity: { _ in identity },
            runningIdentity: { _, _ in identity },
            processObservation: { _ in .running(executableURL: URL(fileURLWithPath: "/bin/sh")) }
        )
        await #expect(throws: AppInstallationPlatformError.launchedApplicationMismatch) {
            try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        }
    }

    @Test("a launched app with an unresolved executable cannot be qualified by legacy quit confirmation")
    func launchedPathGapIsRejected() async {
        let workspace = InstallationWorkspaceStub()
        workspace.application = runningApplication()
        let opener = AppInstallationApplicationOpener(
            workspace: workspace, installedIdentity: { _ in identity },
            runningIdentity: { _, _ in identity },
            processObservation: { _ in .unresolvedExecutable }
        )
        await #expect(throws: AppInstallationPlatformError.processInspectionUnavailable) {
            try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        }
    }

    @Test("A launched app whose executable is unlinked is still rejected")
    func launchedUnlinkedExecutableIsRejected() async {
        let workspace = InstallationWorkspaceStub()
        workspace.application = runningApplication()
        let opener = AppInstallationApplicationOpener(
            workspace: workspace, installedIdentity: { _ in identity },
            runningIdentity: { _, _ in identity },
            processObservation: { _ in .executableUnlinked }
        )
        await #expect(throws: AppInstallationPlatformError.processInspectionUnavailable) {
            try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        }
    }

    @Test("a launched process that already exited is not success")
    func exitedPIDIsRejected() async {
        let workspace = InstallationWorkspaceStub()
        workspace.application = runningApplication()
        let opener = AppInstallationApplicationOpener(
            workspace: workspace, installedIdentity: { _ in identity },
            runningIdentity: { _, _ in identity },
            processObservation: { _ in .exited }
        )
        await #expect(throws: AppInstallationPlatformError.launchedProcessExited) {
            try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        }
    }

    @Test("a missing workspace callback times out and ignores a delayed callback")
    func delayedWorkspaceCallback() async {
        let workspace = InstallationWorkspaceStub()
        workspace.delaysCompletion = true
        let opener = makeOpener(workspace: workspace, timeout: .milliseconds(10))
        await #expect(throws: AppInstallationPlatformError.launchTimedOut) {
            try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        }
        workspace.completion?(.success(runningApplication()))
        #expect(workspace.openedURLs == [application])
        #expect(workspace.shownFolders.isEmpty)
    }

    @Test("an application that never finishes launching has a bounded wait")
    func launchDoesNotFinish() async {
        let workspace = InstallationWorkspaceStub()
        workspace.application = runningApplication(isFinishedLaunching: false)
        let opener = makeOpener(workspace: workspace, timeout: .milliseconds(10))
        await #expect(throws: AppInstallationPlatformError.launchTimedOut) {
            try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        }
        #expect(workspace.openedURLs == [application])
    }

    @Test("waiting allows the app to reach finished-launching state")
    func waitsUntilLaunchFinishes() async throws {
        let workspace = InstallationWorkspaceStub()
        var reads = 0
        let initial = runningApplication(isFinishedLaunching: false).snapshot()
        let finished = runningApplication().snapshot()
        workspace.application = AppInstallationRunningApplication(snapshot: {
            reads += 1
            return reads == 1 ? initial : finished
        })
        let opener = makeOpener(workspace: workspace)
        try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        #expect(reads == 2)
    }

    @Test("folder opening only occurs through the explicit helper")
    func finderRequiresExplicitCall() throws {
        let workspace = InstallationWorkspaceStub()
        let opener = makeOpener(workspace: workspace)
        #expect(workspace.openedURLs.isEmpty)
        #expect(workspace.shownFolders.isEmpty)
        let folder = FileManager.default.temporaryDirectory
        try opener.showInFinder(folder)
        #expect(workspace.shownFolders == [folder])
        #expect(workspace.openedURLs.isEmpty)
    }

    @Test("an app recovery directory is revealed without an application launch request")
    func finderRevealsRecoveryApp() throws {
        let workspace = InstallationWorkspaceStub()
        let opener = makeOpener(workspace: workspace)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("blabee-install-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let recoveryApp = directory.appendingPathComponent("Blabee.backup.app")
        try FileManager.default.createDirectory(at: recoveryApp, withIntermediateDirectories: true)
        try opener.showInFinder(recoveryApp)
        #expect(workspace.shownFolders == [recoveryApp])
        #expect(workspace.openedURLs.isEmpty)
    }

    @Test("same installed path and disk identity cannot qualify an older running process")
    func oldRunningIdentityAtSamePath() async {
        let workspace = InstallationWorkspaceStub()
        workspace.application = runningApplication()
        let executable = executable
        let opener = AppInstallationApplicationOpener(
            workspace: workspace, installedIdentity: { _ in identity },
            runningIdentity: { _, _ in "sha256:" + String(repeating: "b", count: 64) },
            processObservation: { _ in .running(executableURL: executable) }
        )
        await #expect(throws: AppInstallationPlatformError.runningIdentityMismatch) {
            try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        }
    }

    @Test("unavailable running identity fails closed despite matching installed evidence")
    func unavailableRunningIdentity() async {
        let workspace = InstallationWorkspaceStub()
        workspace.application = runningApplication()
        let executable = executable
        let opener = AppInstallationApplicationOpener(
            workspace: workspace, installedIdentity: { _ in identity },
            runningIdentity: { _, _ in nil },
            processObservation: { _ in .running(executableURL: executable) }
        )
        await #expect(throws: AppInstallationPlatformError.runningIdentityMismatch) {
            try await opener.openInstalled(applicationURL: application, expectedIdentity: identity)
        }
    }

    private func makeOpener(
        workspace: InstallationWorkspaceStub, timeout: Duration = .seconds(1)
    ) -> AppInstallationApplicationOpener {
        let executable = executable
        return AppInstallationApplicationOpener(
            workspace: workspace, installedIdentity: { _ in identity },
            runningIdentity: { _, _ in identity },
            processObservation: { _ in .running(executableURL: executable) },
            timeout: timeout, pollInterval: .milliseconds(1)
        )
    }

    private func runningApplication(
        bundleURL: URL? = nil, executableURL: URL? = nil, isFinishedLaunching: Bool = true
    ) -> AppInstallationRunningApplication {
        let snapshot = AppInstallationRunningApplication.Snapshot(
            processID: 42, bundleURL: bundleURL ?? application,
            executableURL: executableURL ?? executable,
            isTerminated: false, isFinishedLaunching: isFinishedLaunching
        )
        return AppInstallationRunningApplication(snapshot: { snapshot })
    }
}

private final class InstallationLockedSequence<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let values: [Value]
    private var count = 0

    init(_ values: [Value]) { self.values = values }

    var readCount: Int { lock.withLock { count } }

    func next() -> Value {
        lock.withLock {
            let value = values[min(count, values.count - 1)]
            count += 1
            return value
        }
    }
}

@MainActor
private final class InstallationWorkspaceStub: AppInstallationWorkspaceOpening {
    var installedAppIsRunning = false
    var openedURLs: [URL] = []
    var shownFolders: [URL] = []
    var configuration: NSWorkspace.OpenConfiguration?
    var application: AppInstallationRunningApplication?
    var delaysCompletion = false
    var completion: (@MainActor @Sendable (
        Result<AppInstallationRunningApplication, AppInstallationPlatformError>
    ) -> Void)?

    func hasRunningApplication(at applicationURL: URL) -> Bool { installedAppIsRunning }

    func openApplication(
        at applicationURL: URL,
        configuration: NSWorkspace.OpenConfiguration,
        completion: @escaping @MainActor @Sendable (
            Result<AppInstallationRunningApplication, AppInstallationPlatformError>
        ) -> Void
    ) {
        openedURLs.append(applicationURL)
        self.configuration = configuration
        self.completion = completion
        if !delaysCompletion {
            completion(application.map(Result.success) ?? .failure(.launchFailed))
        }
    }

    func showInFinder(_ folderURL: URL) -> Bool {
        shownFolders.append(folderURL)
        return true
    }
}
