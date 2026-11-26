import AppKit
import BlabeeProductSupport
import CoordinatorSwift
import Foundation
import SwiftUI
import Testing
@testable import BlabeeCoordinator

private enum PetOnboardingTestError: Error {
    case injected
}

@MainActor
private final class PetFakeOnboardingAdapter: PetOnboardingAdapting {
    var state: PetServiceRegistrationState = .notRegistered
    var configuredPaths: [String] = []
    var stateAfterRegister: PetServiceRegistrationState?
    var stateAfterUnregister: PetServiceRegistrationState?
    var registerError: Error?
    var unregisterError: Error?
    var configuredPathsError: Error?
    var enableError: Error?
    var disableError: Error?
    var allFoldersError: Error?
    var accountHome: String? = "/tmp/blabee-pet-home"
    var blocksUnregister = false

    private(set) var statusCalls = 0
    private(set) var configuredPathsCalls = 0
    private(set) var registerCalls = 0
    private(set) var unregisterCalls = 0
    private(set) var openSystemSettingsCalls = 0
    private(set) var enabledPaths: [String] = []
    private(set) var disabledPaths: [String] = []
    private(set) var allFoldersChanges: [Bool] = []
    private var unregisterWaiter: CheckedContinuation<Void, Never>?

    func serviceRegistrationState() -> PetServiceRegistrationState {
        statusCalls += 1
        return state
    }

    func configuredProjectPaths() throws -> [String] {
        configuredPathsCalls += 1
        if let configuredPathsError { throw configuredPathsError }
        return configuredPaths
    }

    func registerService() throws {
        registerCalls += 1
        if let stateAfterRegister { state = stateAfterRegister }
        if let registerError { throw registerError }
    }

    func unregisterService() async throws {
        unregisterCalls += 1
        if blocksUnregister {
            await withCheckedContinuation { continuation in
                unregisterWaiter = continuation
            }
        }
        if let stateAfterUnregister { state = stateAfterUnregister }
        if let unregisterError { throw unregisterError }
    }

    func openSystemSettingsLoginItems() {
        openSystemSettingsCalls += 1
    }

    func enableProject(at path: String) throws {
        enabledPaths.append(path)
        if let enableError { throw enableError }
        if !configuredPaths.contains(path) {
            configuredPaths.append(path)
            configuredPaths.sort()
        }
    }

    func disableProject(at path: String) throws {
        disabledPaths.append(path)
        if let disableError { throw disableError }
        configuredPaths.removeAll { $0 == path }
    }

    func accountHomeDirectoryPath() throws -> String {
        guard let accountHome else { throw PetOnboardingTestError.injected }
        return accountHome
    }

    func setAllFoldersScope(_ enabled: Bool) throws {
        allFoldersChanges.append(enabled)
        if let allFoldersError { throw allFoldersError }
        configuredPaths.removeAll { $0 == "/" }
        if enabled { configuredPaths.insert("/", at: 0) }
    }

    func resumeUnregister() {
        blocksUnregister = false
        let waiter = unregisterWaiter
        unregisterWaiter = nil
        waiter?.resume()
    }
}

@MainActor
private final class PetFakeProjectFolderChooser: PetProjectFolderChoosing {
    var result: URL?
    private(set) var calls = 0

    init(result: URL? = nil) {
        self.result = result
    }

    func chooseProjectFolder() -> URL? {
        calls += 1
        return result
    }
}

private actor PetFakeCodexPluginSetupManager: CodexPluginSetupManaging {
    var inspectState: CodexPluginSetupState
    var connectState: CodexPluginSetupState
    var disconnectState: CodexPluginSetupState
    var migrateLegacyState: CodexPluginSetupState
    private(set) var inspectCalls = 0
    private(set) var connectCalls = 0
    private(set) var disconnectCalls = 0
    private(set) var migrateLegacyCalls = 0
    private(set) var migrateLegacyConfirmations: [
        CodexPluginSetupLegacyMigrationConfirmation
    ] = []
    private var blocksConnect = false
    private var connectWaiter: CheckedContinuation<Void, Never>?

    init(
        inspectState: CodexPluginSetupState = .notInstalled,
        connectState: CodexPluginSetupState = .installedNeedsHookReview(version: "0.1.0"),
        disconnectState: CodexPluginSetupState = .notInstalled,
        migrateLegacyState: CodexPluginSetupState = .installedNeedsHookReview(version: "0.1.0")
    ) {
        self.inspectState = inspectState
        self.connectState = connectState
        self.disconnectState = disconnectState
        self.migrateLegacyState = migrateLegacyState
    }

    func inspect() async -> CodexPluginSetupState {
        inspectCalls += 1
        return inspectState
    }

    func connect() async -> CodexPluginSetupState {
        connectCalls += 1
        if blocksConnect {
            await withCheckedContinuation { continuation in
                connectWaiter = continuation
            }
        }
        return connectState
    }

    func disconnect() async -> CodexPluginSetupState {
        disconnectCalls += 1
        return disconnectState
    }

    func migrateLegacyInstallation(
        confirmation: CodexPluginSetupLegacyMigrationConfirmation
    ) async -> CodexPluginSetupState {
        migrateLegacyCalls += 1
        migrateLegacyConfirmations.append(confirmation)
        return migrateLegacyState
    }

    func setBlocksConnect(_ value: Bool) {
        blocksConnect = value
    }

    func setInspectState(_ state: CodexPluginSetupState) {
        inspectState = state
    }

    func resumeConnect() {
        blocksConnect = false
        let waiter = connectWaiter
        connectWaiter = nil
        waiter?.resume()
    }

    func callCounts() -> (inspect: Int, connect: Int, disconnect: Int, migrateLegacy: Int) {
        (inspectCalls, connectCalls, disconnectCalls, migrateLegacyCalls)
    }

    func receivedLegacyMigrationConfirmations()
        -> [CodexPluginSetupLegacyMigrationConfirmation]
    {
        migrateLegacyConfirmations
    }
}

private struct PetTrustedOnboardingHookManager: PetHookReadinessManaging {
    func inspect(projectURL _: URL) async -> PetHookReadinessState { .trusted }
}

@MainActor
private func petOnboardingViewModel(
    adapter: PetFakeOnboardingAdapter,
    chooser: PetFakeProjectFolderChooser = PetFakeProjectFolderChooser(),
    pluginSetupManager: any CodexPluginSetupManaging = PetFakeCodexPluginSetupManager(),
    hookReadinessManager: any PetHookReadinessManaging = PetUnavailableHookReadinessManager()
) -> (PetViewModel, PetFakeTransport) {
    let transport = PetFakeTransport()
    return (
        PetViewModel(
            transport: transport,
            externalApplicationOpener: PetFakeApplicationOpener(),
            onboardingAdapter: adapter,
            codexPluginSetupManager: pluginSetupManager,
            hookReadinessManager: hookReadinessManager,
            projectFolderChooser: chooser,
            processIdentifier: 999
        ),
        transport
    )
}

private func petReadinessSnapshot(hasCard: Bool = false) throws -> PetSnapshot {
    var object = petTestSnapshotObject(cards: [PetTestCard(suffix: "readiness")])
    if !hasCard {
        // Persisted session/turn records are deliberately retained. They are
        // not fresh Hook or roundtrip evidence.
        object["interactions"] = []
        object["routing"] = petTestSnapshotObject(cards: [])["routing"]
    }
    return try PetSnapshot.parse(petTestData(object))
}

@Test("Connection summary separates service, installation, saved scope and real cards", .petLanguage(.korean))
@MainActor
func petConnectionReadinessUsesBoundedEvidence() async throws {
    let adapter = PetFakeOnboardingAdapter()
    adapter.configuredPaths = ["/tmp/blabee-pet-readiness"]
    let (viewModel, _) = petOnboardingViewModel(
        adapter: adapter,
        pluginSetupManager: PetFakeCodexPluginSetupManager(
            inspectState: .installedNeedsHookReview(version: "0.1.0")
        ),
        hookReadinessManager: PetTrustedOnboardingHookManager()
    )
    await viewModel.refreshAllOnboardingSettings()
    viewModel.applySnapshotForTesting(try petReadinessSnapshot())

    // Optional auto-start is unregistered, yet a verified service responds.
    #expect(viewModel.onboardingServiceState == .notRegistered)
    #expect(viewModel.hasVerifiedServiceConnection)
    #expect(viewModel.connectionReadiness.status == .awaitingVerification)
    #expect(!viewModel.projectSettingsNeedRestart)

    viewModel.applySnapshotForTesting(try petReadinessSnapshot(hasCard: true))
    // Card reception is evidence of that card only. Hook trust must still be
    // checked for the configured project before the summary can turn green.
    #expect(viewModel.connectionReadiness.status == .awaitingVerification)
    #expect(viewModel.connectionReadiness.checks.first(where: { $0.id == "card" })?.state == .confirmed)
    #expect(viewModel.codexHookReadiness == .unchecked)
    await viewModel.checkCodexHooks()
    #expect(viewModel.codexHookReadiness == .trusted)
    #expect(viewModel.connectionReadiness.status == .receiving)
    viewModel.applySnapshotForTesting(try petReadinessSnapshot())
    #expect(viewModel.connectionReadiness.status == .receiving)
    #expect(adapter.registerCalls == 0)
    #expect(adapter.enabledPaths.isEmpty)
    #expect(adapter.disabledPaths.isEmpty)
}

@Test("Connection summary surfaces pending project additions and removals without stale green", .petLanguage(.korean))
@MainActor
func petConnectionReadinessTracksRuntimeScopeAndFailure() async throws {
    let adapter = PetFakeOnboardingAdapter()
    adapter.configuredPaths = ["/tmp/blabee-pet-readiness"]
    let (viewModel, transport) = petOnboardingViewModel(
        adapter: adapter,
        pluginSetupManager: PetFakeCodexPluginSetupManager(
            inspectState: .installedNeedsHookReview(version: "0.1.0")
        )
    )
    await viewModel.refreshAllOnboardingSettings()
    viewModel.applySnapshotForTesting(try petReadinessSnapshot(hasCard: true))
    #expect(!viewModel.connectionReceivedCardProjectPaths.isEmpty)
    adapter.configuredPaths.append("/tmp/gannet")
    await viewModel.refreshOnboarding()
    #expect(viewModel.connectionReadiness.status == .needsRestart)
    #expect(viewModel.projectSettingsNeedRestart)
    #expect(viewModel.connectionNextStepTitle == "프로젝트 적용 방법")

    adapter.configuredPaths = []
    await viewModel.refreshOnboarding()
    #expect(viewModel.connectionReadiness.status == .needsRestart)
    #expect(viewModel.activeOnlyProjectPaths == ["/tmp/blabee-pet-readiness"])

    await transport.enqueueFailure(type: "get_state", code: "disconnected")
    await viewModel.refresh()
    #expect(!viewModel.hasVerifiedServiceConnection)
    #expect(!viewModel.projectSettingsNeedRestart)
    #expect(viewModel.connectionReadiness.status == .needsAttention)
    #expect(viewModel.connectionReceivedCardProjectPaths.isEmpty)
    #expect(adapter.registerCalls == 0)
    #expect(adapter.enabledPaths.isEmpty)
}

@Test("Unknown project configuration cannot be presented as ready", .petLanguage(.korean))
@MainActor
func petConnectionReadinessRejectsUnknownScope() async throws {
    let adapter = PetFakeOnboardingAdapter()
    adapter.configuredPathsError = PetOnboardingTestError.injected
    let (viewModel, _) = petOnboardingViewModel(
        adapter: adapter,
        pluginSetupManager: PetFakeCodexPluginSetupManager(
            inspectState: .installedNeedsHookReview(version: "0.1.0")
        )
    )
    await viewModel.refreshAllOnboardingSettings()
    viewModel.applySnapshotForTesting(try petReadinessSnapshot(hasCard: true))
    #expect(!viewModel.configuredProjectPathsAreAuthoritative)
    #expect(viewModel.connectionReadiness.status != .receiving)
    #expect(viewModel.connectionReadiness.status != .awaitingVerification)
    #expect(!viewModel.projectSettingsNeedRestart)
}

@Test("Connection settings render at the panel size without the system glass compositor", .petLanguage(.korean))
@MainActor
func petConnectionReadinessRendersInPanel() async throws {
    for dark in [false, true] {
        for scenario in ["verify", "restart", "empty", "disconnected"] {
            let adapter = PetFakeOnboardingAdapter()
            adapter.configuredPaths = scenario == "empty" ? [] : ["/tmp/blabee-pet-readiness"]
            if scenario == "restart" {
                adapter.configuredPaths.append("/projects/very-long-workspace-name/gannet")
            }
            let (viewModel, _) = petOnboardingViewModel(
                adapter: adapter,
                pluginSetupManager: PetFakeCodexPluginSetupManager(
                    inspectState: .installedNeedsHookReview(version: "0.1.0")
                )
            )
            await viewModel.beginOnboarding()
            await viewModel.refreshAllOnboardingSettings()
            if scenario != "disconnected" {
                viewModel.applySnapshotForTesting(try scenario == "empty"
                    ? PetSnapshot.parse(petTestSnapshotData(cards: []))
                    : petReadinessSnapshot())
            }
            let content = PetRootView(viewModel: viewModel, usesSystemGlassSurface: false)
                .environment(\.colorScheme, dark ? .dark : .light)
                .frame(width: PetPanelSizePolicy.width, height: PetPanelSizePolicy.expandedHeight)
                .background(dark ? Color.black : Color.white)
            let hosting = NSHostingView(rootView: content)
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            hosting.frame = NSRect(origin: .zero, size: PetPanelSizePolicy.expandedSize)
            hosting.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.effectiveAppearance.performAsCurrentDrawingAppearance {
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            }
            #expect(bitmap.pixelsWide > 0)
            #expect(bitmap.pixelsHigh > 0)
            var sampledColors: Set<String> = []
            for y in stride(from: bitmap.pixelsHigh / 5, to: bitmap.pixelsHigh * 3 / 5, by: 8) {
                for x in stride(from: bitmap.pixelsWide / 8, to: bitmap.pixelsWide * 7 / 8, by: 8) {
                    if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) {
                        sampledColors.insert("\(Int(color.redComponent * 255)),\(Int(color.greenComponent * 255)),\(Int(color.blueComponent * 255))")
                    }
                }
            }
            // A rounded rectangle alone is not a rendered settings screen.
            #expect(sampledColors.count > 12)
            // Optional deterministic view snapshots, not the installed app or
            // evidence of a live Codex roundtrip. No visible window is created.
            if let directory = ProcessInfo.processInfo.environment["BLABEE_READINESS_RENDER_DIRECTORY"] {
                let data = try #require(bitmap.representation(using: .png, properties: [:]))
                let url = URL(fileURLWithPath: directory, isDirectory: true)
                    .appendingPathComponent("\(scenario)-\(dark ? "dark" : "light").png")
                try data.write(to: url)
            }
        }
    }
}

@Test("Opening settings does not execute Codex and Plugin actions remain explicit", .petLanguage(.korean))
@MainActor
func petCodexPluginSetupUsesExplicitActions() async {
    let adapter = PetFakeOnboardingAdapter()
    let pluginSetupManager = PetFakeCodexPluginSetupManager()
    let (viewModel, transport) = petOnboardingViewModel(
        adapter: adapter,
        pluginSetupManager: pluginSetupManager
    )

    #expect(viewModel.codexPluginSetupState == .unchecked)
    #expect((await pluginSetupManager.callCounts()).connect == 0)
    await viewModel.refreshOnboarding()
    #expect(viewModel.codexPluginSetupState == .unchecked)
    #expect((await pluginSetupManager.callCounts()).inspect == 0)
    #expect((await pluginSetupManager.callCounts()).connect == 0)
    #expect(viewModel.canConnectCodexPlugin)

    await viewModel.refreshCodexPluginSetup()
    #expect(viewModel.codexPluginSetupState == .notInstalled)
    #expect(viewModel.canConnectCodexPlugin)
    #expect((await pluginSetupManager.callCounts()).inspect == 1)
    #expect((await pluginSetupManager.callCounts()).connect == 0)

    await viewModel.connectCodexPlugin()
    #expect(viewModel.codexPluginSetupState == .installedNeedsHookReview(version: "0.1.0"))
    #expect(!viewModel.canConnectCodexPlugin)
    #expect(viewModel.canDisconnectCodexPlugin)
    #expect((await pluginSetupManager.callCounts()).connect == 1)

    await viewModel.disconnectCodexPlugin()
    #expect(viewModel.codexPluginSetupState == .notInstalled)
    #expect((await pluginSetupManager.callCounts()).disconnect == 1)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet requires two explicit steps before migrating a detected legacy Blabee connection", .petLanguage(.korean))
@MainActor
func petCodexPluginSetupRequiresLegacyMigrationConfirmation() async {
    let adapter = PetFakeOnboardingAdapter()
    let originalConfirmation = CodexPluginSetupLegacyMigrationConfirmation(
        marketplaceName: "blabee-local-dogfood-original",
        marketplaceRootPath: "/tmp/blabee-original/marketplace",
        pluginSelector: "blabee@blabee-local-dogfood-original",
        pluginRootPath: "/tmp/blabee-original/marketplace/plugins/blabee",
        pluginIsInstalled: true,
        pluginVersion: "0.1.0",
        filesystemIdentity: .allMissing
    )
    let originalState = CodexPluginSetupState.legacyInstallationDetected(
        marketplaceName: originalConfirmation.marketplaceName,
        confirmation: originalConfirmation
    )
    let replacementConfirmation = CodexPluginSetupLegacyMigrationConfirmation(
        marketplaceName: "blabee-local-dogfood-replacement",
        marketplaceRootPath: "/tmp/blabee-replacement/marketplace",
        pluginSelector: "blabee@blabee-local-dogfood-replacement",
        pluginRootPath: "/tmp/blabee-replacement/marketplace/plugins/blabee",
        pluginIsInstalled: true,
        pluginVersion: "0.1.0",
        filesystemIdentity: .allMissing
    )
    let replacementState = CodexPluginSetupState.legacyInstallationDetected(
        marketplaceName: replacementConfirmation.marketplaceName,
        confirmation: replacementConfirmation
    )
    let pluginSetupManager = PetFakeCodexPluginSetupManager(inspectState: originalState)
    let (viewModel, transport) = petOnboardingViewModel(
        adapter: adapter,
        pluginSetupManager: pluginSetupManager
    )

    await viewModel.refreshCodexPluginSetup()
    #expect(viewModel.codexPluginSetupState == originalState)
    #expect(viewModel.canMigrateLegacyCodexPlugin)
    #expect(!viewModel.canConnectCodexPlugin)
    #expect(!viewModel.canDisconnectCodexPlugin)

    await viewModel.migrateLegacyCodexPlugin()
    #expect((await pluginSetupManager.callCounts()).migrateLegacy == 0)

    viewModel.beginLegacyCodexPluginMigrationConfirmation()
    #expect(viewModel.isConfirmingLegacyCodexPluginMigration)
    #expect((await pluginSetupManager.callCounts()).migrateLegacy == 0)

    viewModel.cancelLegacyCodexPluginMigrationConfirmation()
    #expect(!viewModel.isConfirmingLegacyCodexPluginMigration)
    await viewModel.migrateLegacyCodexPlugin()
    #expect((await pluginSetupManager.callCounts()).migrateLegacy == 0)

    viewModel.beginLegacyCodexPluginMigrationConfirmation()
    await pluginSetupManager.setInspectState(replacementState)
    await viewModel.refreshCodexPluginSetup()
    #expect(!viewModel.isConfirmingLegacyCodexPluginMigration)
    #expect((await pluginSetupManager.callCounts()).inspect == 2)
    #expect(viewModel.codexPluginSetupState == replacementState)
    #expect(viewModel.canMigrateLegacyCodexPlugin)
    await viewModel.migrateLegacyCodexPlugin()
    #expect((await pluginSetupManager.callCounts()).migrateLegacy == 0)

    viewModel.beginLegacyCodexPluginMigrationConfirmation()
    await viewModel.migrateLegacyCodexPlugin()
    #expect((await pluginSetupManager.callCounts()).migrateLegacy == 1)
    #expect(
        await pluginSetupManager.receivedLegacyMigrationConfirmations()
            == [replacementConfirmation]
    )
    #expect(
        viewModel.codexPluginSetupState
            == .installedNeedsHookReview(version: "0.1.0")
    )
    #expect(!viewModel.isConfirmingLegacyCodexPluginMigration)
    #expect(!viewModel.canMigrateLegacyCodexPlugin)
    #expect(viewModel.canDisconnectCodexPlugin)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet Codex Plugin setup blocks duplicate clicks while an operation is running", .petLanguage(.korean))
@MainActor
func petCodexPluginSetupSingleFlight() async {
    let adapter = PetFakeOnboardingAdapter()
    adapter.configuredPaths = []
    let chooser = PetFakeProjectFolderChooser(
        result: URL(fileURLWithPath: "/tmp/blabee-pet-plugin-independent", isDirectory: true)
    )
    let pluginSetupManager = PetFakeCodexPluginSetupManager()
    let (viewModel, transport) = petOnboardingViewModel(
        adapter: adapter,
        chooser: chooser,
        pluginSetupManager: pluginSetupManager
    )
    await viewModel.refreshOnboarding()
    await pluginSetupManager.setBlocksConnect(true)

    let first = Task { @MainActor in
        await viewModel.connectCodexPlugin()
    }
    for _ in 0..<100 {
        if (await pluginSetupManager.callCounts()).connect > 0 { break }
        await Task.yield()
    }
    #expect(viewModel.isOnboardingOperationInFlight)
    #expect(viewModel.isCodexPluginOperationInFlight)
    #expect(!viewModel.isOnboardingServiceOperationInFlight)
    #expect(!viewModel.isOnboardingProjectOperationInFlight)

    await viewModel.connectCodexPlugin()
    #expect((await pluginSetupManager.callCounts()).connect == 1)

    await viewModel.registerOnboardingService()
    await viewModel.chooseAndEnableProject()
    #expect(adapter.registerCalls == 0)
    #expect(adapter.enabledPaths == ["/tmp/blabee-pet-plugin-independent"])
    #expect(chooser.calls == 1)
    #expect(viewModel.isCodexPluginOperationInFlight)
    #expect(!viewModel.isOnboardingServiceOperationInFlight)
    #expect(!viewModel.isOnboardingProjectOperationInFlight)

    await pluginSetupManager.resumeConnect()
    await first.value
    #expect(!viewModel.isOnboardingOperationInFlight)
    #expect(viewModel.codexPluginSetupState == .installedNeedsHookReview(version: "0.1.0"))
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet settings refresh detects external Codex Plugin changes", .petLanguage(.korean))
@MainActor
func petOnboardingRefreshIncludesCodexPluginState() async {
    let adapter = PetFakeOnboardingAdapter()
    let pluginSetupManager = PetFakeCodexPluginSetupManager(inspectState: .notInstalled)
    let (viewModel, transport) = petOnboardingViewModel(
        adapter: adapter,
        pluginSetupManager: pluginSetupManager
    )

    await viewModel.refreshAllOnboardingSettings()
    #expect(viewModel.codexPluginSetupState == .notInstalled)
    #expect((await pluginSetupManager.callCounts()).inspect == 1)

    await pluginSetupManager.setInspectState(
        .updateAvailable(installedVersion: "0.1.0", bundledVersion: "0.2.0")
    )
    await viewModel.refreshAllOnboardingSettings()
    #expect(
        viewModel.codexPluginSetupState
            == .updateAvailable(installedVersion: "0.1.0", bundledVersion: "0.2.0")
    )
    #expect((await pluginSetupManager.callCounts()).inspect == 2)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet coalesces a Plugin refresh requested during a Plugin mutation", .petLanguage(.korean))
@MainActor
func petCodexPluginRefreshCoalescesDuringMutation() async {
    let adapter = PetFakeOnboardingAdapter()
    let pluginSetupManager = PetFakeCodexPluginSetupManager(inspectState: .notInstalled)
    let (viewModel, transport) = petOnboardingViewModel(
        adapter: adapter,
        pluginSetupManager: pluginSetupManager
    )
    await pluginSetupManager.setBlocksConnect(true)

    let connect = Task { @MainActor in
        await viewModel.connectCodexPlugin()
    }
    for _ in 0..<100 {
        if (await pluginSetupManager.callCounts()).connect > 0 { break }
        await Task.yield()
    }

    await viewModel.refreshCodexPluginSetup()
    await viewModel.refreshCodexPluginSetup()
    #expect((await pluginSetupManager.callCounts()).inspect == 0)

    await pluginSetupManager.resumeConnect()
    await connect.value

    #expect((await pluginSetupManager.callCounts()).connect == 1)
    #expect((await pluginSetupManager.callCounts()).inspect == 1)
    #expect(viewModel.codexPluginSetupState == .notInstalled)
    #expect(!viewModel.isCodexPluginOperationInFlight)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet coalesces repeated settings refreshes into a service operation final reload", .petLanguage(.korean))
@MainActor
func petOnboardingRefreshCoalescesDuringServiceMutation() async {
    let adapter = PetFakeOnboardingAdapter()
    adapter.state = .enabled
    adapter.blocksUnregister = true
    adapter.stateAfterUnregister = .notRegistered
    let (viewModel, transport) = petOnboardingViewModel(adapter: adapter)
    await viewModel.refreshOnboarding()

    let unregister = Task { @MainActor in
        await viewModel.unregisterOnboardingService()
    }
    for _ in 0..<100 where adapter.unregisterCalls == 0 {
        await Task.yield()
    }

    let statusCallsWhileBlocked = adapter.statusCalls
    await viewModel.refreshOnboarding()
    await viewModel.refreshOnboarding()
    #expect(adapter.statusCalls == statusCallsWhileBlocked)

    adapter.resumeUnregister()
    await unregister.value
    #expect(adapter.statusCalls == statusCallsWhileBlocked + 1)
    #expect(viewModel.onboardingServiceState == .notRegistered)
    #expect(!viewModel.isOnboardingOperationInFlight)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("A crossing project action cannot erase a failed service operation error", .petLanguage(.korean))
@MainActor
func petOnboardingFailureSurvivesRejectedCrossDomainMutation() async {
    let adapter = PetFakeOnboardingAdapter()
    adapter.state = .enabled
    adapter.configuredPaths = ["/tmp/blabee-pet-configured"]
    adapter.blocksUnregister = true
    adapter.stateAfterUnregister = .requiresApproval
    adapter.unregisterError = PetOnboardingTestError.injected
    let chooser = PetFakeProjectFolderChooser(
        result: URL(fileURLWithPath: "/tmp/blabee-pet-crossing", isDirectory: true)
    )
    let (viewModel, transport) = petOnboardingViewModel(adapter: adapter, chooser: chooser)
    await viewModel.refreshOnboarding()

    let unregister = Task { @MainActor in
        await viewModel.unregisterOnboardingService()
    }
    for _ in 0..<100 where adapter.unregisterCalls == 0 {
        await Task.yield()
    }

    await viewModel.refreshOnboarding()
    await viewModel.chooseAndEnableProject()
    #expect(chooser.calls == 0)
    #expect(adapter.enabledPaths.isEmpty)

    adapter.resumeUnregister()
    await unregister.value
    #expect(viewModel.onboardingServiceState == .requiresApproval)
    #expect(viewModel.onboardingError?.contains("injected") == true)
    #expect(!viewModel.isOnboardingOperationInFlight)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet onboarding exposes all service states and refresh never mutates", .petLanguage(.korean))
@MainActor
func petOnboardingStatesAndRefreshAreReadOnly() async {
    let adapter = PetFakeOnboardingAdapter()
    let (viewModel, transport) = petOnboardingViewModel(adapter: adapter)
    let expectations: [(PetServiceRegistrationState, Bool, Bool, Bool)] = [
        (.notRegistered, false, false, false),
        (.enabled, false, true, false),
        (.requiresApproval, false, true, true),
        (.notFound, false, false, false),
        (.unknown, false, false, false),
    ]

    for (state, canRegister, canUnregister, canOpenSettings) in expectations {
        adapter.state = state
        await viewModel.refreshOnboarding()
        #expect(viewModel.onboardingServiceState == state)
        #expect(viewModel.onboardingServiceState.displayTitle.isEmpty == false)
        #expect(viewModel.onboardingServiceState.displayDescription.isEmpty == false)
        #expect(viewModel.canRegisterOnboardingService == canRegister)
        #expect(viewModel.canUnregisterOnboardingService == canUnregister)
        #expect(viewModel.canOpenOnboardingSystemSettings == canOpenSettings)
        #expect(viewModel.showsLegacyServiceSettings == [.enabled, .requiresApproval, .unknown].contains(state))
    }

    #expect(adapter.registerCalls == 0)
    #expect(adapter.unregisterCalls == 0)
    #expect(adapter.openSystemSettingsCalls == 0)
    #expect(adapter.enabledPaths.isEmpty)
    #expect(adapter.disabledPaths.isEmpty)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet distinguishes service registration from Coordinator transport health", .petLanguage(.korean))
@MainActor
func petOnboardingSeparatesRegistrationAndRuntimeHealth() async throws {
    let adapter = PetFakeOnboardingAdapter()
    adapter.state = .enabled
    let (viewModel, transport) = petOnboardingViewModel(adapter: adapter)
    await viewModel.refreshOnboarding()

    #expect(viewModel.onboardingServiceState == .enabled)
    #expect(viewModel.coordinatorTransportError == nil)
    #expect(!viewModel.onboardingServiceNeedsRuntimeAttention)

    await transport.enqueueFailure(type: "get_state", code: "service_unreachable")
    await viewModel.refresh()

    #expect(viewModel.onboardingServiceState == .enabled)
    #expect(viewModel.coordinatorTransportError?.contains("service_unreachable") == true)
    #expect(viewModel.onboardingServiceNeedsRuntimeAttention)
    #expect(!viewModel.canRegisterOnboardingService)
    #expect(viewModel.canUnregisterOnboardingService)

    await transport.enqueue(type: "get_state", response: try petTestSnapshotData(cards: []))
    await viewModel.refresh()

    #expect(viewModel.onboardingServiceState == .enabled)
    #expect(viewModel.coordinatorTransportError == nil)
    #expect(!viewModel.onboardingServiceNeedsRuntimeAttention)
    #expect(await transport.requestCount(type: "get_state") == 2)
}

@Test("Pet onboarding initializes, applies snapshots, and changes screens without mutation", .petLanguage(.korean))
@MainActor
func petOnboardingPassivePathsDoNotMutate() async throws {
    let adapter = PetFakeOnboardingAdapter()
    let pluginSetupManager = PetFakeCodexPluginSetupManager()
    let (viewModel, transport) = petOnboardingViewModel(
        adapter: adapter,
        pluginSetupManager: pluginSetupManager
    )
    #expect(adapter.statusCalls == 0)
    #expect(adapter.configuredPathsCalls == 0)

    try viewModel.receiveSnapshotDataForTesting(petTestSnapshotData(
        cards: [PetTestCard(suffix: "passive")]
    ))
    #expect(adapter.statusCalls == 0)
    #expect(adapter.registerCalls == 0)
    #expect(adapter.unregisterCalls == 0)

    viewModel.beginShortcutSettings()
    #expect(viewModel.isEditingShortcuts)
    await viewModel.beginOnboarding()
    #expect(viewModel.isShowingOnboarding)
    #expect(!viewModel.isEditingShortcuts)
    viewModel.beginShortcutSettings()
    #expect(viewModel.isEditingShortcuts)
    #expect(!viewModel.isShowingOnboarding)

    #expect(adapter.registerCalls == 0)
    #expect(adapter.unregisterCalls == 0)
    #expect((await pluginSetupManager.callCounts()).inspect == 0)
    #expect((await pluginSetupManager.callCounts()).connect == 0)
    #expect((await pluginSetupManager.callCounts()).disconnect == 0)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet onboarding rejects new registration and preserves explicit removal of existing registration", .petLanguage(.korean))
@MainActor
func petOnboardingExplicitRegistrationActions() async {
    let adapter = PetFakeOnboardingAdapter()
    let (viewModel, transport) = petOnboardingViewModel(adapter: adapter)
    await viewModel.refreshOnboarding()
    adapter.stateAfterRegister = .requiresApproval

    await viewModel.registerOnboardingService()
    #expect(adapter.registerCalls == 0)
    #expect(viewModel.onboardingServiceState == .notRegistered)
    #expect(adapter.statusCalls == 1)

    await viewModel.registerOnboardingService()
    #expect(adapter.registerCalls == 0)

    adapter.state = .enabled
    adapter.stateAfterUnregister = .notRegistered
    await viewModel.refreshOnboarding()
    await viewModel.unregisterOnboardingService()
    #expect(adapter.unregisterCalls == 1)
    #expect(viewModel.onboardingServiceState == .notRegistered)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet onboarding never registers unseen services and unknown state remains fail closed", .petLanguage(.korean))
@MainActor
func petOnboardingApprovalAndFailClosedActions() async {
    let adapter = PetFakeOnboardingAdapter()
    adapter.configuredPaths = ["/tmp/blabee-pet-configured"]
    let chooser = PetFakeProjectFolderChooser(
        result: URL(fileURLWithPath: "/tmp/blabee-pet-new", isDirectory: true)
    )
    adapter.state = .requiresApproval
    let (viewModel, transport) = petOnboardingViewModel(adapter: adapter, chooser: chooser)
    await viewModel.refreshOnboarding()

    await viewModel.registerOnboardingService()
    #expect(adapter.registerCalls == 0)
    await viewModel.openOnboardingSystemSettings()
    #expect(adapter.openSystemSettingsCalls == 1)
    adapter.stateAfterUnregister = .notRegistered
    await viewModel.unregisterOnboardingService()
    #expect(adapter.unregisterCalls == 1)

    adapter.state = .notFound
    adapter.stateAfterRegister = .notRegistered
    await viewModel.refreshOnboarding()
    await viewModel.registerOnboardingService()
    #expect(adapter.registerCalls == 0)

    adapter.state = .unknown
    await viewModel.refreshOnboarding()
    await viewModel.registerOnboardingService()
    await viewModel.unregisterOnboardingService()
    await viewModel.openOnboardingSystemSettings()
    await viewModel.chooseAndEnableProject()
    await viewModel.disableConfiguredProject("/tmp/blabee-pet-configured")

    #expect(adapter.unregisterCalls == 1)
    #expect(adapter.registerCalls == 0)
    #expect(adapter.openSystemSettingsCalls == 1)
    #expect(chooser.calls == 0)
    #expect(adapter.enabledPaths.isEmpty)
    #expect(adapter.disabledPaths.isEmpty)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("A stale registration action cannot call even a failing registration adapter", .petLanguage(.korean))
@MainActor
func petOnboardingRefreshesAfterError() async {
    let adapter = PetFakeOnboardingAdapter()
    adapter.registerError = PetOnboardingTestError.injected
    adapter.stateAfterRegister = .requiresApproval
    let (viewModel, transport) = petOnboardingViewModel(adapter: adapter)
    await viewModel.refreshOnboarding()
    let statusCallsBeforeMutation = adapter.statusCalls

    await viewModel.registerOnboardingService()

    #expect(adapter.registerCalls == 0)
    #expect(adapter.statusCalls == statusCallsBeforeMutation)
    #expect(viewModel.onboardingServiceState == .notRegistered)
    #expect(viewModel.onboardingError == nil)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet service operations stay single-flight without blocking Plugin inspection", .petLanguage(.korean))
@MainActor
func petOnboardingSingleFlight() async {
    let adapter = PetFakeOnboardingAdapter()
    adapter.state = .enabled
    adapter.configuredPaths = ["/tmp/blabee-pet-configured"]
    adapter.blocksUnregister = true
    adapter.stateAfterUnregister = .notRegistered
    let chooser = PetFakeProjectFolderChooser(
        result: URL(fileURLWithPath: "/tmp/blabee-pet-new", isDirectory: true)
    )
    let pluginSetupManager = PetFakeCodexPluginSetupManager()
    let (viewModel, transport) = petOnboardingViewModel(
        adapter: adapter,
        chooser: chooser,
        pluginSetupManager: pluginSetupManager
    )
    await viewModel.refreshOnboarding()

    let first = Task { @MainActor in
        await viewModel.unregisterOnboardingService()
    }
    for _ in 0..<100 where adapter.unregisterCalls == 0 {
        await Task.yield()
    }
    #expect(viewModel.isOnboardingOperationInFlight)
    #expect(viewModel.isOnboardingServiceOperationInFlight)
    #expect(!viewModel.isCodexPluginOperationInFlight)
    #expect(!viewModel.isOnboardingProjectOperationInFlight)
    let duplicate = Task { @MainActor in
        await viewModel.unregisterOnboardingService()
    }
    await duplicate.value
    #expect(adapter.unregisterCalls == 1)

    let statusCallsWhileBlocked = adapter.statusCalls
    let configuredPathsCallsWhileBlocked = adapter.configuredPathsCalls
    await viewModel.refreshOnboarding()
    #expect(adapter.statusCalls == statusCallsWhileBlocked)
    #expect(adapter.configuredPathsCalls == configuredPathsCallsWhileBlocked)

    await viewModel.refreshCodexPluginSetup()
    await viewModel.chooseAndEnableProject()
    await viewModel.disableConfiguredProject("/tmp/blabee-pet-configured")
    #expect((await pluginSetupManager.callCounts()).inspect == 1)
    #expect(chooser.calls == 0)
    #expect(adapter.enabledPaths.isEmpty)
    #expect(adapter.disabledPaths.isEmpty)
    #expect(viewModel.isOnboardingServiceOperationInFlight)
    #expect(!viewModel.isCodexPluginOperationInFlight)
    #expect(!viewModel.isOnboardingProjectOperationInFlight)

    adapter.resumeUnregister()
    await first.value
    #expect(adapter.unregisterCalls == 1)
    #expect(!viewModel.isOnboardingOperationInFlight)
    #expect(viewModel.onboardingServiceState == .notRegistered)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet onboarding re-reads status and config after unregister fails", .petLanguage(.korean))
@MainActor
func petOnboardingRefreshesAfterUnregisterError() async {
    let adapter = PetFakeOnboardingAdapter()
    adapter.state = .enabled
    adapter.configuredPaths = ["/tmp/blabee-pet-configured"]
    adapter.stateAfterUnregister = .requiresApproval
    adapter.unregisterError = PetOnboardingTestError.injected
    let (viewModel, transport) = petOnboardingViewModel(adapter: adapter)
    await viewModel.refreshOnboarding()
    let statusCallsBeforeMutation = adapter.statusCalls
    let configuredPathsCallsBeforeMutation = adapter.configuredPathsCalls

    await viewModel.unregisterOnboardingService()

    #expect(adapter.unregisterCalls == 1)
    #expect(adapter.statusCalls == statusCallsBeforeMutation + 1)
    #expect(adapter.configuredPathsCalls == configuredPathsCallsBeforeMutation + 1)
    #expect(viewModel.onboardingServiceState == .requiresApproval)
    #expect(viewModel.configuredProjectPaths == ["/tmp/blabee-pet-configured"])
    #expect(viewModel.configuredProjectPathsAreAuthoritative)
    #expect(viewModel.onboardingError?.contains("injected") == true)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet onboarding writes projects only after chooser confirmation and explicit removal", .petLanguage(.korean))
@MainActor
func petOnboardingProjectActions() async throws {
    let adapter = PetFakeOnboardingAdapter()
    adapter.state = .enabled
    adapter.configuredPaths = ["/tmp/blabee-pet-existing"]
    let chooser = PetFakeProjectFolderChooser()
    let (viewModel, transport) = petOnboardingViewModel(adapter: adapter, chooser: chooser)
    await viewModel.refreshOnboarding()

    await viewModel.chooseAndEnableProject()
    #expect(chooser.calls == 1)
    #expect(adapter.enabledPaths.isEmpty)

    chooser.result = URL(fileURLWithPath: "/tmp/blabee-pet-new", isDirectory: true)
    await viewModel.chooseAndEnableProject()
    #expect(adapter.enabledPaths == ["/tmp/blabee-pet-new"])
    #expect(viewModel.configuredProjectPaths.contains("/tmp/blabee-pet-new"))

    try viewModel.receiveSnapshotDataForTesting(petTestSnapshotData(
        cards: [PetTestCard(suffix: "existing")]
    ))
    #expect(viewModel.activeProjectPaths == ["/tmp/blabee-pet-existing"])
    #expect(viewModel.configuredProjectPaths.contains("/tmp/blabee-pet-new"))
    #expect(!viewModel.activeProjectPaths.contains("/tmp/blabee-pet-new"))

    await viewModel.disableConfiguredProject("/tmp/blabee-pet-new")
    #expect(adapter.disabledPaths == ["/tmp/blabee-pet-new"])
    #expect(!viewModel.configuredProjectPaths.contains("/tmp/blabee-pet-new"))
    await viewModel.disableConfiguredProject("/tmp/not-configured")
    #expect(adapter.disabledPaths.count == 1)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet onboarding clears stale configured paths and blocks writes after a read failure", .petLanguage(.korean))
@MainActor
func petOnboardingConfiguredPathsFailClosedAfterReadFailure() async {
    let adapter = PetFakeOnboardingAdapter()
    adapter.state = .enabled
    adapter.configuredPaths = ["/tmp/blabee-pet-stale"]
    let chooser = PetFakeProjectFolderChooser(
        result: URL(fileURLWithPath: "/tmp/blabee-pet-new", isDirectory: true)
    )
    let (viewModel, transport) = petOnboardingViewModel(adapter: adapter, chooser: chooser)
    await viewModel.refreshOnboarding()
    #expect(viewModel.configuredProjectPathsAreAuthoritative)
    #expect(viewModel.configuredProjectPaths == ["/tmp/blabee-pet-stale"])

    adapter.configuredPathsError = PetOnboardingTestError.injected
    await viewModel.refreshOnboarding()
    #expect(!viewModel.configuredProjectPathsAreAuthoritative)
    #expect(viewModel.configuredProjectPaths.isEmpty)
    #expect(!viewModel.canMutateOnboardingProjects)
    #expect(viewModel.onboardingError?.contains("injected") == true)

    await viewModel.chooseAndEnableProject()
    await viewModel.disableConfiguredProject("/tmp/blabee-pet-stale")
    #expect(chooser.calls == 0)
    #expect(adapter.enabledPaths.isEmpty)
    #expect(adapter.disabledPaths.isEmpty)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("Pet onboarding keeps snapshot-only active paths visible until restart", .petLanguage(.korean))
@MainActor
func petOnboardingDistinguishesActiveOnlyProjectPaths() async throws {
    let activePath = "/tmp/blabee-pet-restart-pending"
    let adapter = PetFakeOnboardingAdapter()
    adapter.state = .enabled
    adapter.configuredPaths = [activePath]
    let (viewModel, transport) = petOnboardingViewModel(adapter: adapter)
    await viewModel.refreshOnboarding()
    try viewModel.receiveSnapshotDataForTesting(petTestSnapshotData(
        cards: [PetTestCard(suffix: "restart-pending")]
    ))
    #expect(viewModel.activeProjectPaths == [activePath])
    #expect(viewModel.activeOnlyProjectPaths.isEmpty)

    adapter.configuredPaths = []
    await viewModel.refreshOnboarding()
    #expect(viewModel.configuredProjectPathsAreAuthoritative)
    #expect(viewModel.configuredProjectPaths.isEmpty)
    #expect(viewModel.activeProjectPaths == [activePath])
    #expect(viewModel.activeOnlyProjectPaths == [activePath])
    #expect(await transport.requestCount(type: "get_state") == 0)
}

private func petAllFoldersSnapshot() throws -> PetSnapshot {
    var object = petTestSnapshotObject(cards: [])
    object["projects"] = [["project_id": "project_all", "cwd": "/", "enabled": true] as [String: Any]]
    return try PetSnapshot.parse(petTestData(object))
}

@Test("The all-folders switch writes only its own entry and hides folder editing while it is on", .petLanguage(.korean))
@MainActor
func petOnboardingAllFoldersSwitch() async throws {
    let existing = "/tmp/blabee-pet-existing"
    let adapter = PetFakeOnboardingAdapter()
    adapter.configuredPaths = [existing]
    let chooser = PetFakeProjectFolderChooser(result: URL(fileURLWithPath: "/tmp/blabee-pet-new", isDirectory: true))
    let (viewModel, transport) = petOnboardingViewModel(adapter: adapter, chooser: chooser)
    await viewModel.refreshOnboarding()
    #expect(!viewModel.configuredScopeIsAllFolders && viewModel.canEditProjectFolders)

    viewModel.setAllFoldersScope(true)
    #expect(adapter.allFoldersChanges == [true])
    #expect(viewModel.configuredProjectPaths == ["/", existing])
    #expect(viewModel.configuredScopeIsAllFolders)
    // The folders below stay saved and listed; "/" itself is never a row.
    #expect(PetProjectScopeSettings(configuredPaths: viewModel.configuredProjectPaths, areAuthoritative: true).folders
        == [existing])
    #expect(!viewModel.canEditProjectFolders)
    // Hidden controls do nothing even if an old view still invokes them.
    await viewModel.chooseAndEnableProject()
    await viewModel.disableConfiguredProject(existing)
    await viewModel.disableConfiguredProject("/")
    #expect(chooser.calls == 0 && adapter.enabledPaths.isEmpty && adapter.disabledPaths.isEmpty)
    #expect(viewModel.configuredProjectPaths == ["/", existing])

    viewModel.setAllFoldersScope(false)
    #expect(adapter.allFoldersChanges == [true, false])
    #expect(viewModel.configuredProjectPaths == [existing])
    #expect(!viewModel.configuredScopeIsAllFolders && viewModel.canEditProjectFolders)
    #expect(adapter.enabledPaths.isEmpty && adapter.disabledPaths.isEmpty)
    #expect(await transport.requestCount(type: "get_state") == 0)
}

@Test("The all-folders switch reports a failed save and never writes over an unreadable scope", .petLanguage(.korean))
@MainActor
func petOnboardingAllFoldersSwitchFailsClosed() async {
    let adapter = PetFakeOnboardingAdapter()
    adapter.configuredPaths = ["/tmp/blabee-pet-existing"]
    let (viewModel, _) = petOnboardingViewModel(adapter: adapter)
    await viewModel.refreshOnboarding()
    adapter.allFoldersError = PetOnboardingTestError.injected
    viewModel.setAllFoldersScope(true)
    #expect(adapter.allFoldersChanges == [true])
    #expect(viewModel.configuredProjectPaths == ["/tmp/blabee-pet-existing"])
    #expect(!viewModel.configuredScopeIsAllFolders)
    #expect(viewModel.onboardingError?.contains("injected") == true)

    adapter.allFoldersError = nil
    adapter.configuredPathsError = PetOnboardingTestError.injected
    await viewModel.refreshOnboarding()
    #expect(!viewModel.canMutateOnboardingProjects)
    viewModel.setAllFoldersScope(true)
    viewModel.setAllFoldersScope(false)
    #expect(adapter.allFoldersChanges == [true])
}

@Test("A saved all-folders scope compares by what the service applies, in both directions", .petLanguage(.korean))
@MainActor
func petOnboardingAllFoldersComparesEffectiveScope() async throws {
    let home = "/tmp/blabee-pet-home"
    let adapter = PetFakeOnboardingAdapter()
    adapter.configuredPaths = ["/", home]
    let (viewModel, _) = petOnboardingViewModel(
        adapter: adapter,
        pluginSetupManager: PetFakeCodexPluginSetupManager(inspectState: .installedNeedsHookReview(version: "0.1.0")),
        hookReadinessManager: PetTrustedOnboardingHookManager()
    )
    await viewModel.refreshAllOnboardingSettings()
    viewModel.applySnapshotForTesting(try petAllFoldersSnapshot())
    #expect(viewModel.activeProjectPaths == ["/"])
    #expect(!viewModel.projectSettingsNeedRestart)
    #expect(viewModel.activeOnlyProjectPaths.isEmpty)
    #expect(viewModel.connectionReadiness.status == .awaitingVerification)
    #expect(viewModel.connectionReadiness.checks.first(where: { $0.id == "projects" })?.state == .confirmed)
    // Hook trust is asked in the account home, and only there.
    #expect(viewModel.hookReadinessProjectPaths == [home])
    await viewModel.checkCodexHooks()
    #expect(viewModel.codexHookReadiness == .trusted)
    #expect(viewModel.connectionReadiness.checks.first(where: { $0.id == "hooks" })?.detail.contains(home) == true)

    // Turned off while the service still applies all folders.
    viewModel.setAllFoldersScope(false)
    #expect(viewModel.configuredProjectPaths == [home])
    #expect(viewModel.projectSettingsNeedRestart)
    #expect(viewModel.activeOnlyProjectPaths == ["/"])
    #expect(viewModel.connectionReadiness.status == .needsRestart)

    // Saved again while a service still applies only the home.
    viewModel.setAllFoldersScope(true)
    #expect(!viewModel.projectSettingsNeedRestart)
    try viewModel.receiveSnapshotDataForTesting(petTestSnapshotData(cards: [PetTestCard(suffix: "home")]))
    #expect(viewModel.activeProjectPaths == [home])
    #expect(viewModel.projectSettingsNeedRestart)
    #expect(viewModel.activeOnlyProjectPaths.isEmpty)
}

@Test("Settings shows all folders as a switch above a dimmed list, never as a folder row", .petLanguage(.korean))
func petProjectScopeSettingsPresentation() {
    let on = PetProjectScopeSettings(configuredPaths: ["/", "/Users/fixture", "/Users/fixture/a"], areAuthoritative: true)
    #expect(on.allFoldersEnabled)
    #expect(on.folders == ["/Users/fixture", "/Users/fixture/a"])
    #expect(!on.showsFolderEditing)
    #expect(on.listCaption == "끄면 이 폴더에서만 받습니다.")

    let off = PetProjectScopeSettings(configuredPaths: ["/Users/fixture"], areAuthoritative: true)
    #expect(!off.allFoldersEnabled && off.showsFolderEditing)
    #expect(off.folders == ["/Users/fixture"] && off.listCaption == nil)

    // Nothing was saved below it: turning it off leaves an empty list.
    let only = PetProjectScopeSettings(configuredPaths: ["/"], areAuthoritative: true)
    #expect(only.allFoldersEnabled && only.folders.isEmpty && !only.showsFolderEditing)
    #expect(only.listCaption == "끄면 선택지를 받을 폴더가 없습니다.")

    let empty = PetProjectScopeSettings(configuredPaths: [], areAuthoritative: true)
    #expect(!empty.allFoldersEnabled && empty.showsFolderEditing && empty.folders.isEmpty)

    // An unreadable scope is never presented as on, and offers no editing.
    let unknown = PetProjectScopeSettings(configuredPaths: ["/"], areAuthoritative: false)
    #expect(!unknown.allFoldersEnabled && !unknown.showsFolderEditing && unknown.folders.isEmpty)
}

@Test("The product adapter saves all folders above the account home it was given, through the dedicated path")
@MainActor
func petLiveOnboardingAdapterAllFolders() throws {
    let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
        .appendingPathComponent("pla-\(UUID().uuidString.prefix(8))", isDirectory: true)
    let applicationSupport = root.appendingPathComponent("Application Support", isDirectory: true)
    let bundle = root.appendingPathComponent(BlabeeProductProfile.current.appBundleName, isDirectory: true)
    let home = root.appendingPathComponent("home", isDirectory: true)
    for directory in [applicationSupport, home,
                      bundle.appendingPathComponent("Contents/Resources/Contracts/v1", isDirectory: true)] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    defer { try? FileManager.default.removeItem(at: root) }
    let environment = ProductServiceEnvironment(
        invocation: ProductInvocationEnvironment(
            bundleIdentifier: BlabeeProductProfile.current.bundleIdentifier,
            bundleName: BlabeeProductProfile.current.displayName,
            bundleExecutable: "blabee-coordinator",
            bundleURL: bundle,
            executableURL: bundle.appendingPathComponent("Contents/MacOS/blabee-coordinator", isDirectory: false)
        ),
        resourceURL: bundle.appendingPathComponent("Contents/Resources", isDirectory: true),
        applicationSupportURL: applicationSupport
    )
    let savedHome = "/private" + home.path
    let adapter = try PetLiveOnboardingAdapter(environment: environment, accountHome: { home.path })

    #expect(try adapter.configuredProjectPathsIfPresent() == nil)
    #expect(try adapter.accountHomeDirectoryPath() == savedHome)
    // Nothing is saved without a scope to change.
    #expect(try !adapter.migrateHomeDefaultScopeToAllFolders())
    #expect(try adapter.configuredProjectPathsIfPresent() == nil)

    try adapter.initializeDefaultProjectScopeIfMissing()
    #expect(try adapter.configuredProjectPathsIfPresent() == ["/", savedHome])
    try adapter.setAllFoldersScope(false)
    #expect(try adapter.configuredProjectPathsIfPresent() == [savedHome])
    // A saved scope never receives the default again.
    try adapter.initializeDefaultProjectScopeIfMissing()
    #expect(try adapter.configuredProjectPathsIfPresent() == [savedHome])

    #expect(try adapter.migrateHomeDefaultScopeToAllFolders())
    #expect(try adapter.configuredProjectPathsIfPresent() == ["/", savedHome])
    #expect(try !adapter.migrateHomeDefaultScopeToAllFolders())
    try adapter.setAllFoldersScope(false)
    try adapter.setAllFoldersScope(true)
    #expect(try adapter.configuredProjectPathsIfPresent() == ["/", savedHome])
    // Choosing "/" as an ordinary folder is still refused.
    var rootError: String?
    do { try adapter.enableProject(at: "/") } catch { rootError = (error as? CoordinatorError)?.code }
    #expect(rootError == "project_settings_project_invalid")
    #expect(try adapter.configuredProjectPathsIfPresent() == ["/", savedHome])
}

@Test("The Projects tab draws with all folders on, off and with nothing saved below it", .petLanguage(.korean))
@MainActor
func petProjectsTabRendersAllFoldersStates() async throws {
    for saved in [["/", "/tmp/blabee-pet-home", "/projects/very-long-workspace-name/gannet"], ["/"], ["/tmp/blabee-pet-home"]] {
        let adapter = PetFakeOnboardingAdapter()
        adapter.configuredPaths = saved
        let (viewModel, _) = petOnboardingViewModel(adapter: adapter)
        await viewModel.beginOnboarding()
        viewModel.selectSettingsTab(.projects)
        #expect(viewModel.selectedSettingsTab == .projects)
        viewModel.applySnapshotForTesting(try petAllFoldersSnapshot())
        let content = PetRootView(viewModel: viewModel, usesSystemGlassSurface: false)
            .environment(\.colorScheme, .light)
            .frame(width: PetPanelSizePolicy.width, height: PetPanelSizePolicy.expandedHeight)
            .background(Color.white)
        let hosting = NSHostingView(rootView: content)
        hosting.appearance = NSAppearance(named: .aqua)
        hosting.frame = NSRect(origin: .zero, size: PetPanelSizePolicy.expandedSize)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.effectiveAppearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        }
        var sampledColors: Set<String> = []
        for y in stride(from: bitmap.pixelsHigh / 5, to: bitmap.pixelsHigh * 3 / 5, by: 8) {
            for x in stride(from: bitmap.pixelsWide / 8, to: bitmap.pixelsWide * 7 / 8, by: 8) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) {
                    sampledColors.insert("\(Int(color.redComponent * 255)),\(Int(color.greenComponent * 255)),\(Int(color.blueComponent * 255))")
                }
            }
        }
        // Drawing must not change the saved scope or leave an error behind.
        #expect(sampledColors.count > 12)
        #expect(hosting.fittingSize.width <= PetPanelSizePolicy.width + 1)
        #expect(adapter.allFoldersChanges.isEmpty && adapter.enabledPaths.isEmpty && adapter.disabledPaths.isEmpty)
        #expect(viewModel.onboardingError == nil)
        if let directory = ProcessInfo.processInfo.environment["BLABEE_READINESS_RENDER_DIRECTORY"] {
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent("projects-\(saved.count)-\(saved.contains("/") ? "all" : "chosen").png"))
        }
    }
}
