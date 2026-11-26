import AppKit
import SwiftUI

/// What the Claude detail offers. Terminal auto-connect is the main way to
/// connect and asks for no folder: Claude connects in every folder. Opening a
/// window from the app stays as the second way, and is the only one where zsh
/// setup cannot be used (bash, fish, a linked .zshrc and so on).
struct ClaudeAutoConnectSettingsPresentation: Equatable {
    static var enableTitle: String {
        PetL10n.text("Turn On Terminal Auto-Connect", korean: "터미널 자동 연결 켜기")
    }
    static var enableDetail: String {
        PetL10n.text("Run claude as usual in a new zsh terminal and it connects to Blabee in any folder. There is no folder to choose.", korean: "새 zsh 터미널에서 평소처럼 claude를 실행하면 어느 폴더에서든 Blabee에 연결됩니다. 폴더를 고르지 않아도 됩니다.")
    }
    static var openWindowTitle: String {
        PetL10n.text("Open a New Claude Window from the App", korean: "앱에서 새 Claude 창 열기")
    }

    let status: String
    /// Guidance once saved, or why the main button cannot be used.
    let detail: String?
    /// Done by the same rule as the shared setup card's Claude row.
    let isReady: Bool
    let canEnable: Bool
    let canOpenWindow: Bool
    /// Terminal auto-connect cannot be made ready here, but a window can open.
    let windowIsOnlyOption: Bool

    var openWindowDetail: String {
        let choose = PetL10n.text("Choose a working folder to open a new connected Claude window there.", korean: "작업 폴더를 선택하면 그 폴더에서 연결된 새 Claude 창을 엽니다.")
        guard windowIsOnlyOption else { return choose }
        return PetL10n.text("Terminal auto-connect cannot be used in this environment. Open a connected Claude window from the app instead. ", korean: "이 환경에서는 터미널 자동 연결을 쓸 수 없습니다. 대신 앱에서 연결된 새 Claude 창을 열 수 있습니다. ") + choose
    }

    init(inspection: ClaudeAutoConnectSetup.Inspection?, setup: PetConnectionSetupProviderState,
         supportsSetup: Bool, isBusy: Bool, canStartWindow: Bool, hasTerminal: Bool) {
        let saved = inspection?.automaticConnectionReady == true
        isReady = saved && setup.status == .configured
        canEnable = supportsSetup && !isBusy && !saved && inspection?.canEnable == true
        canOpenWindow = supportsSetup && canStartWindow && hasTerminal
        windowIsOnlyOption = inspection.map { !saved && !$0.canEnable && $0.canLaunch } ?? false

        func label(_ english: String, _ korean: String) -> String {
            PetL10n.text("Terminal auto-connect: \(english)", korean: "터미널 자동 연결: \(korean)")
        }
        let needsAttention = label("needs attention", "확인 필요")
        guard let inspection else {
            status = label("checking", "확인 중"); detail = nil
            return
        }
        if isReady {
            status = label("on", "켜짐")
            detail = PetL10n.text("Run claude in a new terminal.", korean: "새 터미널에서 claude를 실행하세요.")
        } else if saved || !supportsSetup {
            // Saved but not confirmed by the shared card, or not the installed
            // app: its explanation says what is still missing.
            status = inspection.isEnabled ? needsAttention : label("off", "꺼짐")
            detail = setup.detail.isEmpty ? nil : setup.detail
        } else if !inspection.canEnable {
            status = !inspection.isEnabled && inspection.issue == .unsupportedShell
                ? label("unavailable", "사용할 수 없음") : needsAttention
            detail = inspection.detail
        } else if inspection.needsShimRepair {
            status = label("needs repair", "복구 필요"); detail = inspection.detail
        } else if inspection.isEnabled {
            status = label("needs update", "업데이트 필요"); detail = inspection.detail
        } else {
            status = label("off", "꺼짐"); detail = nil
        }
    }
}

/// Configuration and verified session readiness are deliberately separate.
/// The controller lives with the model so closing settings does not lose a
/// pending launch or mistake another conversation's ACK for this one.
struct ClaudeAutoConnectSettingsView: View {
    @ObservedObject private var localization = PetLocalization.shared
    @ObservedObject private var viewModel: PetViewModel
    @ObservedObject private var connection: PetClaudeConnectionController
    @State private var terminals: [ClaudeInstalledLauncher.TerminalApplication] = []
    @State private var terminal: ClaudeInstalledLauncher.TerminalApplication = .terminal
    @State private var ghosttyNeedsUpdate = false
    @State private var didDetectTerminals = false
    @State private var autoConnectUpdateError: String?

    init(viewModel: PetViewModel) {
        self.viewModel = viewModel
        connection = viewModel.claudeConnection
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            currentConnections
            Divider()
            // Main way to connect: no folder, no window, only shell setup.
            Text(PetL10n.text("Terminal Auto-Connect", korean: "터미널 자동 연결")).font(.blabee(.body, weight: .semibold))
            Text(ClaudeAutoConnectSettingsPresentation.enableDetail)
                .font(.blabee(.caption)).foregroundStyle(.secondary)
            Label(presentation.status, systemImage: presentation.isReady ? "checkmark.circle.fill" : "circle.dotted")
                .font(.blabee(.caption, weight: .semibold))
                .foregroundStyle(presentation.isReady ? Color.green : Color.primary)
                .accessibilityIdentifier("claude-terminal-auto-connect-status")
            if let detail = presentation.detail {
                Text(detail).font(.blabee(.caption)).foregroundStyle(.secondary)
            }
            if let issue = viewModel.claudeTerminalAutoConnectIssue {
                Text(issue).font(.blabee(.caption))
            }
            HStack(spacing: 8) {
                Button(ClaudeAutoConnectSettingsPresentation.enableTitle) {
                    Task { await viewModel.enableClaudeTerminalAutoConnect() }
                }
                .buttonStyle(.borderedProminent).petCapsuleButtonBorder()
                .disabled(!presentation.canEnable)
                .accessibilityIdentifier("claude-terminal-auto-connect-enable")
                if connection.isWorking, !isOpeningWindow { ProgressView().controlSize(.small) }
            }
            Divider()
            // Second way: the app opens a window in a folder the person picks.
            Text(ClaudeAutoConnectSettingsPresentation.openWindowTitle).font(.blabee(.body, weight: .semibold))
            Text(presentation.openWindowDetail)
                .font(.blabee(.caption)).foregroundStyle(.secondary)
            if !terminals.isEmpty {
                Picker(PetL10n.text("Terminal to use", korean: "사용할 터미널"), selection: $terminal) {
                    ForEach(terminals, id: \.self) { item in Text(item.label).tag(item) }
                }
                .disabled(connection.isWorking)
            } else {
                Text(PetL10n.text("No supported terminal found. Install Terminal or Ghostty, then check again.", korean: "지원하는 터미널을 찾지 못했습니다. Terminal 또는 Ghostty를 설치한 뒤 다시 확인해 주세요."))
                    .font(.blabee(.caption))
            }
            if ghosttyNeedsUpdate {
                Text(PetL10n.text("Ghostty connections require version 1.3 or later. You can use Terminal now.", korean: "Ghostty로 연결하려면 1.3 이상이 필요합니다. 지금은 Terminal로 연결할 수 있습니다."))
                    .font(.blabee(.caption)).foregroundStyle(.secondary)
            }
            if connection.phase != .idle {
                Label(PetL10n.text("New Connection · \(connection.phase.title)", korean: "새 연결 · \(connection.phase.title)"),
                      systemImage: connection.phase == .connected ? "checkmark.circle.fill" : "circle.dotted")
                    .font(.blabee(.caption, weight: .semibold))
                    .foregroundStyle(connection.phase == .connected ? Color.green : Color.primary)
                    .accessibilityIdentifier("claude-connection-status")
                Text(connection.detail).font(.blabee(.caption))
            }
            if connection.launchUnconfirmed {
                Text(PetL10n.text("Unable to confirm the window-opening response. Check any opened Claude window and macOS app-control prompts. Checking for the same session's response will continue.", korean: "창 열기 응답을 확인하지 못했습니다. 이미 열린 Claude 창과 macOS의 앱 제어 허용 요청을 확인해 주세요. 같은 세션의 연결 응답을 계속 확인합니다."))
                    .font(.blabee(.caption)).foregroundStyle(.secondary)
            }
            if connection.delayed, connection.isWaiting {
                Text(PetL10n.text("No response yet. Check requests in the opened Claude window, then choose Open a New Claude Window from the App again if needed.", korean: "아직 응답이 없습니다. 열린 Claude 창의 요청을 확인한 뒤, 필요하면 앱에서 새 Claude 창 열기를 다시 선택해 주세요."))
                    .font(.blabee(.caption)).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button(ClaudeAutoConnectSettingsPresentation.openWindowTitle) {
                    Task { await viewModel.connectClaudeSession(terminal: terminal) }
                }
                .disabled(!presentation.canOpenWindow)
                .accessibilityIdentifier("claude-connect")
                if connection.phase == .needsSelection {
                    Button(PetL10n.text("View Connected Session", korean: "연결한 세션 보기")) { Task { await viewModel.showConnectedClaudeSession() } }
                        .disabled(viewModel.isSwitchingProvider)
                }
                if connection.phase == .needsProbe {
                    Button(PetL10n.text("Recheck Connection", korean: "연결 다시 확인")) { Task { await viewModel.recheckConnectedClaudeSession() } }
                        .disabled(!viewModel.canRecheckConnectedClaudeSession)
                }
                if connection.isWorking, isOpeningWindow { ProgressView().controlSize(.small) }
            }
            .buttonStyle(.bordered).petCapsuleButtonBorder()
            DisclosureGroup(PetL10n.text("Terminal Auto-Connect Settings", korean: "터미널 자동 연결 설정")) {
                VStack(alignment: .leading, spacing: 8) {
                    if let inspection = connection.inspection {
                        Text(inspection.isEnabled ? PetL10n.text("Auto-connect settings saved", korean: "자동 연결 설정 저장됨") : PetL10n.text("Auto-connect settings not saved", korean: "자동 연결 설정 저장 안 됨"))
                            .font(.blabee(.caption, weight: .semibold))
                        Text(inspection.detail).font(.blabee(.caption))
                        if inspection.isEnabled, inspection.needsSetupRefresh, inspection.canEnable {
                            Button(PetL10n.text("Update Auto-Connect Settings", korean: "자동 연결 설정 업데이트")) {
                                Task {
                                    autoConnectUpdateError = nil
                                    do {
                                        _ = try await connection.configureAutomaticConnection()
                                    } catch is CancellationError {
                                    } catch {
                                        autoConnectUpdateError = (error as? LocalizedError)?.errorDescription
                                            ?? PetL10n.text("Unable to update auto-connect settings. Please check again.", korean: "자동 연결 설정을 업데이트하지 못했습니다. 다시 확인해 주세요.")
                                    }
                                }
                            }
                            .disabled(connection.isWorking)
                            .accessibilityIdentifier("claude-auto-connect-update")
                        }
                        if let autoConnectUpdateError {
                            Text(autoConnectUpdateError).font(.blabee(.caption)).foregroundStyle(.secondary)
                        }
                        if inspection.canDisable {
                            Button(PetL10n.text("Disable Terminal Auto-Connect", korean: "터미널 자동 연결 끄기")) {
                                Task { await connection.disableAutomaticConnection() }
                            }.disabled(connection.isWorking)
                        }
                    }
                    Button(PetL10n.text("Recheck Environment", korean: "사용 환경 다시 확인")) {
                        detectTerminals()
                        Task { await viewModel.refreshAllOnboardingSettings() }
                    }.disabled(connection.isWorking)
                    Text(PetL10n.text("Current terminals and conversations will remain open. Disabling auto-connect applies to launches in new terminals.", korean: "현재 터미널과 실행 중인 대화는 유지됩니다. 자동 연결을 끄면 이후 새 터미널의 실행부터 적용됩니다."))
                        .font(.blabee(.caption)).foregroundStyle(.secondary)
                }
                .padding(.top, 6)
            }
            .font(.blabee(.caption))
        }
        .fixedSize(horizontal: false, vertical: true)
        // Both this detail pane and the shared setup card may appear in the
        // same update. Use one guarded inspection so neither loses discovery.
        .task { detectTerminals(); await viewModel.refreshConnectionSetup() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("claude-auto-connect-settings")
    }

    private var presentation: ClaudeAutoConnectSettingsPresentation {
        .init(inspection: connection.inspection, setup: viewModel.connectionSetup.state(for: .claude),
              supportsSetup: viewModel.supportsClaudeConnectionSetup,
              isBusy: viewModel.isOnboardingOperationInFlight,
              canStartWindow: connection.canStart, hasTerminal: !terminals.isEmpty)
    }

    /// The window flow is in one of its own working phases. Other busy time
    /// (inspection, saving shell setup) belongs to terminal auto-connect.
    private var isOpeningWindow: Bool {
        [.configuring, .preparingService, .openingTerminal].contains(connection.phase)
    }

    private var sessionEntries: [PetProviderInboxSession] {
        (viewModel.snapshot?.providerInbox?.sessions ?? []).filter {
            $0.session.context.provider == .claude && $0.session.state != "disconnected"
        }
    }

    private var currentConnections: some View {
        let summary = viewModel.claudeSettingsSummary
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(PetL10n.text("Claude Connection Status", korean: "Claude 연결 상태")).font(.blabee(.body, weight: .semibold))
                Spacer(minLength: 0)
                PetSettingsStatusBadge(tone: summary.tone, title: summary.title)
            }
            .accessibilityIdentifier("claude-session-summary")
            Text(summary.detail).font(.blabee(.caption)).foregroundStyle(.secondary)
            ForEach(sessionEntries, id: \.session.id) { entry in
                currentSession(entry)
            }
        }
    }

    private func currentSession(_ entry: PetProviderInboxSession) -> some View {
        let session = entry.session
        let status = viewModel.claudeSessionSettingsStatus(entry)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text(session.title).font(.blabee(.caption, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                PetSettingsStatusBadge(tone: status.tone, title: status.title)
            }
            Text(session.cwd).font(.blabee(.caption2)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(session.cwd)
            Text(status.detail).font(.blabee(.caption)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button(PetL10n.text("Check Connection", korean: "연결 확인")) {
                    Task { await viewModel.checkClaudeConnection(session: session) }
                }
                Button(PetL10n.text("Disconnect", korean: "연결 해제")) {
                    Task { await viewModel.disconnectClaudeSession(session: session) }
                }
            }
            .buttonStyle(.bordered).petCapsuleButtonBorder()
            .disabled(!viewModel.canControlClaudeSession(session))
        }
        .padding(12)
        .petInsetSurface(cornerRadius: PetPanelVisualStyle.rowRadius)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("claude-settings-session-\(session.id)")
    }

    private func detectTerminals() {
        #if BLABEE_TEST_APP
        // The shared settings screen must not inspect the user's installed
        // terminals or running conversations while showing an M1 scenario.
        terminals = [.terminal]
        terminal = .terminal
        ghosttyNeedsUpdate = false
        didDetectTerminals = true
        #else
        var installed = Set<String>()
        ghosttyNeedsUpdate = false
        for item in ClaudeInstalledLauncher.TerminalApplication.allCases {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID) else { continue }
            if item == .ghostty {
                let version = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                guard PetClaudeLauncher.supportsGhosttyVersion(version) else {
                    ghosttyNeedsUpdate = true
                    continue
                }
            }
            installed.insert(item.bundleID)
        }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        terminals = PetClaudeLauncher.availableTerminals(installedBundleIDs: installed)
        if (!didDetectTerminals || !terminals.contains(terminal)),
           let recommended = PetClaudeLauncher.recommendedTerminal(installedBundleIDs: installed, runningBundleIDs: running) {
            terminal = recommended
        }
        didDetectTerminals = true
        #endif
    }
}
