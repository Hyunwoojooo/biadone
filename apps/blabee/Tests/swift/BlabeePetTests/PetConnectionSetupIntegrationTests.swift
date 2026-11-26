import CoordinatorSwift
import Foundation
import Testing
@testable import BlabeeCoordinator

@MainActor
private final class SetupIntegrationPreferences: PetAppServicePreferenceStoring {
    var enabled = false
}

/// Stands in for the user's preferences. Values live only in this object, so
/// no preferences domain is read or written and nothing is left on disk.
/// Shared with the auto-maintain tests in this target.
final class SetupIntegrationDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    init(values: [String: Any] = [:]) {
        self.values = values
        super.init(suiteName: nil)!
    }
    override func object(forKey defaultName: String) -> Any? { values[defaultName] }
    override func bool(forKey defaultName: String) -> Bool { values[defaultName] as? Bool ?? false }
    override func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
    override func set(_ value: Bool, forKey defaultName: String) { values[defaultName] = value }
    override func removeObject(forKey defaultName: String) { values[defaultName] = nil }
}

@MainActor
private final class SetupIntegrationChild: AppOwnedServiceChild {
    var isRunning = true
    var hasPublishedService = true
    var petSelectorCredential: String? { String(repeating: "a", count: 64) }
    var terminationSummary: String?
    var stops = 0
    func stop() async { stops += 1; isRunning = false }
}

@MainActor
private final class SetupIntegrationEnvironment: PetOnboardingAdapting, PetProjectFolderChoosing, AppOwnedServiceLaunching {
    let child = SetupIntegrationChild()
    var scopeIsSaved = false
    var projects: [String] = [] { didSet { scopeIsSaved = true } }
    var scopeReadFails = false
    var defaultScopeFails = false
    var scopeAppearingDuringInitialization: [String]?
    let defaultHome = "/tmp/blabee-one-click-home"
    var defaultInitializations = 0
    var homeMigrations = 0
    var migrationFails = false
    var homeReadFails = false
    var allFoldersChanges: [Bool] = []
    var activeProjects: [String] = []
    var events: [String] = []
    var launches = 0
    var folderChoices = 0
    var launchRequests = 0
    var registrationState: PetServiceRegistrationState = .notRegistered
    var unregisterChangesRegistration = false
    var configuredFolder: URL? = URL(fileURLWithPath: "/tmp/blabee-one-click-project")
    func serviceRegistrationState() -> PetServiceRegistrationState { registrationState }
    func configuredProjectPaths() throws -> [String] { projects }
    func configuredProjectPathsIfPresent() throws -> [String]? {
        if scopeReadFails { throw PetTestError.injected("scope_read_failed") }
        return scopeIsSaved ? projects : nil
    }
    func initializeDefaultProjectScopeIfMissing() throws {
        defaultInitializations += 1
        if defaultScopeFails { throw PetTestError.injected("scope_write_failed") }
        if let appeared = scopeAppearingDuringInitialization { projects = appeared }
        guard !scopeIsSaved else { return }
        events.append("defaultFolder")
        projects = ["/", defaultHome]
    }
    func accountHomeDirectoryPath() throws -> String {
        if homeReadFails { throw PetTestError.injected("home_read_failed") }
        return defaultHome
    }
    func migrateHomeDefaultScopeToAllFolders() throws -> Bool {
        homeMigrations += 1
        if migrationFails { throw PetTestError.injected("scope_migration_failed") }
        guard scopeIsSaved, projects == [defaultHome] else { return false }
        events.append("migrateHome")
        projects = ["/", defaultHome]
        return true
    }
    func setAllFoldersScope(_ enabled: Bool) throws {
        allFoldersChanges.append(enabled)
        if enabled {
            if !scopeIsSaved { projects = ["/", defaultHome] }
            else if !projects.contains("/") { projects = ["/"] + projects }
        } else if projects.contains("/") {
            projects.removeAll { $0 == "/" }
        }
    }
    func registerService() throws { events.append("register") }
    func unregisterService() async throws {
        events.append("unregister")
        if unregisterChangesRegistration { registrationState = .notRegistered }
    }
    func openSystemSettingsLoginItems() {}
    func enableProject(at path: String) throws { events.append("folder"); projects.append(path) }
    func disableProject(at path: String) throws { projects.removeAll { $0 == path } }
    func chooseProjectFolder() -> URL? { folderChoices += 1; return configuredFolder }
    func launch() throws -> any AppOwnedServiceChild {
        // Like the real service: a saved "/" becomes the one applied project.
        events.append("launch"); launches += 1; activeProjects = CoordinatorProjectScope.effective(projects)
        return child
    }
}

private actor SetupIntegrationInspectionGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var observers: [CheckedContinuation<Void, Never>] = []
    private var released = false
    func pause() async {
        guard !released else { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            let waiting = observers; observers.removeAll()
            for observer in waiting { observer.resume() }
        }
    }
    func waitForPause() async {
        guard continuation == nil else { return }
        await withCheckedContinuation { observers.append($0) }
    }
    func release() { released = true; continuation?.resume(); continuation = nil }
    var isPaused: Bool { continuation != nil }
    /// For work that might never reach the gate: a test that waits for it
    /// then fails instead of hanging the run.
    func isReached(within seconds: Int = 2) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while continuation == nil, ContinuousClock.now < deadline { await Task.yield() }
        return continuation != nil
    }
}

private actor SetupIntegrationCodex: CodexPluginSetupManaging {
    var state: CodexPluginSetupState
    var failConnect = false
    var connects = 0
    var inspections = 0
    var rechecks = 0
    var qualifiedState: CodexPluginSetupState = .notInstalled
    var inspectionGate: SetupIntegrationInspectionGate?
    var recheckGate: SetupIntegrationInspectionGate?
    var connectionGate: SetupIntegrationInspectionGate?
    /// The Plugin version in the app's own files. Reading it runs no Codex,
    /// so it is counted apart from the inspections.
    var bundledVersion: String? = "0.1.4"
    var bundledVersionReads = 0
    init(_ state: CodexPluginSetupState) { self.state = state }
    func setState(_ value: CodexPluginSetupState) { state = value }
    func setBundledVersion(_ value: String?) { bundledVersion = value }
    func bundledPluginVersion() async -> String? {
        bundledVersionReads += 1
        return bundledVersion
    }
    func setFailure() { failConnect = true }
    func setGate(_ gate: SetupIntegrationInspectionGate) { inspectionGate = gate }
    func setRecheckGate(_ gate: SetupIntegrationInspectionGate) { recheckGate = gate }
    func setConnectionGate(_ gate: SetupIntegrationInspectionGate) { connectionGate = gate }
    func setQualifiedState(_ value: CodexPluginSetupState) { qualifiedState = value }
    func inspect() async -> CodexPluginSetupState {
        inspections += 1
        await inspectionGate?.pause()
        return state
    }
    func recheckNativeExecutableWithReport() async -> CodexPluginCheckResult {
        rechecks += 1
        await recheckGate?.pause()
        state = qualifiedState
        return .init(state: state)
    }
    func connect() async -> CodexPluginSetupState {
        connects += 1
        await connectionGate?.pause()
        state = failConnect ? .error(code: "test_connect_failed") : .installedNeedsHookReview(version: "0.1.3")
        return state
    }
    func disconnect() async -> CodexPluginSetupState { state }
    func migrateLegacyInstallation(confirmation: CodexPluginSetupLegacyMigrationConfirmation) async -> CodexPluginSetupState { state }
}

private actor SetupIntegrationClaude {
    var saved = false
    var enables = 0
    var inspections = 0
    /// Setup that is broken rather than off. Reported until an enable succeeds.
    var broken: ClaudeAutoConnectSetup.Inspection?
    var enableFails = false
    var inspectionGate: SetupIntegrationInspectionGate?
    func setGate(_ gate: SetupIntegrationInspectionGate) { inspectionGate = gate }
    func setBroken(_ inspection: ClaudeAutoConnectSetup.Inspection, enableFails: Bool = false) {
        broken = inspection
        self.enableFails = enableFails
    }
    func inspect() async -> ClaudeAutoConnectSetup.Inspection {
        inspections += 1
        await inspectionGate?.pause()
        return state()
    }
    private func state() -> ClaudeAutoConnectSetup.Inspection {
        if let broken { return broken }
        return .init(isEnabled: saved, canEnable: !saved, canDisable: saved,
                     detail: "test setup", canLaunch: true)
    }
    func enable() -> ClaudeAutoConnectSetup.Inspection {
        enables += 1
        if !enableFails { saved = true; broken = nil }
        return state()
    }
    var repairs = 0
    /// The user takes the block out of .zshrc after the check found it and
    /// before the repair looks again.
    var blockRemovedBeforeRepair = false
    func removeBlockBeforeRepair() { blockRemovedBeforeRepair = true }
    /// Like the real repair-only enable: it restores setup whose block is
    /// still there, and never turns on setup that is off.
    func repair() -> ClaudeAutoConnectSetup.Inspection {
        repairs += 1
        if blockRemovedBeforeRepair { broken = nil; saved = false; return state() }
        let blockIsThere = saved || broken?.needsShimRepair == true || broken?.needsSetupRefresh == true
        if blockIsThere, !enableFails { saved = true; broken = nil }
        return state()
    }
}

private actor SetupIntegrationHooks: PetHookReadinessManaging {
    var state: PetHookReadinessState = .trusted
    var calls = 0
    var projects: [String] = []
    var inspectionGate: SetupIntegrationInspectionGate?
    func setState(_ value: PetHookReadinessState) { state = value }
    func setGate(_ gate: SetupIntegrationInspectionGate) { inspectionGate = gate }
    func inspect(projectURL: URL) async -> PetHookReadinessState {
        calls += 1
        projects.append(projectURL.path)
        let result = state
        await inspectionGate?.pause()
        return result
    }
}

@MainActor private final class SetupIntegrationCompletion { var done = false }

private struct SetupIntegrationSuggestions: BlabeeSuggestionModeStoring {
    func load() -> BlabeeSuggestionModeLoadResult { .init(mode: .smart, diagnostic: nil) }
    func save(_: BlabeeSuggestionMode) {}
}

private actor SetupIntegrationTransport: PetProviderControlling {
    let read: @MainActor @Sendable () throws -> PetSnapshot
    var requests: [(String, Data)] = []
    var controls = 0
    var responses: [Data: PetSnapshot] = [:]
    var requestGate: SetupIntegrationInspectionGate?
    init(read: @escaping @MainActor @Sendable () throws -> PetSnapshot) { self.read = read }
    func pauseNextRequest(_ gate: SetupIntegrationInspectionGate) { requestGate = gate }
    func request(type: String, payload: Data) async throws -> Data {
        requests.append((type, payload))
        guard type == "get_state" else { throw PetTestError.injected("unexpected_mutation") }
        let response = Data("fixture-\(requests.count)".utf8)
        responses[response] = try await read()
        let gate = requestGate
        requestGate = nil
        await gate?.pause()
        return response
    }
    func decodeSnapshot(_ data: Data) async throws -> PetSnapshot {
        guard let observed = responses[data] else { throw PetTestError.injected("no_snapshot") }
        return observed
    }
    func selectSession(_ session: PetProviderSession) async throws { controls += 1 }
    func checkConnection(_ context: PetProviderContext) async throws { controls += 1 }
    func disconnect(_ context: PetProviderContext) async throws { controls += 1 }
    func onlyReadRequests() -> Bool { requests.allSatisfy { $0.0 == "get_state" && $0.1 == Data("{}".utf8) } }
    func latestRequestIsReadOnly() -> Bool { requests.last?.0 == "get_state" && requests.last?.1 == Data("{}".utf8) }
}

@MainActor
private final class SetupIntegrationHarness {
    static let incarnation = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    let environment = SetupIntegrationEnvironment()
    let claude: SetupIntegrationClaude
    let connection: PetClaudeConnectionController
    let codex: SetupIntegrationCodex
    let hooks = SetupIntegrationHooks()
    let service: PetAppServiceController
    let defaults: SetupIntegrationDefaults
    var migrationRecorded: Bool { defaults.bool(forKey: PetViewModel.allFoldersMigratedDefaultsKey) }
    var failRead = false
    var rows: [PetProviderSession] = []
    var observations: [PetProviderInboxSession] = []
    var omitCodexEvidence = false
    lazy var transport = SetupIntegrationTransport { [unowned self] in
        guard service.enabled, service.mayQueryCoordinator, !failRead else {
            throw PetTestError.injected("fixture_service_unavailable")
        }
        var object = petTestSnapshotObject(cards: [])
        object["projects"] = environment.activeProjects.enumerated().map { index, path in
            ["project_id": "project_\(index)", "cwd": path, "enabled": true] as [String: Any]
        }
        var snapshot = try PetSnapshot.parse(petTestData(object))
        snapshot.providerDirectory = .init(serviceGeneration: service.generation, serviceIncarnation: Self.incarnation)
        snapshot.providerSessions = rows
        snapshot.providerInbox = .init(entries: [], sessions: observations, arrivalOrderComplete: true,
            codexSettings: omitCodexEvidence ? nil : .init(snapshot: snapshot))
        return snapshot
    }
    lazy var model = PetViewModel(transport: transport, externalApplicationOpener: PetFakeApplicationOpener(),
        connectClaude: { [environment] native, terminal in
            environment.launchRequests += 1
            return .init(nativeSessionID: native, project: URL(fileURLWithPath: "/tmp/claude-ordinary"), terminal: terminal)
        }, claudeConnection: connection, connectionDefaults: defaults,
        connectionSetupPollLimit: 2, connectionSetupPollIntervalNanoseconds: 1,
        onboardingAdapter: environment, appService: service, codexPluginSetupManager: codex,
        hookReadinessManager: hooks, suggestionModeStore: SetupIntegrationSuggestions(),
        projectFolderChooser: environment)

    init(codex: CodexPluginSetupState = .error(code: "codex_native_not_installed"), serviceEnabled: Bool = false,
         defaults: SetupIntegrationDefaults = SetupIntegrationDefaults()) {
        self.defaults = defaults
        let setup = SetupIntegrationClaude()
        claude = setup
        connection = PetClaudeConnectionController(inspect: { await setup.inspect() },
            enable: { await setup.enable() }, disable: { await setup.inspect() },
            repair: { await setup.repair() }, waitNoticeNanoseconds: 60_000_000_000)
        self.codex = SetupIntegrationCodex(codex)
        let environment = self.environment
        let preferences = SetupIntegrationPreferences()
        preferences.enabled = serviceEnabled
        service = PetAppServiceController(launcher: environment, preference: preferences,
                                         registration: { environment.registrationState })
    }

    func begin(_ selected: Set<PetConnectionSetupProvider>) {
        model.beginFirstRunSetup()
        select(selected)
    }

    /// The saved tool selection of a user who finished onboarding earlier.
    func select(_ selected: Set<PetConnectionSetupProvider>) {
        for provider in PetConnectionSetupProvider.allCases {
            model.setConnectionProviderSelected(provider, selected: selected.contains(provider))
        }
    }

    /// The saved auto-maintain choice: nil while the user has not decided.
    var savedAutoMaintain: Bool? { defaults.object(forKey: PetConnectionAutoMaintainStore.defaultsKey) as? Bool }
    var noticeKinds: [PetConnectionMaintenanceNotice.Kind] { model.connectionMaintenanceNotices.map(\.kind) }

    /// The installed Plugin version a check the user started last read.
    var seenPluginVersion: String? { defaults.object(forKey: PetCodexPluginVersionStore.defaultsKey) as? String }

    /// Everything auto-maintain could write or run, counted in one place.
    /// The three Codex runs are its Plugin check, its Hook check and the
    /// check of its executable; auto-maintain makes none of them.
    func writesAndRuns() async -> [String: Int] {
        ["claude.enable": await claude.enables, "claude.repair": await claude.repairs,
         "codex.connect": await codex.connects, "codex.inspect": await codex.inspections,
         "codex.recheck": await codex.rechecks, "hooks.inspect": await hooks.calls,
         "scope.default": environment.defaultInitializations,
         "scope.move": environment.homeMigrations, "scope.switch": environment.allFoldersChanges.count,
         "folder.panel": environment.folderChoices, "terminal": environment.launchRequests,
         "service.stop": environment.child.stops]
    }
    static let noWritesOrRuns = ["claude.enable": 0, "claude.repair": 0, "codex.connect": 0, "codex.inspect": 0,
                                 "codex.recheck": 0, "hooks.inspect": 0, "scope.default": 0,
                                 "scope.move": 0, "scope.switch": 0, "folder.panel": 0, "terminal": 0, "service.stop": 0]

    func readyRow(incarnation: String = incarnation, generation: UInt64 = 1) -> PetProviderSession {
        .init(id: "claude:fixture", context: .init(provider: .claude,
            scopeID: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", serviceIncarnation: incarnation,
            sessionIncarnation: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
            authorityEpoch: "dddddddd-dddd-4ddd-8ddd-dddddddddddd", uiGeneration: generation),
            projectID: "project_claude", sessionID: "session_claude", cwd: "/tmp/claude-ordinary",
            state: "ready", title: "Claude", nativeSessionID: UUID().uuidString.lowercased())
    }

    func entry(_ row: PetProviderSession) -> PetProviderInboxSession {
        .init(session: row, status: .init(provider: .claude, scopeID: row.context.scopeID,
            sessionID: row.sessionID, cwd: row.cwd, bridgeConnected: true, ready: true,
            selectionEnabled: true, latestOutcome: nil), diagnostic: nil)
    }
}

@Suite("Unified connection uses existing adapters without consuming cards")
@MainActor
struct PetConnectionSetupIntegrationTests {
    @Test("An observed storage failure reaches onboarding and stays actionable without setup writes")
    func failedServiceIsNotHiddenByAvailableCodex() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        h.begin([.codex])
        h.service.enable()
        h.environment.child.terminationSummary = "freshness_storage_missing"
        h.environment.child.isRunning = false
        h.service.checkChildBeforePolling()
        let events = h.environment.events

        await h.model.refreshConnectionSetup()
        #expect(h.model.connectionSetup.serviceIssue?.contains("freshness_storage_missing") == true)
        #expect(h.model.connectionSetup.serviceIssue == h.model.connectionReadiness.checks.first(where: { $0.id == "service" })?.detail)
        #expect(h.model.connectionSetup.phase == .failed)
        for _ in 0..<2 {
            await h.model.refreshFirstRunSetup(inspectSettings: false)
            await h.model.refreshConnectionSetup()
        }
        await h.model.connectSelectedProviders()

        #expect(h.model.connectionSetup.detail.contains("freshness_storage_missing"))
        #expect(!h.model.isConnectionSetupReady)
        #expect(h.environment.events == events && h.environment.folderChoices == 0)
        #expect(await h.codex.connects == 0)
        #expect(await h.claude.enables == 0)
        #expect(h.environment.launchRequests == 0)

        // Only the fake service is restarted. Fresh verified evidence can
        // clear its failure before any provider settings have been written.
        h.environment.child.isRunning = true
        h.environment.child.terminationSummary = nil
        await h.service.restart()
        await h.model.refreshFirstRunSetup(inspectSettings: false)
        #expect(h.model.connectionSetup.serviceIssue == nil)
        #expect(h.model.connectionSetup.state(for: .codex).status == .available)
        #expect(!h.model.isConnectionSetupReady)
        #expect(await h.codex.connects == 0)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Disabled, stopped and starting services do not become fatal onboarding issues",
          arguments: ["disabled", "stopped", "starting"])
    func normalBootstrapHasNoObservedServiceIssue(_ initial: String) async {
        let h = SetupIntegrationHarness(codex: .notInstalled, serviceEnabled: initial == "stopped")
        h.environment.child.hasPublishedService = false
        if initial == "starting" { h.service.enable() }
        h.begin([.codex])

        await h.model.refreshConnectionSetup()

        #expect(h.model.connectionSetup.serviceIssue == nil)
        #expect(h.model.connectionSetup.phase == .idle)
        #expect(h.model.connectionSetup.availableProviders == [.codex])
        #expect(!h.model.isConnectionSetupReady)
        #expect(await h.codex.connects == 0 && h.environment.folderChoices == 0)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Blocked legacy service state is reported without automatic restart or configuration")
    func blockedServiceIsVisible() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        h.environment.registrationState = .enabled
        h.begin([.codex])
        h.service.enable()

        await h.model.refreshConnectionSetup()
        await h.model.connectSelectedProviders()

        #expect(h.model.connectionSetup.serviceIssue == h.model.appOwnedServiceDetail)
        #expect(h.model.connectionSetup.phase == .failed && !h.model.isConnectionSetupReady)
        #expect(h.environment.launches == 0 && h.environment.folderChoices == 0)
        #expect(await h.codex.connects == 0)
        #expect(await h.claude.enables == 0)
        await h.model.shutdownAppOwnedService()
    }

    @Test("A retained service failure offers enable after disable and clears only after a verified response")
    func primaryServiceActionEnablesAfterDisable() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        h.begin([.codex])
        h.service.enable()
        h.environment.child.terminationSummary = "app_service_exited"
        h.environment.child.isRunning = false
        h.service.checkChildBeforePolling()
        await h.model.refreshConnectionSetup()
        let issue = h.model.connectionSetup.serviceIssue
        #expect(issue != nil)

        await h.model.disableAppOwnedService()

        let view = PetConnectionSetupView(viewModel: h.model)
        #expect(h.model.appOwnedServiceState == .disabled && !h.model.isAppOwnedServiceEnabled)
        #expect(h.model.connectionSetup.serviceIssue == issue)
        #expect(view.guidanceStep == .serviceIssue && view.primaryActionEnabled)
        PetL10n.$languageOverride.withValue(.english) {
            #expect(view.primaryActionTitle == "Enable Blabee Service")
        }
        h.environment.child.isRunning = true
        h.environment.child.hasPublishedService = false
        h.environment.child.terminationSummary = nil

        await view.performPrimaryAction()

        #expect(h.model.isAppOwnedServiceEnabled && h.model.appOwnedServiceState == .starting)
        #expect(h.environment.launches == 2)
        #expect(h.model.connectionSetup.serviceIssue == issue && !h.model.isConnectionSetupReady)
        h.environment.child.hasPublishedService = true
        await h.model.refreshFirstRunSetup(inspectSettings: false)
        #expect(h.model.appOwnedServiceState == .ready && h.model.connectionSetup.serviceIssue == nil)
        #expect(h.model.connectionSetup.state(for: .codex).status == .available)
        #expect(h.environment.folderChoices == 0 && h.environment.launchRequests == 0)
        #expect(await h.codex.connects == 0)
        #expect(await h.claude.enables == 0)
        #expect(await h.transport.onlyReadRequests())
        await h.model.shutdownAppOwnedService()
    }

    @Test("Legacy-service guidance unregisters first and requires a second explicit action to restart",
          arguments: [PetServiceRegistrationState.enabled, .requiresApproval])
    func legacyPrimaryActionRequiresSeparateRestart(_ registration: PetServiceRegistrationState) async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        h.environment.registrationState = registration
        h.environment.unregisterChangesRegistration = true
        h.begin([.codex])
        h.service.enable()
        await h.model.refreshConnectionSetup()
        let view = PetConnectionSetupView(viewModel: h.model)
        #expect(h.model.appOwnedServiceState == .blocked)
        #expect(view.guidanceStep == .legacyService && view.primaryActionEnabled)
        PetL10n.$languageOverride.withValue(.english) {
            #expect(view.primaryActionTitle == "Unregister Previous Service")
        }

        await view.performPrimaryAction()

        #expect(h.environment.events == ["unregister"])
        #expect(h.model.onboardingServiceState == .notRegistered)
        #expect(h.environment.launches == 0 && h.environment.child.stops == 0)
        #expect(view.guidanceStep == .restartService && view.primaryActionEnabled)
        #expect(h.model.connectionSetup.serviceIssue != nil && !h.model.isConnectionSetupReady)
        await h.model.refreshFirstRunSetup(inspectSettings: false)
        #expect(h.environment.events == ["unregister"])
        #expect(view.guidanceStep == .restartService)

        await view.performPrimaryAction()

        #expect(h.environment.events == ["unregister", "launch"])
        #expect(h.environment.launches == 1 && h.model.appOwnedServiceState == .ready)
        #expect(h.model.connectionSetup.serviceIssue == nil)
        #expect(h.model.connectionSetup.state(for: .codex).status == .available)
        #expect(h.environment.folderChoices == 0 && h.environment.launchRequests == 0)
        #expect(await h.codex.connects == 0)
        #expect(await h.claude.enables == 0)
        #expect(await h.transport.onlyReadRequests())
        await h.model.shutdownAppOwnedService()
    }

    @Test("Unknown legacy registration offers only a read-only check")
    func unknownLegacyPrimaryActionIsReadOnly() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        h.environment.registrationState = .unknown
        h.begin([.codex])
        h.service.enable()
        await h.model.refreshConnectionSetup()
        let generation = h.service.generation
        let view = PetConnectionSetupView(viewModel: h.model)
        #expect(view.guidanceStep == .legacyService && view.primaryActionEnabled)
        #expect(!h.model.canUnregisterOnboardingService)
        PetL10n.$languageOverride.withValue(.english) {
            #expect(view.primaryActionTitle == "Check Again")
        }

        await view.performPrimaryAction()
        await view.performPrimaryAction()

        #expect(view.guidanceStep == .legacyService)
        #expect(h.service.generation == generation && h.environment.events.isEmpty)
        #expect(h.environment.registrationState == .unknown && h.environment.launches == 0)
        #expect(h.environment.folderChoices == 0 && h.environment.launchRequests == 0)
        #expect(await h.codex.connects == 0)
        #expect(await h.claude.enables == 0)
        #expect(await h.transport.onlyReadRequests())
        #expect(h.model.connectionSetup.serviceIssue != nil && !h.model.isConnectionSetupReady)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Recovery resumes folder, service, Plugin and Hook setup without another Connect click",
          arguments: [CodexPluginSetupState.notInstalled, .installedNeedsHookReview(version: "0.1.3")])
    func recoveryContinuesFullSetup(_ qualified: CodexPluginSetupState) async throws {
        let h = SetupIntegrationHarness(codex: .error(code: "codex_native_path_unsafe"))
        await h.codex.setQualifiedState(qualified)
        h.begin([.codex])
        await h.model.refreshConnectionSetup()
        await h.model.recoverAndContinueCodexSetup()

        #expect(await h.codex.rechecks == 1)
        #expect(await h.codex.connects == (qualified == .notInstalled ? 1 : 0))
        #expect(h.environment.events.prefix(2) == ["defaultFolder", "launch"])
        #expect(h.environment.folderChoices == 0 && h.environment.launches == 1)
        #expect(h.environment.defaultInitializations == 1)
        #expect(h.model.isConnectionSetupReady && h.model.codexHookReadiness == .trusted)
        #expect(!h.model.isContinuingCodexConnectionSetup)
        #expect(await h.transport.onlyReadRequests())
        #expect(await h.claude.enables == 0)
        await h.model.shutdownAppOwnedService()
    }

    @Test("An unsuccessful native qualification cannot proceed to folders, service or Plugin writes")
    func failedRecoveryCannotPrepare() async {
        let h = SetupIntegrationHarness(codex: .error(code: "codex_native_path_unsafe"))
        await h.codex.setQualifiedState(.error(code: "codex_native_version_unqualified"))
        h.begin([.codex])
        await h.model.refreshConnectionSetup()
        await h.model.recoverAndContinueCodexSetup()
        #expect(await h.codex.rechecks == 1)
        #expect(await h.codex.connects == 0)
        #expect(h.environment.events.isEmpty && h.environment.folderChoices == 0)
        #expect(!h.model.isConnectionSetupReady)
        #expect(h.model.codexPluginSetupState == .error(code: "codex_native_version_unqualified"))
    }

    @Test("Repeated recovery clicks coalesce and cancellation fences a late native success")
    func recoveryCancellationAndDuplicateClicks() async {
        let h = SetupIntegrationHarness(codex: .error(code: "codex_native_path_unsafe"))
        let gate = SetupIntegrationInspectionGate()
        await h.codex.setRecheckGate(gate)
        h.begin([.codex])
        await h.model.refreshConnectionSetup()
        let first = Task { await h.model.recoverAndContinueCodexSetup() }
        await gate.waitForPause()
        #expect(h.model.isContinuingCodexConnectionSetup)
        await h.model.recoverAndContinueCodexSetup()
        h.model.cancelConnectionSetup()
        await h.model.connectSelectedProviders()
        #expect(h.model.isContinuingCodexConnectionSetup)
        await gate.release()
        await first.value
        #expect(await h.codex.rechecks == 1)
        #expect(await h.codex.connects == 0)
        #expect(h.environment.events.isEmpty && h.environment.folderChoices == 0)
        #expect(h.model.codexPluginSetupState == .error(code: "codex_native_path_unsafe"))
        #expect(h.model.codexNativeRecheckReport == nil)
        #expect(!h.model.isContinuingCodexConnectionSetup)
    }

    @Test("A changed setup selection, folder, service or wizard cannot inherit a late recovery",
          arguments: ["selection", "folder", "service", "provider", "wizard"])
    func staleRecoveryDoesNotContinue(change: String) async throws {
        let h = SetupIntegrationHarness(codex: .error(code: "codex_native_path_unsafe"))
        let gate = SetupIntegrationInspectionGate()
        await h.codex.setRecheckGate(gate)
        h.begin([.codex])
        await h.model.refreshConnectionSetup()
        let first = Task { await h.model.recoverAndContinueCodexSetup() }
        await gate.waitForPause()
        switch change {
        case "selection":
            // Even returning to the same selection must fence the old attempt.
            h.model.connectionSetup.setSelected(false, for: .codex)
            h.model.connectionSetup.setSelected(true, for: .codex)
        case "folder":
            h.environment.projects = ["/tmp/a-different-root"]
            await h.model.refreshOnboarding()
            h.environment.projects = []
            await h.model.refreshOnboarding()
        case "service": h.service.enable()
        case "provider":
            var snapshot = try PetSnapshot.parse(petTestData(petTestSnapshotObject(cards: [])))
            snapshot.providerContext = h.readyRow().context
            h.model.applySnapshotForTesting(snapshot)
        default: h.model.endFirstRunSetup()
        }
        await gate.release()
        await first.value
        #expect(await h.codex.connects == 0)
        #expect(h.environment.folderChoices == 0)
        #expect(h.environment.launches == (change == "service" ? 1 : 0))
        #expect(h.model.codexPluginSetupState == .error(code: "codex_native_path_unsafe"))
        #expect(!h.model.isConnectionSetupReady)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Cancelling an atomic Plugin write keeps the busy guard and prevents further provider changes")
    func cancellationDuringPluginWrite() async {
        let h = SetupIntegrationHarness(codex: .error(code: "codex_native_path_unsafe"))
        let gate = SetupIntegrationInspectionGate()
        await h.codex.setConnectionGate(gate)
        h.begin([.codex, .claude])
        await h.model.refreshConnectionSetup()
        let first = Task { await h.model.recoverAndContinueCodexSetup() }
        await gate.waitForPause()
        h.model.cancelConnectionSetup()
        await h.model.recoverAndContinueCodexSetup()
        #expect(h.model.isContinuingCodexConnectionSetup)
        await gate.release()
        await first.value
        #expect(await h.codex.rechecks == 1)
        #expect(await h.codex.connects == 1)
        #expect(await h.claude.enables == 0)
        #expect(h.model.connectionSetup.phase == .cancelled)
        #expect(h.model.codexHookReadiness != .trusted && !h.model.isConnectionSetupReady)
        #expect(h.environment.launches == 1 && h.environment.child.stops == 0)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Returning after Hook review completes only read-only checks and exposes the correct UI step")
    func returningAfterHookReview() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        await h.hooks.setState(.reviewRequired)
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        #expect(h.model.isAwaitingCodexHookReview && !h.model.isConnectionSetupReady)
        let waiting = PetConnectionSetupView(viewModel: h.model)
        #expect(waiting.guidanceStep == .hookReview && waiting.primaryActionEnabled)
        let connects = await h.codex.connects
        await h.hooks.setState(.trusted)
        await h.model.refreshConnectionSetupAfterReturningToApp()
        #expect(h.model.codexHookReadiness == .trusted && h.model.isConnectionSetupReady)
        #expect(!h.model.isAwaitingCodexHookReview)
        #expect(PetConnectionSetupView(viewModel: h.model).guidanceStep == .ready)
        #expect(await h.codex.connects == connects)
        #expect(await h.codex.rechecks == 0)
        #expect(h.environment.launches == 1 && h.environment.folderChoices == 0)
        #expect(h.environment.defaultInitializations == 1)
        #expect(h.environment.child.stops == 0 && h.environment.launchRequests == 0)
        #expect(await h.transport.onlyReadRequests())
        #expect(await h.transport.controls == 0)
        h.omitCodexEvidence = true
        await h.model.refreshFirstRunSetup(inspectSettings: false)
        #expect(!h.model.isAwaitingCodexHookReview && !h.model.isConnectionSetupReady)
        #expect(PetConnectionSetupView(viewModel: h.model).guidanceStep != .hookReview)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Repeated app activations coalesce while the read-only Hook inspection is slow")
    func returnInspectionCoalesces() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        await h.hooks.setState(.reviewRequired)
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        let hookCalls = await h.hooks.calls
        let gate = SetupIntegrationInspectionGate()
        await h.hooks.setState(.trusted)
        await h.hooks.setGate(gate)
        let first = Task { await h.model.refreshConnectionSetupAfterReturningToApp() }
        await gate.waitForPause()
        #expect(h.model.isCheckingConnectionSetupAfterReturn)
        #expect(!h.model.canCheckCodexHooks && !h.model.canDisconnectCodexPlugin)
        #expect(!h.model.canMutateOnboardingProjects && !h.model.canChangeAppOwnedService)
        await h.model.refreshConnectionSetupAfterReturningToApp()
        await h.model.refreshConnectionSetup()
        await h.model.connectSelectedProviders()
        #expect(await h.hooks.calls == hookCalls + 1)
        #expect(await h.codex.connects == 1)
        await gate.release()
        await first.value
        #expect(h.model.isConnectionSetupReady && !h.model.isCheckingConnectionSetupAfterReturn)
        #expect(h.environment.launches == 1 && h.environment.child.stops == 0)
        await h.model.shutdownAppOwnedService()
    }

    @Test("A late return check cannot revive a changed selection, folder, service or closed setup",
          arguments: ["selection", "folder", "service", "provider", "wizard", "cancel"])
    func staleReturnInspectionIsIgnored(change: String) async throws {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        await h.hooks.setState(.reviewRequired)
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        let gate = SetupIntegrationInspectionGate()
        await h.hooks.setState(.trusted)
        await h.hooks.setGate(gate)
        let first = Task { await h.model.refreshConnectionSetupAfterReturningToApp() }
        await gate.waitForPause()
        switch change {
        case "selection":
            h.model.connectionSetup.setSelected(false, for: .codex)
            h.model.connectionSetup.setSelected(true, for: .codex)
        case "folder":
            let original = h.environment.projects
            h.environment.projects = ["/tmp/changed-root"]
            await h.model.refreshOnboarding()
            h.environment.projects = original
            await h.model.refreshOnboarding()
        case "service": await h.service.disable()
        case "provider":
            var snapshot = try PetSnapshot.parse(petTestData(petTestSnapshotObject(cards: [])))
            snapshot.providerContext = h.readyRow().context
            h.model.applySnapshotForTesting(snapshot)
        case "wizard": h.model.endFirstRunSetup()
        case "cancel": h.model.cancelConnectionSetup()
        default: h.model.cancelConnectionSetup()
        }
        await gate.release()
        await first.value
        #expect(h.model.codexHookReadiness != .trusted && !h.model.isConnectionSetupReady)
        #expect(await h.codex.connects == 1)
        #expect(await h.codex.rechecks == 0)
        #expect(h.environment.launches == 1 && h.environment.launchRequests == 0)
        #expect(await h.transport.onlyReadRequests())
        await h.model.shutdownAppOwnedService()
    }

    @Test("A normal health poll during a slow Hook check does not discard the final fresh confirmation")
    func hookInspectionCoexistsWithHealthPolling() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        await h.hooks.setState(.reviewRequired)
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        let gate = SetupIntegrationInspectionGate()
        await h.hooks.setState(.trusted)
        await h.hooks.setGate(gate)
        let first = Task { await h.model.refreshConnectionSetupAfterReturningToApp() }
        await gate.waitForPause()
        // The ordinary first-run health poll can finish repeatedly while the
        // external Hook inspection is running. The return check reads again.
        await h.model.refreshFirstRunSetup(inspectSettings: false)
        await h.model.refreshFirstRunSetup(inspectSettings: false)
        #expect(!h.model.isConnectionSetupReady)
        await gate.release()
        await first.value
        #expect(h.model.isConnectionSetupReady && h.model.codexHookReadiness == .trusted)
        #expect(await h.codex.connects == 1)
        #expect(await h.codex.rechecks == 0)
        #expect(h.environment.launches == 1 && h.environment.child.stops == 0)
        #expect(await h.transport.onlyReadRequests())
        await h.model.shutdownAppOwnedService()
    }

    @Test("A newer snapshot response fences an older final return-check response",
          arguments: [false, true])
    func finalReturnReadCannotOverwriteNewerHealthRead(newerReadFails: Bool) async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        await h.hooks.setState(.reviewRequired)
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        await h.hooks.setState(.trusted)
        let gate = SetupIntegrationInspectionGate()
        await h.transport.pauseNextRequest(gate)
        let first = Task { await h.model.refreshConnectionSetupAfterReturningToApp() }
        await gate.waitForPause()
        h.failRead = newerReadFails
        h.omitCodexEvidence = !newerReadFails
        await h.model.refreshFirstRunSetup(inspectSettings: false)
        await gate.release()
        await first.value
        #expect(!h.model.isConnectionSetupReady && h.model.codexHookReadiness != .trusted)
        #expect(!h.model.isAwaitingCodexHookReview)
        #expect((h.model.coordinatorTransportError != nil) == newerReadFails)
        #expect(await h.codex.connects == 1)
        #expect(h.environment.launches == 1 && h.environment.child.stops == 0)
        #expect(await h.transport.onlyReadRequests())
        await h.model.shutdownAppOwnedService()
    }

    @Test("Connection settings observe Hook review on return and ignore a response after closing",
          arguments: [false, true])
    func settingsReturnInspection(closeWhileChecking: Bool) async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        await h.hooks.setState(.reviewRequired)
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        h.model.endFirstRunSetup()
        await h.model.beginOnboarding()
        h.model.selectSettingsTab(.connection)
        await h.model.refresh()
        #expect(h.model.isShowingSettings && h.model.selectedSettingsTab == .connection)
        #expect(h.model.isAwaitingCodexHookReview)
        let gate = SetupIntegrationInspectionGate()
        await h.hooks.setState(.trusted)
        await h.hooks.setGate(gate)
        let first = Task { await h.model.refreshConnectionSetupAfterReturningToApp() }
        await gate.waitForPause()
        if closeWhileChecking { h.model.closeOnboarding() }
        await gate.release()
        await first.value
        #expect((h.model.codexHookReadiness == .trusted) == !closeWhileChecking)
        #expect(h.model.isConnectionSetupReady == !closeWhileChecking)
        #expect(h.model.isShowingSettings == !closeWhileChecking)
        #expect(await h.codex.connects == 1)
        #expect(await h.codex.rechecks == 0)
        #expect(h.environment.launches == 1 && h.environment.launchRequests == 0)
        #expect(h.environment.child.stops == 0)
        #expect(await h.transport.controls == 0)
        if !closeWhileChecking { #expect(await h.transport.latestRequestIsReadOnly()) }
        await h.model.shutdownAppOwnedService()
    }

    @Test("A failed read on return withdraws readiness without restarting or resending")
    func failedReturnReadCannotGrantReadiness() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        await h.hooks.setState(.reviewRequired)
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        await h.hooks.setState(.trusted)
        h.failRead = true
        await h.model.refreshConnectionSetupAfterReturningToApp()
        #expect(!h.model.isConnectionSetupReady && h.model.codexHookReadiness != .trusted)
        #expect(h.model.coordinatorTransportError != nil)
        #expect(h.environment.launches == 1 && h.environment.child.stops == 0)
        #expect(await h.codex.connects == 1)
        #expect(await h.transport.onlyReadRequests())
        #expect(await h.transport.controls == 0)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Foreground activation cannot start recovery or install missing provider settings")
    func returningWithoutPreparedCodexDoesNothing() async {
        let h = SetupIntegrationHarness(codex: .error(code: "codex_native_path_unsafe"))
        h.begin([.codex])
        await h.model.refreshConnectionSetup()
        let inspections = await h.codex.inspections
        await h.model.refreshConnectionSetupAfterReturningToApp()
        #expect(await h.codex.inspections == inspections)
        #expect(await h.codex.rechecks == 0)
        #expect(await h.codex.connects == 0)
        #expect(h.environment.events.isEmpty && h.environment.folderChoices == 0)
        #expect(await h.claude.enables == 0)
        #expect(!h.model.isAwaitingCodexHookReview && !h.model.isConnectionSetupReady)
    }

    @Test("Missing app-owned setup never falls back to a new legacy service registration")
    func missingAppOwnedServiceDoesNotRegister() async throws {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        let model = PetViewModel(transport: h.transport, externalApplicationOpener: PetFakeApplicationOpener(),
            claudeConnection: h.connection, onboardingAdapter: h.environment,
            codexPluginSetupManager: h.codex, hookReadinessManager: SetupIntegrationHooks(),
            suggestionModeStore: SetupIntegrationSuggestions(), projectFolderChooser: h.environment)
        model.beginFirstRunSetup()
        model.setConnectionProviderSelected(.codex, selected: true)
        await model.connectSelectedProviders()

        #expect(model.connectionSetup.phase == .failed)
        #expect(!model.isConnectionSetupReady && !model.canRegisterOnboardingService)
        #expect(h.environment.events.isEmpty && h.environment.folderChoices == 0)
        #expect(await h.codex.connects == 0)
        #expect(await h.claude.enables == 0)
        #expect(await h.transport.onlyReadRequests())
        model.endFirstRunSetup()
    }

    @Test("One-click setup leaves existing or unknown legacy registration untouched",
          arguments: [PetServiceRegistrationState.enabled, .requiresApproval, .unknown])
    func legacyRegistrationCannotBePreparedImplicitly(_ registration: PetServiceRegistrationState) async throws {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        h.environment.registrationState = registration
        h.begin([.codex, .claude])
        await h.model.connectSelectedProviders()

        #expect(h.model.connectionSetup.phase == .failed && !h.model.isConnectionSetupReady)
        #expect(h.environment.registrationState == registration)
        #expect(h.model.showsLegacyServiceSettings && !h.model.canRegisterOnboardingService)
        #expect(h.model.canUnregisterOnboardingService == (registration != .unknown))
        #expect(h.environment.events.isEmpty && h.environment.folderChoices == 0)
        #expect(h.environment.launches == 0 && h.environment.launchRequests == 0)
        #expect(await h.codex.connects == 0)
        #expect(await h.claude.enables == 0)
        #expect(await h.transport.onlyReadRequests())
        h.model.endFirstRunSetup()
    }

    @Test("Shared and expanded-detail discovery use one inspection without losing available providers", arguments: [true, false])
    func simultaneousDiscovery(pauseCodex: Bool) async throws {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        let gate = SetupIntegrationInspectionGate()
        if pauseCodex { await h.codex.setGate(gate) } else { await h.claude.setGate(gate) }
        h.model.beginFirstRunSetup()
        let first = Task { await h.model.refreshConnectionSetup() }
        await gate.waitForPause()
        await h.model.refreshConnectionSetup()
        await gate.release()
        await first.value
        #expect(h.model.connectionSetup.selectedProviders == [.codex, .claude])
        #expect(h.model.connectionSetup.state(for: .codex).status == .available)
        #expect(h.model.connectionSetup.state(for: .claude).status == .available)
        #expect(h.environment.launches == 0 && h.environment.folderChoices == 0)
        #expect(await h.codex.connects == 0)
        #expect(await h.claude.enables == 0)
    }

    @Test("Claude-only starts service and configures without Codex, project picker, terminal launch or card consumption")
    func claudeOnly() async throws {
        let h = SetupIntegrationHarness()
        h.begin([.claude])
        await h.model.connectSelectedProviders()
        #expect(h.environment.launches == 1)
        #expect(h.environment.folderChoices == 0 && h.environment.launchRequests == 0)
        #expect(h.environment.defaultInitializations == 0 && !h.environment.scopeIsSaved)
        #expect(await h.codex.connects == 0)
        #expect(await h.claude.enables == 1)
        #expect(h.model.isConnectionSetupReady)
        #expect(h.model.connectionSetup.state(for: .claude).sessionEvidence == .waitingForSession)
        #expect(h.connection.phase == .idle)
        #expect(h.model.snapshot == nil && h.model.displayInteraction == nil)
        #expect(await h.transport.onlyReadRequests())
        #expect(await h.transport.controls == 0)
        await h.model.connectSelectedProviders()
        #expect(h.environment.launches == 1 && h.environment.child.stops == 0)
        #expect(await h.claude.enables == 1)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Codex defaults to all folders once before launch without a picker, and still verifies Hook trust in the home")
    func projectBeforeService() async throws {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        #expect(h.environment.events.prefix(2) == ["defaultFolder", "launch"])
        #expect(h.environment.folderChoices == 0 && h.environment.defaultInitializations == 1)
        #expect(h.model.configuredProjectScopeExists)
        #expect(h.model.configuredProjectPaths == ["/", h.environment.defaultHome])
        #expect(h.model.configuredScopeIsAllFolders)
        // The service applies one project for all folders; that is not a pending change.
        #expect(h.environment.activeProjects == ["/"] && !h.model.projectSettingsNeedRestart)
        // Codex is asked about Hook trust in the account home, never in "/".
        #expect(h.model.hookReadinessProjectPaths == [h.environment.defaultHome])
        let checkedFolders = await h.hooks.projects
        #expect(!checkedFolders.isEmpty && Set(checkedFolders) == [h.environment.defaultHome])
        // Saving the new default counts as the one-time move.
        #expect(h.migrationRecorded && h.environment.homeMigrations == 0)
        #expect(await h.codex.connects == 1)
        #expect(h.model.codexHookReadiness == .trusted)
        #expect(h.model.isConnectionSetupReady)
        #expect(await h.transport.onlyReadRequests())
        #expect(await h.claude.enables == 0)
        await h.model.connectSelectedProviders()
        #expect(h.environment.defaultInitializations == 1 && h.environment.launches == 1)
        h.omitCodexEvidence = true
        await h.model.refreshFirstRunSetup(inspectSettings: false)
        #expect(!h.model.isConnectionSetupReady)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Passive discovery preserves missing scope without initializing the home or opening a picker")
    func missingScopeDiscoveryIsReadOnly() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        h.begin([.codex])
        await h.model.refreshConnectionSetup()
        await h.model.refreshOnboarding()
        #expect(h.model.configuredProjectPathsAreAuthoritative && !h.model.configuredProjectScopeExists)
        #expect(h.model.configuredProjectPaths.isEmpty)
        #expect(h.model.connectionSetup.state(for: .codex).status == .available)
        #expect(h.environment.defaultInitializations == 0 && h.environment.folderChoices == 0)
        #expect(h.environment.events.isEmpty && !h.environment.scopeIsSaved)
    }

    @Test("Existing custom and explicitly empty scopes never expand to the home on Connect",
          arguments: [[], ["/tmp/custom-codex-root"]])
    func existingScopePreserved(_ paths: [String]) async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        h.environment.projects = paths
        h.begin([.codex])
        for _ in 0..<2 { await h.model.connectSelectedProviders() }
        #expect(h.model.configuredProjectScopeExists && h.model.configuredProjectPathsAreAuthoritative)
        #expect(h.model.configuredProjectPaths == paths && h.environment.projects == paths)
        #expect(h.environment.defaultInitializations == 0 && h.environment.folderChoices == 0)
        #expect(h.environment.launches == (paths.isEmpty ? 0 : 1))
        #expect(await h.codex.connects == (paths.isEmpty ? 0 : 1))
        if paths.isEmpty {
            #expect(h.model.connectionSetup.state(for: .codex).status == .needsAction)
            #expect(!h.model.isConnectionSetupReady)
        } else {
            #expect(h.model.isConnectionSetupReady)
        }
        await h.model.shutdownAppOwnedService()
    }

    @Test("An unverifiable scope is never treated as a missing scope")
    func invalidScopeCannotDefault() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        h.environment.scopeReadFails = true
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        #expect(!h.model.configuredProjectPathsAreAuthoritative)
        #expect(h.environment.defaultInitializations == 0 && h.environment.events.isEmpty)
        #expect(await h.codex.connects == 0 && !h.model.isConnectionSetupReady)
    }

    @Test("A saved home-only scope moves to all folders once, before the service first starts")
    func homeScopeMovesBeforeLaunch() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        let home = h.environment.defaultHome
        h.environment.projects = [home]
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        #expect(h.environment.events.prefix(2) == ["migrateHome", "launch"])
        #expect(h.environment.projects == ["/", home] && h.model.configuredProjectPaths == ["/", home])
        #expect(h.environment.activeProjects == ["/"])
        #expect(!h.model.projectSettingsNeedRestart && h.model.isConnectionSetupReady)
        #expect(h.environment.defaultInitializations == 0 && h.environment.folderChoices == 0)
        #expect(h.migrationRecorded)
        await h.model.connectSelectedProviders()
        #expect(h.environment.homeMigrations == 1 && h.environment.launches == 1)
        await h.model.shutdownAppOwnedService()
    }

    @Test("While a service runs, Connect keeps a home-only scope: no move, no restart notice, nothing recorded")
    func runningServiceDefersTheMove() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        let home = h.environment.defaultHome
        h.environment.projects = [home]
        h.service.enable()
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        #expect(h.environment.projects == [home] && h.model.configuredProjectPaths == [home])
        #expect(h.environment.homeMigrations == 0 && !h.migrationRecorded)
        #expect(!h.model.projectSettingsNeedRestart)
        #expect(h.model.connectionSetup.state(for: .codex).status == .configured)
        #expect(h.model.isConnectionSetupReady)
        #expect(h.environment.launches == 1 && h.environment.child.stops == 0)
        // Asking directly while it runs is also a skip, not an evaluation.
        #expect(!h.model.migrateHomeScopeToAllFoldersIfEligible())
        #expect(h.environment.homeMigrations == 0 && !h.migrationRecorded)
        // Once no service holds the old scope, the move is still available.
        await h.model.disableAppOwnedService()
        #expect(h.model.migrateHomeScopeToAllFoldersIfEligible())
        #expect(h.environment.projects == ["/", home] && h.migrationRecorded)
        await h.model.shutdownAppOwnedService()
    }

    @Test("A recorded move leaves a home-only scope alone on Connect and on a direct request")
    func recordedMoveKeepsHomeScope() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        let home = h.environment.defaultHome
        h.defaults.set(true, forKey: PetViewModel.allFoldersMigratedDefaultsKey)
        h.environment.projects = [home]
        #expect(!h.model.migrateHomeScopeToAllFoldersIfEligible())
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        #expect(h.environment.projects == [home] && h.environment.homeMigrations == 0)
        #expect(h.environment.activeProjects == [home])
        #expect(h.model.isConnectionSetupReady && !h.model.configuredScopeIsAllFolders)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Turning all folders off is kept at the next start with the same preferences")
    func turningAllFoldersOffSurvivesTheNextStart() async {
        let first = SetupIntegrationHarness(codex: .notInstalled)
        let home = first.environment.defaultHome
        first.environment.projects = [home]
        first.begin([.codex])
        await first.model.connectSelectedProviders()
        #expect(first.environment.projects == ["/", home])
        first.model.setAllFoldersScope(false)
        #expect(first.environment.allFoldersChanges == [false])
        #expect(first.environment.projects == [home] && !first.model.configuredScopeIsAllFolders)
        await first.model.shutdownAppOwnedService()

        // The next run: the same preferences and saved scope, no service yet.
        let next = SetupIntegrationHarness(codex: .notInstalled, defaults: first.defaults)
        next.environment.projects = [home]
        #expect(!next.model.migrateHomeScopeToAllFoldersIfEligible())
        next.begin([.codex])
        await next.model.connectSelectedProviders()
        #expect(next.environment.projects == [home] && next.environment.homeMigrations == 0)
        #expect(next.environment.activeProjects == [home] && next.model.isConnectionSetupReady)
        await next.model.shutdownAppOwnedService()
    }

    @Test("The one-time move changes only a readable scope that is exactly the home, and records only a finished evaluation",
          arguments: ["home", "missing", "custom", "home-and-custom", "empty", "unreadable", "write-failed", "legacy-service"])
    func oneTimeMoveRules(_ scenario: String) async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        let home = h.environment.defaultHome
        let saved: [String]? = switch scenario {
        case "missing": nil
        case "custom": ["/tmp/custom-codex-root"]
        case "home-and-custom": [home, "/tmp/custom-codex-root"]
        case "empty": []
        default: [home]
        }
        if let saved { h.environment.projects = saved }
        if scenario == "unreadable" { h.environment.scopeReadFails = true }
        if scenario == "write-failed" { h.environment.migrationFails = true }
        if scenario == "legacy-service" { h.environment.registrationState = .enabled }
        let moved = h.model.migrateHomeScopeToAllFoldersIfEligible()
        #expect(moved == (scenario == "home"))
        #expect(h.environment.scopeIsSaved == (saved != nil))
        #expect(h.environment.projects == (scenario == "home" ? ["/", home] : saved ?? []))
        #expect(h.environment.defaultInitializations == 0 && h.environment.launches == 0)
        #expect(h.environment.allFoldersChanges.isEmpty && h.environment.folderChoices == 0)
        // A scope that could not be read or written, or a service that may
        // already hold the old scope, is asked again later.
        #expect(h.migrationRecorded == !["unreadable", "write-failed", "legacy-service"].contains(scenario))
        #expect(h.environment.homeMigrations == (["home", "write-failed"].contains(scenario) ? 1 : 0))
        if scenario == "write-failed" { #expect(h.model.onboardingError?.contains("scope_migration_failed") == true) }
        #expect(!h.model.migrateHomeScopeToAllFoldersIfEligible())
        #expect(h.environment.homeMigrations == (scenario == "home" ? 1 : scenario == "write-failed" ? 2 : 0))
    }

    @Test("The all-folders switch saves at once, records the choice and asks for a restart while the service runs")
    func allFoldersSwitchWhileRunning() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        let home = h.environment.defaultHome
        h.environment.projects = [home]
        h.service.enable()
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        #expect(h.model.isConnectionSetupReady && !h.migrationRecorded)
        h.model.setAllFoldersScope(true)
        #expect(h.environment.allFoldersChanges == [true])
        #expect(h.environment.projects == ["/", home] && h.model.configuredScopeIsAllFolders)
        #expect(h.migrationRecorded)
        // Saved, not applied: the existing restart guidance, and no restart by itself.
        #expect(h.model.projectSettingsNeedRestart)
        #expect(h.model.connectionReadiness.status == .needsRestart)
        #expect(h.model.connectionSetup.state(for: .codex).status == .needsAction && !h.model.isConnectionSetupReady)
        #expect(h.model.activeOnlyProjectPaths.isEmpty)
        #expect(h.environment.launches == 1 && h.environment.child.stops == 0)

        h.model.setAllFoldersScope(false)
        #expect(h.environment.projects == [home] && !h.model.projectSettingsNeedRestart)
        #expect(h.model.isConnectionSetupReady)
        await h.model.shutdownAppOwnedService()
    }

    @Test("A failed default write stops before launching the service or configuring the Plugin")
    func failedDefaultCannotLaunchService() async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        h.environment.defaultScopeFails = true
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        #expect(h.environment.defaultInitializations == 1 && h.environment.events.isEmpty)
        #expect(!h.environment.scopeIsSaved && h.environment.launches == 0)
        #expect(h.model.connectionSetup.phase == .failed && !h.model.isConnectionSetupReady)
        #expect(await h.codex.connects == 0)
    }

    @Test("A scope saved by another writer during initialization remains authoritative",
          arguments: [[], ["/tmp/newly-saved-custom-root"]])
    func scopeAppearingDuringDefaultIsPreserved(_ paths: [String]) async {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        h.environment.scopeAppearingDuringInitialization = paths
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        #expect(h.environment.defaultInitializations == 1 && h.environment.folderChoices == 0)
        #expect(h.environment.projects == paths && h.model.configuredProjectPaths == paths)
        #expect(h.model.configuredProjectScopeExists)
        #expect(!h.environment.events.contains("defaultFolder"))
        #expect(h.environment.launches == (paths.isEmpty ? 0 : 1))
        #expect(await h.codex.connects == (paths.isEmpty ? 0 : 1))
        await h.model.shutdownAppOwnedService()
    }

    @Test("A missing-to-saved-empty scope transition fences a late native qualification")
    func lateRecoveryCannotRestoreMissingScope() async {
        let h = SetupIntegrationHarness(codex: .error(code: "codex_native_path_unsafe"))
        let gate = SetupIntegrationInspectionGate()
        await h.codex.setRecheckGate(gate)
        h.begin([.codex])
        await h.model.refreshConnectionSetup()
        let task = Task { await h.model.recoverAndContinueCodexSetup() }
        await gate.waitForPause()
        h.environment.projects = []
        await h.model.refreshOnboarding()
        await gate.release()
        await task.value
        #expect(h.model.configuredProjectScopeExists && h.model.configuredProjectPaths.isEmpty)
        #expect(h.environment.defaultInitializations == 0 && h.environment.launches == 0)
        #expect(await h.codex.connects == 0)
        #expect(!h.model.isConnectionSetupReady)
    }

    @Test("Codex failure does not undo Claude setup and explicit defer unlocks completion")
    func partialFailure() async throws {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        await h.codex.setFailure()
        h.begin([.codex, .claude])
        await h.model.connectSelectedProviders()
        #expect(h.model.connectionSetup.state(for: .codex).status == .failed)
        #expect(h.model.connectionSetup.state(for: .claude).status == .configured)
        #expect(!h.model.isConnectionSetupReady)
        h.model.setConnectionProviderSelected(.codex, selected: false)
        #expect(h.model.isConnectionSetupReady)
        #expect(await h.claude.enables == 1)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Adding a root to an already running service never restarts active sessions implicitly")
    func activeServicePreserved() async throws {
        let h = SetupIntegrationHarness(codex: .notInstalled)
        h.service.enable()
        h.begin([.codex])
        await h.model.connectSelectedProviders()
        #expect(h.environment.folderChoices == 0 && h.environment.defaultInitializations == 1)
        #expect(h.environment.launches == 1 && h.environment.child.stops == 0)
        #expect(h.model.projectSettingsNeedRestart)
        #expect(!h.model.isConnectionSetupReady)
        #expect(h.model.connectionSetup.state(for: .codex).status == .needsAction)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Ordinary CLI readiness is observed without inventing a launcher receipt, and stale scopes are rejected")
    func ordinaryCLI() async throws {
        let h = SetupIntegrationHarness()
        h.begin([.claude])
        await h.model.connectSelectedProviders()
        let row = h.readyRow()
        h.rows = [row]; h.observations = [h.entry(row)]
        await h.model.refreshFirstRunSetup(inspectSettings: false)
        #expect(h.model.connectionSetup.state(for: .claude).sessionEvidence == .ready)
        #expect(h.connection.phase == .idle && h.connection.matchedSession == nil)
        let old = h.readyRow(incarnation: UUID().uuidString.lowercased())
        h.rows = [old]; h.observations = [h.entry(old)]
        await h.model.refreshFirstRunSetup(inspectSettings: false)
        #expect(h.model.connectionSetup.state(for: .claude).sessionEvidence != .ready)
        h.rows = [row]; h.observations = [h.entry(h.readyRow(generation: 2))]
        await h.model.refreshFirstRunSetup(inspectSettings: false)
        #expect(h.model.connectionSetup.state(for: .claude).sessionEvidence != .ready)
        #expect(await h.transport.controls == 0)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Read failure immediately withdraws first-run completion until a fresh response succeeds")
    func failedReadWithdrawsCompletion() async throws {
        let h = SetupIntegrationHarness()
        h.begin([.claude])
        await h.model.connectSelectedProviders()
        #expect(h.model.isConnectionSetupReady)
        h.failRead = true
        await h.model.refreshFirstRunSetup(inspectSettings: false)
        #expect(!h.model.isConnectionSetupReady)
        #expect(h.model.connectionSetup.state(for: .claude).sessionEvidence == .unavailable)
        h.failRead = false
        await h.model.refreshFirstRunSetup(inspectSettings: false)
        #expect(h.model.isConnectionSetupReady)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Explicit Claude new-session setup can prepare during onboarding without normal polling")
    func firstRunClaudeLaunch() async throws {
        let h = SetupIntegrationHarness()
        h.begin([.claude])
        await h.model.connectClaudeSession(terminal: .terminal)
        #expect(h.environment.launches == 1 && h.environment.launchRequests == 1)
        #expect(h.connection.phase == .waitingForSession)
        #expect(h.model.snapshot == nil)
        #expect(await h.transport.onlyReadRequests())
        #expect(await h.transport.controls == 0)
        await h.model.shutdownAppOwnedService()
    }
}

/// The Claude detail pane's two buttons, on the same fixtures as the shared
/// setup card. In this harness one `launchRequests` stands for the installed
/// launcher's whole request: its folder panel and the terminal it opens.
@Suite("Claude detail buttons: terminal auto-connect needs no folder, a window from the app still asks")
@MainActor
struct ClaudeAutoConnectSettingsActionTests {
    @Test("Turn On Terminal Auto-Connect starts a service that was off and saves setup without a folder or a terminal",
          arguments: [true, false])
    func mainButtonStartsServiceAndSaves(firstRun: Bool) async throws {
        let h = SetupIntegrationHarness()
        if firstRun {
            h.model.beginFirstRunSetup()
        } else {
            await h.model.beginOnboarding()
            h.model.selectSettingsTab(.connection)
        }
        #expect(!h.service.enabled && h.environment.launches == 0)
        await h.model.enableClaudeTerminalAutoConnect()
        // The service was off: it is on now, launched once.
        #expect(h.service.enabled && h.model.hasVerifiedServiceConnection)
        #expect(h.environment.launches == 1 && h.environment.events == ["launch"])
        // One save; no folder panel and no terminal request.
        #expect(await h.claude.enables == 1)
        #expect(h.environment.folderChoices == 0 && h.environment.launchRequests == 0)
        #expect(h.connection.inspection?.automaticConnectionReady == true)
        #expect(h.connection.phase == .idle && h.connection.matchedSession == nil && !h.connection.isWorking)
        #expect(h.model.claudeTerminalAutoConnectIssue == nil)
        // Done is what the shared card calls done for Claude.
        #expect(h.model.connectionSetup.state(for: .claude).status == .configured)
        // Nothing of Codex, the saved tool selection or other saved choices changes.
        #expect(await h.codex.connects == 0)
        #expect(h.environment.defaultInitializations == 0 && h.environment.homeMigrations == 0)
        #expect(!h.environment.scopeIsSaved && h.environment.allFoldersChanges.isEmpty)
        #expect(h.model.connectionSetup.selectedProviders.isEmpty)
        #expect(!h.migrationRecorded)
        #expect(h.defaults.object(forKey: "com.biadone.blabee.connection.autoMaintain.v1") == nil)
        #expect(await h.transport.controls == 0)
        if firstRun { #expect(await h.transport.onlyReadRequests()) }
        // Pressing again finds it saved: no second write and no second launch.
        await h.model.enableClaudeTerminalAutoConnect()
        #expect(await h.claude.enables == 1)
        #expect(h.environment.launches == 1 && h.environment.child.stops == 0)
        #expect(h.environment.folderChoices == 0 && h.environment.launchRequests == 0)
        await h.model.shutdownAppOwnedService()
    }

    @Test("A service that cannot start leaves terminal auto-connect unsaved, says why, and is not retried",
          arguments: [PetServiceRegistrationState.enabled, .unknown])
    func mainButtonStopsWhenServiceCannotStart(registration: PetServiceRegistrationState) async throws {
        let h = SetupIntegrationHarness()
        h.environment.registrationState = registration
        h.model.beginFirstRunSetup()
        await h.model.enableClaudeTerminalAutoConnect()
        #expect(await h.claude.enables == 0)
        #expect(h.environment.launches == 0 && !h.service.enabled)
        #expect(h.environment.folderChoices == 0 && h.environment.launchRequests == 0)
        #expect(h.model.claudeTerminalAutoConnectIssue == h.model.legacyServiceMigrationDetail)
        #expect(h.model.claudeTerminalAutoConnectIssue?.isEmpty == false)
        #expect(h.connection.inspection?.isEnabled == false && !h.connection.isWorking)
        #expect(h.environment.events.isEmpty)
    }

    @Test("Open a New Claude Window from the App keeps its own flow: one launcher request after the service is ready")
    func windowButtonKeepsItsFlow() async throws {
        let h = SetupIntegrationHarness()
        h.model.beginFirstRunSetup()
        await h.model.enableClaudeTerminalAutoConnect()
        #expect(h.environment.launchRequests == 0 && h.connection.phase == .idle)
        await h.model.connectClaudeSession(terminal: .terminal)
        #expect(h.environment.launchRequests == 1 && h.environment.launches == 1)
        #expect(h.connection.phase == .waitingForSession)
        // The setup saved by the main button is used as it is.
        #expect(await h.claude.enables == 1)
        #expect(h.model.claudeTerminalAutoConnectIssue == nil)
        await h.model.shutdownAppOwnedService()
    }

    @Test("The two Claude buttons and the shared Connect never run at the same time")
    func mainButtonIsSingleFlight() async throws {
        let h = SetupIntegrationHarness()
        let gate = SetupIntegrationInspectionGate()
        await h.claude.setGate(gate)
        h.begin([.claude])
        let first = Task { await h.model.enableClaudeTerminalAutoConnect() }
        guard await gate.isReached() else {
            Issue.record("Turning on terminal auto-connect never reached the Claude setup check")
            await gate.release()
            await first.value
            await h.model.shutdownAppOwnedService()
            return
        }
        #expect(h.model.isOnboardingOperationInFlight)
        await h.model.enableClaudeTerminalAutoConnect()
        await h.model.connectClaudeSession(terminal: .terminal)
        await h.model.connectSelectedProviders()
        #expect(h.environment.launchRequests == 0 && h.environment.launches == 0)
        #expect(await h.claude.enables == 0)
        await gate.release()
        await first.value
        #expect(await h.claude.enables == 1)
        #expect(h.environment.launches == 1 && h.environment.launchRequests == 0)
        #expect(!h.model.isOnboardingOperationInFlight)
        await h.model.shutdownAppOwnedService()
    }
}

/// Auto-maintain on the same fixtures as the shared setup card. "At launch"
/// here is what the app does for a user whose onboarding was already
/// complete: stage one before the service start, then stage two.
@Suite("Connection auto-maintain: off until the user says so, then only repairs what was already set up",
       .petLanguage(.korean))
@MainActor
struct PetConnectionAutoMaintainIntegrationTests {
    private typealias Inspection = ClaudeAutoConnectSetup.Inspection
    private static let bundled = "0.1.4"

    /// `seenPlugin` is the installed Plugin version a check the user started
    /// read in an earlier run.
    private static func defaults(_ consent: Bool?, seenPlugin: String? = nil) -> SetupIntegrationDefaults {
        var values: [String: Any] = [:]
        if let consent { values[PetConnectionAutoMaintainStore.defaultsKey] = consent }
        if let seenPlugin { values[PetCodexPluginVersionStore.defaultsKey] = seenPlugin }
        return SetupIntegrationDefaults(values: values)
    }

    /// The exact Blabee block is in .zshrc, the connection file is gone.
    private static let missingShim = Inspection(isEnabled: false, canEnable: true, canDisable: false,
        detail: "연결 파일이 없습니다.", canLaunch: true, needsShimRepair: true)
    private static let olderBlock = Inspection(isEnabled: true, canEnable: true, canDisable: true,
        detail: "업데이트해 주세요.", canLaunch: true, needsSetupRefresh: true)
    /// A block the user edited, or a connection file left without its block.
    private static let editedBlock = Inspection(isEnabled: false, canEnable: false, canDisable: false,
        detail: "터미널 설정을 안전하게 확인할 수 없습니다.", canLaunch: true, issue: .manualReview)

    // MARK: The choice

    @Test("Only the shared card's Connect button, pressed while undecided, turns auto-maintain on")
    func onlyTheConnectButtonTurnsItOn() async {
        let h = SetupIntegrationHarness()
        #expect(h.model.connectionAutoMaintainConsent == .undecided && h.savedAutoMaintain == nil)
        // Nothing is selected yet: the button cannot start, so nothing is granted.
        await h.model.connectSelectedProviders(asConnectButton: true)
        #expect(h.savedAutoMaintain == nil)

        h.begin([.claude])
        await h.model.refreshConnectionSetup()
        // Retry and "Installed? Continue Setup" connect without being the Connect button.
        await h.model.connectSelectedProviders()
        #expect(await h.claude.enables == 1 && h.model.isConnectionSetupReady)
        #expect(h.savedAutoMaintain == nil && h.model.connectionAutoMaintainConsent == .undecided)
        // The Claude detail's main button.
        await h.model.enableClaudeTerminalAutoConnect()
        #expect(h.savedAutoMaintain == nil)

        await h.model.connectSelectedProviders(asConnectButton: true)
        #expect(h.savedAutoMaintain == true && h.model.connectionAutoMaintainConsent == .enabled)
        // Connect already did the work: turning on this way starts no extra check.
        #expect(h.model.connectionMaintenanceTask == nil && h.model.connectionMaintenanceNotices.isEmpty)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Recheck and Connect runs the whole setup and leaves the choice undecided")
    func recheckAndConnectLeavesTheChoice() async {
        let h = SetupIntegrationHarness(codex: .error(code: "codex_native_path_unsafe"))
        await h.codex.setQualifiedState(.notInstalled)
        h.begin([.codex])
        await h.model.refreshConnectionSetup()
        await h.model.recoverAndContinueCodexSetup()
        #expect(await h.codex.rechecks == 1 && h.model.isConnectionSetupReady)
        #expect(await h.codex.connects == 1)
        #expect(h.savedAutoMaintain == nil && h.model.connectionAutoMaintainConsent == .undecided)
        await h.model.shutdownAppOwnedService()
    }

    @Test("A choice the user already made is never changed by Connect", arguments: [true, false])
    func connectKeepsADecidedChoice(saved: Bool) async {
        let h = SetupIntegrationHarness(defaults: Self.defaults(saved))
        #expect(h.model.connectionAutoMaintainConsent == (saved ? .enabled : .disabled))
        h.begin([.claude])
        await h.model.connectSelectedProviders(asConnectButton: true)
        #expect(await h.claude.enables == 1)
        #expect(h.savedAutoMaintain == saved)
        #expect(h.model.connectionAutoMaintainConsent == (saved ? .enabled : .disabled))
        await h.model.shutdownAppOwnedService()
    }

    // MARK: Undecided or off: the regression baseline

    @Test("Undecided or off, starting the app writes nothing and runs neither Codex nor a shell check",
          arguments: [Bool?.none, false])
    func nothingHappensWithoutConsent(saved: Bool?) async {
        // Everything auto-maintain would act on is present and broken.
        let h = SetupIntegrationHarness(codex: .updateAvailable(installedVersion: "0.1.3", bundledVersion: Self.bundled),
                                        serviceEnabled: true, defaults: Self.defaults(saved))
        let home = h.environment.defaultHome
        h.environment.projects = [home]
        await h.claude.setBroken(Self.missingShim)
        await h.hooks.setState(.reviewRequired)
        h.select([.codex, .claude])

        h.model.runConnectionMaintenanceBeforeServiceStart()
        await h.model.runConnectionMaintenanceAfterLaunch()
        // The same through the launch path itself.
        h.model.startPolling(intervalNanoseconds: 1_000_000, maintainingConnections: true)
        await h.model.connectionMaintenanceTask?.value

        #expect(h.environment.projects == [home] && !h.migrationRecorded)
        #expect(await h.writesAndRuns() == SetupIntegrationHarness.noWritesOrRuns)
        #expect(await h.codex.inspections == 0)
        #expect(await h.hooks.calls == 0)
        #expect(await h.claude.inspections == 0)
        // The service starts exactly as before, and only state is read from it.
        #expect(h.environment.events == ["launch"] && h.environment.launches == 1)
        #expect(await h.transport.requests.allSatisfy { $0.0 == "get_state" })
        #expect(await h.transport.controls == 0)
        #expect(h.savedAutoMaintain == saved)
        #expect(!h.model.isShowingSettings && !h.model.isConnectionMaintenanceInFlight)
        // Undecided: the one offer, which needed none of the above. Off: nothing.
        #expect(h.noticeKinds == (saved == nil ? [.offerAutoMaintain] : []))
        await h.model.shutdownAppOwnedService()
    }

    @Test("The offer needs a completed onboarding and a saved tool selection, and appears once per run")
    func offerConditions() async throws {
        // No saved selection: a tool the app merely suggests is not a choice.
        let none = SetupIntegrationHarness()
        await none.model.runConnectionMaintenanceAfterLaunch()
        #expect(none.noticeKinds.isEmpty)
        none.select([])
        await none.model.runConnectionMaintenanceAfterLaunch()
        #expect(none.noticeKinds.isEmpty)

        // The first-run wizard is still open.
        let wizard = SetupIntegrationHarness()
        wizard.begin([.claude])
        await wizard.model.runConnectionMaintenanceAfterLaunch()
        #expect(wizard.noticeKinds.isEmpty)

        let h = SetupIntegrationHarness()
        h.select([.claude])
        await h.model.runConnectionMaintenanceAfterLaunch()
        await h.model.runConnectionMaintenanceAfterLaunch()
        #expect(h.noticeKinds == [.offerAutoMaintain])
        // Closed without an answer: not shown again in this run, still undecided.
        let offer = try #require(h.model.connectionMaintenanceNotices.first)
        h.model.dismissConnectionMaintenanceNotice(offer.id)
        await h.model.runConnectionMaintenanceAfterLaunch()
        #expect(h.noticeKinds.isEmpty && h.savedAutoMaintain == nil)
        #expect(await h.claude.inspections == 0 && h.environment.events.isEmpty)
    }

    // MARK: Stage one

    @Test("Turned on, a home-only scope moves to all folders before the service is started, without a restart, and the user is told once")
    func scopeMovesBeforeTheServiceStarts() async {
        let h = SetupIntegrationHarness(codex: .installedNeedsHookReview(version: Self.bundled),
                                        serviceEnabled: true, defaults: Self.defaults(true))
        let home = h.environment.defaultHome
        h.environment.projects = [home]
        await h.hooks.setState(.reviewRequired)
        h.select([.codex])
        h.model.startPolling(intervalNanoseconds: 1_000_000, maintainingConnections: true)
        #expect(h.environment.events == ["migrateHome", "launch"])
        #expect(h.environment.projects == ["/", home] && h.environment.activeProjects == ["/"])
        #expect(h.migrationRecorded)
        await h.model.connectionMaintenanceTask?.value
        #expect(h.environment.launches == 1 && h.environment.child.stops == 0)
        #expect(h.environment.homeMigrations == 1 && h.environment.defaultInitializations == 0)
        // Stage two says what stage one did in this run.
        #expect(h.noticeKinds == [.movedCodexScopeToAllFolders])
        let moved = h.model.visibleConnectionMaintenanceNotice
        #expect(moved?.message == "Codex 범위를 모든 폴더로 넓혔어요. 설정의 프로젝트 탭에서 끌 수 있어요.")
        #expect(moved?.opensConnectionSettings == false && h.model.hasAttention)
        // Once: another pass does not say it again.
        await h.model.runConnectionMaintenanceAfterLaunch()
        #expect(h.noticeKinds == [.movedCodexScopeToAllFolders])
        // One file was edited. Codex was not run by either stage.
        var expected = SetupIntegrationHarness.noWritesOrRuns
        expected["scope.move"] = 1
        #expect(await h.writesAndRuns() == expected)
        await h.model.shutdownAppOwnedService()
    }

    @Test("An account home that cannot be read is not counted as having looked at the scope")
    func unreadableHomeIsNotRecorded() async {
        let defaults = Self.defaults(true)
        let h = SetupIntegrationHarness(codex: .installedNeedsHookReview(version: Self.bundled), defaults: defaults)
        let home = h.environment.defaultHome
        h.environment.homeReadFails = true
        h.environment.projects = [home]
        h.select([.codex])
        h.model.runConnectionMaintenanceBeforeServiceStart()
        #expect(!h.model.migrateHomeScopeToAllFoldersIfEligible())
        #expect(h.model.accountHomePath == nil)
        // Without the home, a home-only scope cannot be told from a chosen
        // list, so nothing was decided and nothing is written.
        #expect(!h.migrationRecorded)
        #expect(h.environment.projects == [home] && h.environment.homeMigrations == 0)
        await h.model.runConnectionMaintenanceAfterLaunch()
        #expect(!h.noticeKinds.contains(.movedCodexScopeToAllFolders))

        // The next start reads the home and still makes the one move.
        let next = SetupIntegrationHarness(codex: .installedNeedsHookReview(version: Self.bundled),
                                           serviceEnabled: true, defaults: defaults)
        next.environment.projects = [home]
        next.select([.codex])
        next.model.startPolling(intervalNanoseconds: 1_000_000, maintainingConnections: true)
        await next.model.connectionMaintenanceTask?.value
        #expect(next.environment.projects == ["/", home] && next.migrationRecorded)
        #expect(next.environment.events == ["migrateHome", "launch"])
        #expect(next.noticeKinds == [.movedCodexScopeToAllFolders])
        await next.model.shutdownAppOwnedService()
    }

    @Test("Stage one leaves every other scope as it is, and tries the move once per run",
          arguments: ["recorded", "custom", "empty", "missing", "unreadable", "codex-not-selected", "write-failed", "first-run"])
    func stageOneLeavesOtherScopes(_ scenario: String) async {
        let defaults = Self.defaults(true)
        if scenario == "recorded" { defaults.set(true, forKey: PetViewModel.allFoldersMigratedDefaultsKey) }
        let h = SetupIntegrationHarness(codex: .installedNeedsHookReview(version: Self.bundled), defaults: defaults)
        let home = h.environment.defaultHome
        let saved: [String]? = switch scenario {
        case "custom": ["/tmp/custom-codex-root"]
        case "empty": []
        case "missing": nil
        default: [home]
        }
        if let saved { h.environment.projects = saved }
        if scenario == "unreadable" { h.environment.scopeReadFails = true }
        if scenario == "write-failed" { h.environment.migrationFails = true }
        if scenario == "first-run" { h.begin([.codex]) } else { h.select(scenario == "codex-not-selected" ? [.claude] : [.codex]) }

        h.model.runConnectionMaintenanceBeforeServiceStart()
        h.model.runConnectionMaintenanceBeforeServiceStart()

        #expect(h.environment.scopeIsSaved == (saved != nil))
        #expect(h.environment.projects == saved ?? [])
        // A failed write is not recorded, so it is the one case that reaches
        // the writer; a second call in the same run does not reach it again.
        #expect(h.environment.homeMigrations == (scenario == "write-failed" ? 1 : 0))
        #expect(h.environment.defaultInitializations == 0 && h.environment.allFoldersChanges.isEmpty)
        #expect(h.environment.events.isEmpty && h.environment.launches == 0)
        // Nothing moved, so stage two has no move to tell of.
        await h.model.runConnectionMaintenanceAfterLaunch()
        #expect(!h.noticeKinds.contains(.movedCodexScopeToAllFolders))
        #expect(h.environment.projects == saved ?? [])
        #expect(await h.codex.inspections == 0)
        #expect(await h.hooks.calls == 0)
    }

    @Test("Turning all folders off is kept by auto-maintain at the next start")
    func turnedOffScopeStaysOffAtTheNextStart() async {
        let first = SetupIntegrationHarness(codex: .installedNeedsHookReview(version: Self.bundled),
                                            serviceEnabled: true, defaults: Self.defaults(true))
        let home = first.environment.defaultHome
        first.environment.projects = [home]
        first.select([.codex])
        first.model.startPolling(intervalNanoseconds: 1_000_000, maintainingConnections: true)
        await first.model.connectionMaintenanceTask?.value
        #expect(first.environment.projects == ["/", home])
        #expect(first.noticeKinds == [.movedCodexScopeToAllFolders])
        first.model.setAllFoldersScope(false)
        #expect(first.environment.projects == [home])
        await first.model.shutdownAppOwnedService()

        let next = SetupIntegrationHarness(codex: .installedNeedsHookReview(version: Self.bundled),
                                           serviceEnabled: true, defaults: first.defaults)
        next.environment.projects = [home]
        next.select([.codex])
        next.model.startPolling(intervalNanoseconds: 1_000_000, maintainingConnections: true)
        await next.model.connectionMaintenanceTask?.value
        #expect(next.environment.projects == [home] && next.environment.activeProjects == [home])
        #expect(next.environment.homeMigrations == 0 && next.environment.events == ["launch"])
        #expect(next.noticeKinds.isEmpty)
        await next.model.shutdownAppOwnedService()
    }

    // MARK: Stage two: what it repairs

    @Test("A missing connection file or an older block is repaired once, without starting the service",
          arguments: ["missing-shim", "older-block", "missing-shim-unselected"])
    func claudeRepair(_ scenario: String) async {
        let h = SetupIntegrationHarness(codex: .installedNeedsHookReview(version: Self.bundled), defaults: Self.defaults(true))
        await h.claude.setBroken(scenario == "older-block" ? Self.olderBlock : Self.missingShim)
        // The Claude detail button saves no selection, so the block alone is enough.
        h.select(scenario == "missing-shim-unselected" ? [] : [.claude])
        await h.model.runConnectionMaintenanceAfterLaunch()
        // The repair-only writer, never the one that turns setup on.
        #expect(await h.claude.repairs == 1)
        #expect(h.noticeKinds == [.repairedClaude])
        #expect(h.connection.inspection?.automaticConnectionReady == true)
        // Nothing else: no service start, no Codex, no folder, no terminal.
        var expected = SetupIntegrationHarness.noWritesOrRuns
        expected["claude.repair"] = 1
        #expect(await h.writesAndRuns() == expected)
        #expect(h.environment.events.isEmpty && !h.service.enabled)
        #expect(!h.model.isConnectionMaintenanceInFlight && !h.model.isOnboardingOperationInFlight)
        // A second pass in the same run finds it repaired and says nothing more.
        await h.model.runConnectionMaintenanceAfterLaunch()
        #expect(await h.claude.repairs == 1 && h.noticeKinds == [.repairedClaude])
    }

    @Test("A block the user removed between the check and the repair is not written back, and nothing is said",
          arguments: [true, false])
    func removedBlockIsNotRestored(selected: Bool) async {
        let h = SetupIntegrationHarness(defaults: Self.defaults(true))
        await h.claude.setBroken(Self.missingShim)
        await h.claude.removeBlockBeforeRepair()
        h.select(selected ? [.claude] : [])
        await h.model.runConnectionMaintenanceAfterLaunch()
        var expected = SetupIntegrationHarness.noWritesOrRuns
        expected["claude.repair"] = 1
        #expect(await h.writesAndRuns() == expected)
        // Setup is off, as the user left it: neither a repair nor a failure.
        #expect(h.connection.inspection?.isEnabled == false && h.connection.inspection?.needsShimRepair == false)
        #expect(h.noticeKinds.isEmpty && !h.model.hasAttention)
        await h.model.runConnectionMaintenanceAfterLaunch()
        #expect(await h.writesAndRuns() == expected)
        #expect(h.noticeKinds.isEmpty)
    }

    @Test("A repair that fails is reported and not tried again in the same run")
    func failedRepairIsNotRetried() async throws {
        let h = SetupIntegrationHarness(defaults: Self.defaults(true))
        await h.claude.setBroken(Self.missingShim, enableFails: true)
        h.select([.claude])
        await h.model.runConnectionMaintenanceAfterLaunch()
        #expect(await h.claude.repairs == 1 && h.noticeKinds == [.repairFailed])
        // Another pass, and turning the switch off and on again, find it still broken.
        await h.model.runConnectionMaintenanceAfterLaunch()
        h.model.setConnectionAutoMaintain(false)
        h.model.setConnectionAutoMaintain(true)
        await h.model.connectionMaintenanceTask?.value
        #expect(await h.claude.repairs == 1)
        #expect(await h.claude.enables == 0)
        #expect(h.noticeKinds == [.repairFailed])
        #expect(try #require(h.model.connectionMaintenanceNotices.first).opensConnectionSettings)
    }

    @Test("Setup the user turned off, an edited block and an unrepairable state are never written to",
          arguments: ["off", "edited", "edited-unselected", "not-repairable", "not-repairable-unselected", "healthy"])
    func claudeIsLeftAlone(_ scenario: String) async {
        let h = SetupIntegrationHarness(defaults: Self.defaults(true))
        switch scenario {
        case "edited", "edited-unselected": await h.claude.setBroken(Self.editedBlock)
        case "not-repairable", "not-repairable-unselected":
            await h.claude.setBroken(Inspection(isEnabled: false, canEnable: false, canDisable: false,
                detail: "Claude를 찾을 수 없습니다.", canLaunch: false, issue: .executableUnavailable, needsShimRepair: true))
        case "healthy":
            await h.claude.setBroken(Inspection(isEnabled: true, canEnable: false, canDisable: true, detail: "저장됨", canLaunch: true))
        default: break   // off: no block and no connection file, and enabling is possible
        }
        h.select(scenario.hasSuffix("unselected") ? [] : [.claude])
        await h.model.runConnectionMaintenanceAfterLaunch()
        #expect(await h.claude.inspections == 1)
        #expect(await h.writesAndRuns() == SetupIntegrationHarness.noWritesOrRuns)
        // Off is the user's choice and is not mentioned. A problem is mentioned
        // only for a Claude the user selected.
        let expected: [PetConnectionMaintenanceNotice.Kind] = ["edited", "not-repairable"].contains(scenario)
            ? [.claudeNeedsReview] : []
        #expect(h.noticeKinds == expected)
        #expect(h.environment.events.isEmpty)
    }

    // MARK: Stage two: what it only reports

    @Test("Codex is never run: its notices come from the saved scope and two saved versions",
          arguments: ["update", "same-version", "never-seen", "bundled-unreadable", "scope-missing",
                      "scope-unreadable", "scope-empty", "codex-not-selected"])
    func codexIsReportedFromSavedFilesOnly(_ scenario: String) async {
        let seen: String? = switch scenario {
        case "never-seen": nil
        case "same-version": Self.bundled
        default: "0.1.3"
        }
        // Whatever Codex itself would answer, it is not asked.
        let h = SetupIntegrationHarness(codex: .conflict(reason: "fixture conflict"),
                                        defaults: Self.defaults(true, seenPlugin: seen))
        await h.hooks.setState(.reviewRequired)
        if scenario == "bundled-unreadable" { await h.codex.setBundledVersion(nil) }
        let home = h.environment.defaultHome
        switch scenario {
        case "scope-missing": break
        case "scope-empty": h.environment.projects = []
        default: h.environment.projects = ["/", home]
        }
        if scenario == "scope-unreadable" { h.environment.scopeReadFails = true }
        let savedBefore = h.environment.scopeIsSaved, projectsBefore = h.environment.projects
        h.select(scenario == "codex-not-selected" ? [.claude] : [.codex])

        await h.model.runConnectionMaintenanceAfterLaunch()

        let expected: [PetConnectionMaintenanceNotice.Kind] = switch scenario {
        case "update": [.codexPluginUpdateAvailable]
        case "scope-missing": [.codexConnectionMissing]
        // The same version, no version read by a check the user started, an
        // app whose Plugin files cannot be read, an unreadable or emptied
        // scope, Codex not selected.
        default: []
        }
        #expect(h.noticeKinds == expected)
        #expect(h.model.connectionMaintenanceNotices.allSatisfy { $0.opensConnectionSettings })
        // No Plugin check, Hook check or executable check; no Plugin install
        // or update, scope write, or service change.
        #expect(await h.writesAndRuns() == SetupIntegrationHarness.noWritesOrRuns)
        #expect(h.environment.scopeIsSaved == savedBefore && h.environment.projects == projectsBefore)
        #expect(h.environment.events.isEmpty && !h.service.enabled)
        // The version in the app is read from its own files, and only when a
        // saved, readable, non-empty scope and a saved version make it matter.
        let comparesVersions = ["update", "same-version", "bundled-unreadable"].contains(scenario)
        #expect(await h.codex.bundledVersionReads == (comparesVersions ? 1 : 0))
        // Auto-maintain only reads the saved version.
        #expect(h.seenPluginVersion == seen)
        // The same notice is not repeated by another pass in this run.
        await h.model.runConnectionMaintenanceAfterLaunch()
        #expect(h.noticeKinds == expected)
        #expect(await h.writesAndRuns() == SetupIntegrationHarness.noWritesOrRuns)
    }

    @Test("Turned on, neither stage nor the check right after turning on runs Codex, whatever Codex would answer",
          arguments: ["update", "not-installed", "conflict", "no-codex", "hooks-untrusted", "hooks-unavailable"])
    func autoMaintainNeverRunsCodex(_ scenario: String) async {
        let state: CodexPluginSetupState = switch scenario {
        case "update": .updateAvailable(installedVersion: "0.1.3", bundledVersion: Self.bundled)
        case "not-installed": .notInstalled
        case "conflict": .conflict(reason: "fixture conflict")
        case "no-codex": .error(code: "codex_native_not_installed")
        default: .installedNeedsHookReview(version: Self.bundled)
        }
        let h = SetupIntegrationHarness(codex: state, serviceEnabled: true,
                                        defaults: Self.defaults(true, seenPlugin: Self.bundled))
        let home = h.environment.defaultHome
        h.environment.projects = [home]
        await h.hooks.setState(scenario == "hooks-unavailable" ? .unavailable(code: "hook_inspection_failed") : .reviewRequired)
        await h.claude.setBroken(Self.missingShim)
        h.select([.codex, .claude])

        // Stage one and stage two, through the launch path.
        h.model.startPolling(intervalNanoseconds: 1_000_000, maintainingConnections: true)
        await h.model.connectionMaintenanceTask?.value
        // The check that runs right after the switch is turned on.
        h.model.setConnectionAutoMaintain(false)
        h.model.setConnectionAutoMaintain(true)
        await h.model.connectionMaintenanceTask?.value

        #expect(await h.codex.inspections == 0)   // the Plugin check
        #expect(await h.hooks.calls == 0)         // the Hook check
        #expect(await h.codex.rechecks == 0)      // the check of the Codex executable
        #expect(await h.codex.connects == 0)
        // Only what saved files show is said. What Codex would have answered is not.
        #expect(h.noticeKinds == [.repairedClaude, .movedCodexScopeToAllFolders])
        #expect(h.model.codexPluginSetupState == .unchecked && h.model.codexHookReadiness == .unchecked)
        #expect(h.seenPluginVersion == Self.bundled)
        await h.model.shutdownAppOwnedService()
    }

    @Test("A check the user started saves the installed Plugin version it read, and a Plugin read as missing clears it")
    func userChecksRecordThePluginVersion() async {
        let h = SetupIntegrationHarness(codex: .updateAvailable(installedVersion: "0.1.3", bundledVersion: Self.bundled))
        h.begin([.codex])
        #expect(h.seenPluginVersion == nil)
        // The connection card's own check: the installed version, not the app's.
        await h.model.refreshConnectionSetup()
        #expect(await h.codex.inspections >= 1)
        #expect(h.seenPluginVersion == "0.1.3")
        await h.codex.setState(.installedNeedsHookReview(version: Self.bundled))
        await h.model.refreshConnectionSetup()
        #expect(h.seenPluginVersion == Self.bundled)
        // A check that could not tell leaves what was last read.
        for unknown in [CodexPluginSetupState.error(code: "codex_native_not_installed"), .conflict(reason: "fixture conflict"),
                        .unavailable(reason: "fixture")] {
            await h.codex.setState(unknown)
            await h.model.refreshCodexPluginSetup()
            #expect(h.model.codexPluginSetupState == unknown)
            #expect(h.seenPluginVersion == Self.bundled)
        }
        // Read as not installed: nothing is left to compare.
        await h.codex.setState(.marketplaceInstalledNeedsPlugin)
        await h.model.refreshCodexPluginSetup()
        #expect(h.seenPluginVersion == nil)
        await h.codex.setState(.installedNeedsHookReview(version: Self.bundled))
        await h.model.refreshCodexPluginSetup()
        await h.codex.setState(.notInstalled)
        await h.model.refreshCodexPluginSetup()
        #expect(h.seenPluginVersion == nil)
        // Connect installs the Plugin and saves the version it read back.
        await h.model.connectSelectedProviders(asConnectButton: true)
        #expect(await h.codex.connects == 1)
        #expect(h.model.codexPluginSetupState == .installedNeedsHookReview(version: "0.1.3"))
        #expect(h.seenPluginVersion == "0.1.3")
        // None of this was auto-maintain, and none of it read the app's version for a notice.
        #expect(await h.codex.bundledVersionReads == 0 && h.noticeKinds.isEmpty)
        await h.model.shutdownAppOwnedService()

        // The next start with a newer Plugin in the app: told from the saved
        // version alone. Connect turned auto-maintain on above.
        let next = SetupIntegrationHarness(codex: .conflict(reason: "never asked"), defaults: h.defaults)
        await next.codex.setBundledVersion("0.1.5")
        next.environment.projects = ["/", next.environment.defaultHome]
        next.select([.codex])
        await next.model.runConnectionMaintenanceAfterLaunch()
        #expect(next.noticeKinds == [.codexPluginUpdateAvailable])
        #expect(await next.writesAndRuns() == SetupIntegrationHarness.noWritesOrRuns)
        #expect(next.seenPluginVersion == "0.1.3")
    }

    @Test("Stage two does not start while a connection operation the user started is running, and blocks one while it runs")
    func singleOperation() async {
        let h = SetupIntegrationHarness(codex: .updateAvailable(installedVersion: "0.1.3", bundledVersion: Self.bundled),
                                        defaults: Self.defaults(true, seenPlugin: "0.1.3"))
        h.environment.projects = ["/", h.environment.defaultHome]
        h.select([.codex, .claude])
        let userGate = SetupIntegrationInspectionGate()
        await h.claude.setGate(userGate)
        let user = Task { await h.model.refreshConnectionSetup() }
        guard await userGate.isReached() else {
            Issue.record("The user's refresh never reached the Claude setup check")
            await userGate.release()
            await user.value
            return
        }
        #expect(h.model.isOnboardingOperationInFlight)
        await h.model.runConnectionMaintenanceAfterLaunch()
        #expect(h.noticeKinds.isEmpty && !h.model.isConnectionMaintenanceInFlight)
        #expect(await h.claude.inspections == 1)
        await userGate.release()
        await user.value

        // The other way round: while stage two reads the shell setup, Connect does not start.
        let maintenanceGate = SetupIntegrationInspectionGate()
        await h.claude.setGate(maintenanceGate)
        // The user's own refresh may have run Codex. Stage two adds no run.
        let inspectionsBefore = await h.codex.inspections, hookChecksBefore = await h.hooks.calls
        let maintenance = Task { await h.model.runConnectionMaintenanceAfterLaunch() }
        guard await maintenanceGate.isReached() else {
            Issue.record("Stage two never read the Claude setup")
            await maintenanceGate.release()
            await maintenance.value
            return
        }
        #expect(h.model.isConnectionMaintenanceInFlight && h.model.isOnboardingOperationInFlight)
        await h.model.connectSelectedProviders(asConnectButton: true)
        await h.model.enableClaudeTerminalAutoConnect()
        #expect(await h.codex.connects == 0)
        #expect(await h.claude.enables == 0 && h.environment.launches == 0)
        await maintenanceGate.release()
        await maintenance.value
        #expect(await h.codex.inspections == inspectionsBefore)
        #expect(await h.hooks.calls == hookChecksBefore)
        #expect(h.noticeKinds == [.codexPluginUpdateAvailable])
        #expect(!h.model.isConnectionMaintenanceInFlight && !h.model.isOnboardingOperationInFlight)
        #expect(await h.codex.connects == 0)
    }

    // MARK: Turning it on and off

    @Test("Accepting the offer saves the choice and checks once at once, without moving the scope",
          arguments: [true, false])
    func answeringTheOffer(accepts: Bool) async {
        let h = SetupIntegrationHarness(codex: .updateAvailable(installedVersion: "0.1.3", bundledVersion: Self.bundled),
                                        serviceEnabled: true, defaults: Self.defaults(nil, seenPlugin: "0.1.3"))
        let home = h.environment.defaultHome
        h.environment.projects = [home]
        await h.claude.setBroken(Self.missingShim)
        h.select([.codex, .claude])
        h.model.startPolling(intervalNanoseconds: 1_000_000, maintainingConnections: true)
        await h.model.connectionMaintenanceTask?.value
        #expect(h.noticeKinds == [.offerAutoMaintain] && h.model.hasAttention)

        h.model.setConnectionAutoMaintain(accepts)
        await h.model.connectionMaintenanceTask?.value
        #expect(h.savedAutoMaintain == accepts)
        #expect(h.model.connectionAutoMaintainConsent == (accepts ? .enabled : .disabled))
        // The scope is moved only at an app start, before the service reads it.
        #expect(h.environment.projects == [home] && h.environment.homeMigrations == 0 && !h.migrationRecorded)
        #expect(h.environment.launches == 1 && h.environment.child.stops == 0)
        if accepts {
            // The check at once: the repair, and the update told from the
            // saved version. Codex is not run for either.
            var expected = SetupIntegrationHarness.noWritesOrRuns
            expected["claude.repair"] = 1
            #expect(await h.writesAndRuns() == expected)
            #expect(await h.codex.bundledVersionReads == 1)
            #expect(h.noticeKinds == [.repairedClaude, .codexPluginUpdateAvailable])
        } else {
            #expect(await h.claude.inspections == 0)
            #expect(await h.codex.bundledVersionReads == 0)
            #expect(await h.writesAndRuns() == SetupIntegrationHarness.noWritesOrRuns)
            #expect(h.noticeKinds.isEmpty && !h.model.hasAttention)
        }
        #expect(await h.codex.connects == 0)
        await h.model.shutdownAppOwnedService()

        // The next run with the same preferences: the offer does not come back.
        let next = SetupIntegrationHarness(codex: .installedNeedsHookReview(version: Self.bundled), defaults: h.defaults)
        next.environment.projects = ["/tmp/custom-codex-root"]
        next.select([.codex, .claude])
        await next.model.runConnectionMaintenanceAfterLaunch()
        #expect(!next.noticeKinds.contains(.offerAutoMaintain))
        #expect(next.savedAutoMaintain == accepts)
        #expect(await next.claude.inspections == (accepts ? 1 : 0))
        #expect(await next.codex.bundledVersionReads == (accepts ? 1 : 0))
        #expect(await next.codex.inspections == 0)
    }

    @Test("The Settings switch saves each change; only turning it on checks, and the wizard never does")
    func settingsSwitch() async {
        let h = SetupIntegrationHarness(codex: .installedNeedsHookReview(version: Self.bundled),
                                        defaults: Self.defaults(false, seenPlugin: "0.1.3"))
        h.environment.projects = ["/", h.environment.defaultHome]
        await h.hooks.setState(.reviewRequired)
        h.select([.codex])
        h.model.setConnectionAutoMaintain(false)
        #expect(h.model.connectionMaintenanceTask == nil && h.savedAutoMaintain == false)
        h.model.setConnectionAutoMaintain(true)
        await h.model.connectionMaintenanceTask?.value
        // The check right after turning on reads saved files only.
        #expect(h.savedAutoMaintain == true && h.noticeKinds == [.codexPluginUpdateAvailable])
        #expect(await h.codex.bundledVersionReads == 1)
        // Already on: asking again is not "turned on just now".
        h.model.setConnectionAutoMaintain(true)
        await h.model.connectionMaintenanceTask?.value
        #expect(await h.codex.bundledVersionReads == 1)
        h.model.setConnectionAutoMaintain(false)
        #expect(h.savedAutoMaintain == false && h.model.connectionAutoMaintainConsent == .disabled)
        // What was already found stays until the user closes it.
        #expect(h.noticeKinds == [.codexPluginUpdateAvailable])
        // Codex was not run: no Plugin check, no Hook check.
        #expect(await h.writesAndRuns() == SetupIntegrationHarness.noWritesOrRuns)

        let wizard = SetupIntegrationHarness(codex: .installedNeedsHookReview(version: Self.bundled),
                                             defaults: Self.defaults(nil, seenPlugin: "0.1.3"))
        wizard.environment.projects = ["/", wizard.environment.defaultHome]
        wizard.begin([.codex])
        wizard.model.setConnectionAutoMaintain(true)
        await wizard.model.connectionMaintenanceTask?.value
        #expect(wizard.savedAutoMaintain == true)
        #expect(await wizard.codex.bundledVersionReads == 0 && wizard.noticeKinds.isEmpty)
        #expect(await wizard.writesAndRuns() == SetupIntegrationHarness.noWritesOrRuns)
    }

    // MARK: First run: the choice is made on the step before the setup step

    @Test("First run with the choice on connects the tools it finds once, with no button and no selection made")
    func firstRunConnectsAutomatically() async {
        let h = SetupIntegrationHarness(defaults: Self.defaults(true))
        h.model.beginFirstRunSetup()
        await h.model.connectAutomaticallyInFirstRun()
        #expect(await h.claude.enables == 1 && h.model.isConnectionSetupReady)
        // Codex is not installed in this fixture, so only Claude was taken.
        #expect(h.model.connectionSetup.selectedProviders == [.claude])
        #expect(await h.codex.connects == 0 && h.savedAutoMaintain == true)
        #expect(h.environment.folderChoices == 0 && h.environment.launchRequests == 0)
        // Once per app run: after that the card's own buttons try again.
        await h.model.connectAutomaticallyInFirstRun()
        #expect(await h.claude.enables == 1)
        await h.model.shutdownAppOwnedService()
    }

    @Test("First run without the choice on connects nothing by itself", arguments: [Bool?.none, false])
    func firstRunWaitsForTheButton(saved: Bool?) async {
        let h = SetupIntegrationHarness(defaults: Self.defaults(saved))
        h.model.beginFirstRunSetup()
        await h.model.connectAutomaticallyInFirstRun()
        #expect(await h.writesAndRuns() == SetupIntegrationHarness.noWritesOrRuns)
        #expect(h.model.connectionSetup.selectedProviders.isEmpty && h.savedAutoMaintain == saved)
        #expect(!h.model.isOnboardingOperationInFlight)
        // Turned on later in the same first run (back to the step before,
        // then on again): the connection that was never started starts.
        h.model.setConnectionAutoMaintain(true)
        await h.model.connectAutomaticallyInFirstRun()
        #expect(await h.claude.enables == 1 && h.model.isConnectionSetupReady)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Outside first run the automatic connection never starts, even with the choice on")
    func automaticConnectionIsFirstRunOnly() async {
        let h = SetupIntegrationHarness(defaults: Self.defaults(true))
        await h.model.connectAutomaticallyInFirstRun()
        #expect(await h.writesAndRuns() == SetupIntegrationHarness.noWritesOrRuns)
        #expect(h.model.connectionSetup.selectedProviders.isEmpty)
    }

    /// Whether `task` returned in time. A wait that never ends then fails the
    /// test instead of holding the shared test lock.
    private func returns(_ task: Task<Void, Never>, within seconds: Int = 5) async -> Bool {
        let completion = SetupIntegrationCompletion()
        let watcher = Task { await task.value; completion.done = true }
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while !completion.done, ContinuousClock.now < deadline { await Task.yield() }
        if !completion.done { task.cancel(); watcher.cancel() }
        return completion.done
    }

    /// A first run with the choice on whose read-only check is held at the
    /// gate, and an automatic connection that is waiting for that check.
    private func waitingAutomaticConnection() async
        -> (h: SetupIntegrationHarness, gate: SetupIntegrationInspectionGate, check: Task<Void, Never>, automatic: Task<Void, Never>)? {
        let h = SetupIntegrationHarness(defaults: Self.defaults(true))
        h.model.beginFirstRunSetup()
        let gate = SetupIntegrationInspectionGate()
        await h.claude.setGate(gate)
        let check = Task { await h.model.refreshConnectionSetup() }
        guard await gate.isReached() else { Issue.record("The read-only check never reached Claude"); return nil }
        let automatic = Task { await h.model.connectAutomaticallyInFirstRun() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !h.model.firstRunAutomaticConnectionPending, ContinuousClock.now < deadline { await Task.yield() }
        guard h.model.firstRunAutomaticConnectionPending else {
            Issue.record("The automatic connection never started waiting")
            await gate.release()
            return nil
        }
        return (h, gate, check, automatic)
    }

    @Test("The automatic connection waits for a check in flight, and the screen stays busy while it waits")
    func firstRunConnectionWaitsForTheCheckInFlight() async {
        guard let (h, gate, check, automatic) = await waitingAutomaticConnection() else { return }
        #expect(await h.claude.enables == 0 && h.model.isOnboardingOperationInFlight)
        // Busy: the card's own check and Connect button cannot start meanwhile.
        await h.model.connectSelectedProviders(asConnectButton: true)
        #expect(await h.claude.enables == 0)
        await gate.release()
        #expect(await returns(check))
        #expect(await returns(automatic))
        #expect(await h.claude.enables == 1 && h.model.isConnectionSetupReady)
        #expect(!h.model.isOnboardingOperationInFlight && !h.model.firstRunAutomaticConnectionPending)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Stop pressed while the automatic connection waits withdraws it; after that only a button connects")
    func stopWithdrawsTheWaitingAutomaticConnection() async {
        guard let (h, gate, check, automatic) = await waitingAutomaticConnection() else { return }
        h.model.cancelConnectionSetup()
        #expect(!h.model.firstRunAutomaticConnectionPending)
        await gate.release()
        #expect(await returns(check))
        #expect(await returns(automatic))
        #expect(await h.claude.enables == 0 && !h.model.isOnboardingOperationInFlight)
        // Not started again by itself in this run, whichever way it is asked.
        await h.model.connectAutomaticallyInFirstRun()
        await h.model.connectionSetupCardAppeared()
        #expect(await h.claude.enables == 0)
        h.model.setConnectionProviderSelected(.claude, selected: true)
        await h.model.connectSelectedProviders(asConnectButton: true)
        #expect(await h.claude.enables == 1 && h.model.isConnectionSetupReady)
        await h.model.shutdownAppOwnedService()
    }

    @Test("A waiting automatic connection whose card went away starts nothing, and starts when the card is back")
    func cancelledWaitCanStartAgain() async {
        guard let (h, gate, check, automatic) = await waitingAutomaticConnection() else { return }
        automatic.cancel()
        #expect(await returns(automatic))
        #expect(!h.model.firstRunAutomaticConnectionPending)
        await gate.release()
        #expect(await returns(check))
        #expect(await h.claude.enables == 0 && !h.model.isOnboardingOperationInFlight)
        await h.model.connectionSetupCardAppeared()
        #expect(await h.claude.enables == 1 && h.model.isConnectionSetupReady)
        await h.model.shutdownAppOwnedService()
    }

    @Test("Ending first run withdraws a waiting automatic connection")
    func endingFirstRunWithdrawsTheWaitingConnection() async {
        guard let (h, gate, check, automatic) = await waitingAutomaticConnection() else { return }
        h.model.endFirstRunSetup()
        await gate.release()
        #expect(await returns(check))
        #expect(await returns(automatic))
        #expect(await h.claude.enables == 0)
        #expect(!h.model.isOnboardingOperationInFlight && !h.model.firstRunAutomaticConnectionPending)
    }

    @Test("When the shared card appears, first run with the choice on connects in place of the read-only check; anywhere else it only checks")
    func cardAppearanceStartsTheFirstRunConnection() async {
        // Settings, with onboarding already complete.
        let h = SetupIntegrationHarness(defaults: Self.defaults(true))
        await h.model.connectionSetupCardAppeared()
        #expect(await h.claude.enables == 0 && h.model.connectionSetup.hasCurrentInspection)
        h.model.beginFirstRunSetup()
        await h.model.connectionSetupCardAppeared()
        #expect(await h.claude.enables == 1 && h.model.isConnectionSetupReady)
        // The card shown again in the same run only checks.
        let inspections = await h.claude.inspections
        await h.model.connectionSetupCardAppeared()
        #expect(await h.claude.enables == 1)
        #expect(await h.claude.inspections > inspections)
        await h.model.shutdownAppOwnedService()

        // First run with the choice off: the found tool is suggested, and
        // nothing is written until the button is pressed.
        let manual = SetupIntegrationHarness(defaults: Self.defaults(false))
        manual.model.beginFirstRunSetup()
        await manual.model.connectionSetupCardAppeared()
        #expect(await manual.claude.enables == 0)
        #expect(manual.model.connectionSetup.selectedProviders == [.claude])
        #expect(manual.environment.defaultInitializations == 0 && manual.environment.launchRequests == 0)
    }

    @Test("Onboarding's connection choice starts from the saved value and is saved as the auto-maintain choice",
          arguments: [Bool?.none, true, false])
    func onboardingChoiceIsBoundToTheSavedValue(saved: Bool?) async {
        let h = SetupIntegrationHarness(defaults: Self.defaults(saved))
        h.model.beginFirstRunSetup()
        let controller = PetFirstRunController(store: FirstRunRenderStore(), legalDocuments: .deferred)
        h.model.bindFirstRunConnectionChoice(controller)
        // On, except for a user who turned auto-maintain off before.
        let startsOn = saved != false
        #expect(controller.connectsToolsAutomatically == startsOn)
        controller.skipTutorial()
        controller.synchronizeAccount(id: "verified-account", email: nil)
        #expect(controller.continueAfterSignIn() && controller.step == .terms)
        #expect(h.savedAutoMaintain == saved)
        controller.connectsToolsAutomatically.toggle()
        #expect(controller.saveDataSharingPreferences())
        #expect(h.savedAutoMaintain == !startsOn)
        #expect(h.model.connectionAutoMaintainConsent == (startsOn ? .disabled : .enabled))
        // Saving the choice starts no check and no connection by itself.
        #expect(h.model.connectionMaintenanceTask == nil)
        #expect(await h.writesAndRuns() == SetupIntegrationHarness.noWritesOrRuns)
    }

    // MARK: Screen

    @Test("A notice marks the Pet for attention, is shown one at a time, and closing or opening Settings changes nothing else")
    func noticesOnThePet() async throws {
        let h = SetupIntegrationHarness(codex: .updateAvailable(installedVersion: "0.1.3", bundledVersion: Self.bundled),
                                        defaults: Self.defaults(true, seenPlugin: "0.1.3"))
        h.environment.projects = ["/", h.environment.defaultHome]
        await h.claude.setBroken(Self.missingShim)
        h.select([.codex, .claude])
        var attention: [Bool] = []
        var layouts = 0
        h.model.onAttentionChanged = { attention.append($0) }
        h.model.onPanelLayoutChanged = { layouts += 1 }
        #expect(!h.model.hasAttention && !h.model.hasVisibleStatusMessage)
        #expect(h.model.visibleConnectionMaintenanceNotice == nil)

        await h.model.runConnectionMaintenanceAfterLaunch()
        #expect(h.noticeKinds == [.repairedClaude, .codexPluginUpdateAvailable])
        #expect(h.model.hasAttention && h.model.hasVisibleStatusMessage)
        #expect(attention.last == true && layouts > 0)
        let repaired = try #require(h.model.connectionMaintenanceNotices.first)
        let update = try #require(h.model.connectionMaintenanceNotices.last)
        #expect(h.model.visibleConnectionMaintenanceNotice == repaired)
        #expect(repaired.message == "Claude 자동 연결을 복구했어요. 새 터미널부터 적용됩니다." && !repaired.opensConnectionSettings)
        #expect(update.message == "Codex Plugin 업데이트가 있어요." && update.opensConnectionSettings)

        // A notice that has no Settings button does not open Settings.
        h.model.openConnectionSettings(fromMaintenanceNotice: repaired.id)
        #expect(!h.model.isShowingSettings && h.noticeKinds.count == 2)
        h.model.dismissConnectionMaintenanceNotice(repaired.id)
        #expect(h.model.visibleConnectionMaintenanceNotice == update && h.model.hasAttention)

        // The button leads to the existing Connection tab; the notice is done.
        h.model.openConnectionSettings(fromMaintenanceNotice: update.id)
        #expect(h.model.isShowingSettings && h.model.selectedSettingsTab == .connection)
        #expect(h.noticeKinds.isEmpty && !h.model.hasAttention && attention.last == false)
        #expect(h.model.visibleConnectionMaintenanceNotice == nil)
        // Nothing was installed, updated or started by reading, closing or opening.
        var expected = SetupIntegrationHarness.noWritesOrRuns
        expected["claude.repair"] = 1
        #expect(await h.writesAndRuns() == expected)
        #expect(h.environment.events.isEmpty)
    }

    @Test("The note under Connect and the Settings switch follow the saved choice")
    func noteAndSwitch() async {
        let h = SetupIntegrationHarness()
        // With no tool chosen the button starts nothing, so it promises nothing.
        h.begin([])
        let empty = PetConnectionSetupView(viewModel: h.model)
        #expect(empty.guidanceStep == .chooseTools)
        #expect(!empty.primaryActionIsConnectButton && !empty.showsAutoMaintainConnectNote)
        h.select([.claude])
        await h.model.refreshConnectionSetup()
        let view = PetConnectionSetupView(viewModel: h.model)
        #expect(view.guidanceStep == .connect && view.primaryActionIsConnectButton)
        #expect(view.showsAutoMaintainConnectNote)
        #expect(PetConnectionAutoMaintainText.connectNote == "연결한 뒤에는 Blabee가 연결을 자동으로 유지합니다. 설정에서 끌 수 있어요."
            + " Codex 범위가 홈 폴더뿐이면 다음에 켤 때 모든 폴더로 한 번 넓혀요. 설정의 프로젝트 탭에서 끌 수 있어요.")
        var toggle = PetConnectionAutoMaintainSwitch(consent: h.model.connectionAutoMaintainConsent,
                                                     isBusy: h.model.isOnboardingOperationInFlight)
        #expect(!toggle.isOn && toggle.canChange)

        // The view's own primary action is the Connect button.
        await view.performPrimaryAction()
        #expect(h.savedAutoMaintain == true && h.model.isConnectionSetupReady)
        #expect(!PetConnectionSetupView(viewModel: h.model).showsAutoMaintainConnectNote)
        toggle = PetConnectionAutoMaintainSwitch(consent: h.model.connectionAutoMaintainConsent, isBusy: false)
        #expect(toggle.isOn)
        await h.model.shutdownAppOwnedService()

        // Turned off by the user: no note, and Connect does not turn it back on.
        let off = SetupIntegrationHarness(defaults: Self.defaults(false))
        off.begin([.claude])
        await off.model.refreshConnectionSetup()
        let offView = PetConnectionSetupView(viewModel: off.model)
        #expect(offView.guidanceStep == .connect && !offView.showsAutoMaintainConnectNote)
        await offView.performPrimaryAction()
        #expect(off.savedAutoMaintain == false && off.model.isConnectionSetupReady)
        await off.model.shutdownAppOwnedService()
    }

    @Test("Retry is not the Connect button: it shows no note and grants nothing")
    func retryIsNotTheConnectButton() async {
        let h = SetupIntegrationHarness()
        h.environment.registrationState = .unknown
        h.begin([.claude])
        await h.model.refreshConnectionSetup()
        await h.model.connectSelectedProviders()
        let view = PetConnectionSetupView(viewModel: h.model)
        #expect(view.guidanceStep == .retry)
        #expect(!view.primaryActionIsConnectButton && !view.showsAutoMaintainConnectNote)
        await view.performPrimaryAction()
        #expect(h.savedAutoMaintain == nil && h.model.connectionAutoMaintainConsent == .undecided)
        #expect(await h.claude.enables == 0)
    }
}
