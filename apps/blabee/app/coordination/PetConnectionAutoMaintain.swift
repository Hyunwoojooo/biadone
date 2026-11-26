import Foundation

/// Whether Blabee may repair, when it starts, connections the user had
/// already set up. Until the user decides, starting the app checks nothing
/// and changes nothing: explicit buttons remain the only way to set up.
/// First run asks for the same choice before its setup step; turned on
/// there, it also lets that step start the first connection by itself.
enum PetConnectionAutoMaintainConsent: Equatable, Sendable {
    case undecided, enabled, disabled
}

/// One Bool in the user's preferences. A missing value means undecided.
struct PetConnectionAutoMaintainStore {
    static let defaultsKey = "com.biadone.blabee.connection.autoMaintain.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults) { self.defaults = defaults }

    var consent: PetConnectionAutoMaintainConsent {
        get {
            // Anything that is not a saved Bool is no decision at all.
            guard let saved = defaults.object(forKey: Self.defaultsKey) as? Bool else { return .undecided }
            return saved ? .enabled : .disabled
        }
        nonmutating set {
            switch newValue {
            case .undecided: defaults.removeObject(forKey: Self.defaultsKey)
            case .enabled: defaults.set(true, forKey: Self.defaultsKey)
            case .disabled: defaults.set(false, forKey: Self.defaultsKey)
            }
        }
    }
}

/// The Codex Plugin version that a check the user started last read as
/// installed. Auto-maintain never runs Codex, so this saved value is how it
/// knows that the Plugin in the app is a different one. One String in the
/// user's preferences; a missing value means there is nothing to compare.
struct PetCodexPluginVersionStore {
    static let defaultsKey = "com.biadone.blabee.connection.codexPluginVersion.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults) { self.defaults = defaults }

    var installedVersion: String? {
        // Anything that is not a saved, non-empty String is no version.
        guard let saved = defaults.object(forKey: Self.defaultsKey) as? String, !saved.isEmpty else { return nil }
        return saved
    }

    /// Follows a Plugin state that was just read from Codex. A state that
    /// says nothing about the installed Plugin leaves the value as it is.
    func record(_ state: CodexPluginSetupState) {
        switch state {
        case let .installedNeedsHookReview(version):
            save(version)
        case let .updateAvailable(installedVersion, _):
            save(installedVersion)
        case .notInstalled, .marketplaceInstalledNeedsPlugin:
            if defaults.object(forKey: Self.defaultsKey) != nil { defaults.removeObject(forKey: Self.defaultsKey) }
        case .unchecked, .unavailable, .legacyInstallationDetected, .conflict, .error:
            break
        }
    }

    private func save(_ version: String) {
        guard installedVersion != version else { return }
        defaults.set(version, forKey: Self.defaultsKey)
    }
}

/// What auto-maintain found or did, shown where the selection delivery
/// notice is shown. A notice never opens a window, sends a system
/// notification or starts a repair; it is only read and closed.
struct PetConnectionMaintenanceNotice: Equatable, Identifiable, Sendable {
    enum Kind: Hashable, Sendable {
        /// Shown once to a user who connected before auto-maintain existed.
        case offerAutoMaintain
        /// The connection file was created again, or an older block was updated.
        case repairedClaude
        case claudeNeedsReview
        /// The Plugin in the app is not the version last read as installed.
        case codexPluginUpdateAvailable
        case codexConnectionMissing
        /// Stage one moved a home-only Codex scope to all folders in this run.
        case movedCodexScopeToAllFolders
        case repairFailed
    }

    let id: UUID
    let kind: Kind
    /// The state that was found, in the words the connection screen uses.
    let reason: String?

    init(id: UUID = UUID(), kind: Kind, reason: String? = nil) {
        self.id = id
        self.kind = kind
        self.reason = reason
    }

    var isOffer: Bool { kind == .offerAutoMaintain }

    /// Something Blabee did or offers, rather than a problem to look at.
    var isInformational: Bool {
        switch kind {
        case .offerAutoMaintain, .repairedClaude, .movedCodexScopeToAllFolders: true
        case .claudeNeedsReview, .codexPluginUpdateAvailable, .codexConnectionMissing, .repairFailed: false
        }
    }

    var message: String {
        switch kind {
        case .offerAutoMaintain:
            PetL10n.text("Let Blabee keep your connections working?", korean: "Blabee가 연결을 자동으로 유지할까요?")
        case .repairedClaude:
            PetL10n.text("Claude auto-connect was repaired. It applies from a new terminal.", korean: "Claude 자동 연결을 복구했어요. 새 터미널부터 적용됩니다.")
        case .claudeNeedsReview:
            PetL10n.text("Check Claude auto-connect.", korean: "Claude 자동 연결을 확인해 주세요.")
        case .codexPluginUpdateAvailable:
            PetL10n.text("A Codex Plugin update is available.", korean: "Codex Plugin 업데이트가 있어요.")
        case .codexConnectionMissing:
            PetL10n.text("The Codex connection is missing.", korean: "Codex 연결이 빠져 있어요.")
        case .movedCodexScopeToAllFolders:
            PetL10n.text("The Codex scope was widened to all folders. You can turn that off in Settings → Projects.",
                         korean: "Codex 범위를 모든 폴더로 넓혔어요. 설정의 프로젝트 탭에서 끌 수 있어요.")
        case .repairFailed:
            PetL10n.text("Claude auto-connect could not be repaired.", korean: "Claude 자동 연결을 복구하지 못했어요.")
        }
    }

    /// The second line. Only the offer explains itself; the others repeat
    /// the state that was found, when there is one to name.
    var detail: String? {
        isOffer ? PetConnectionAutoMaintainText.offerDetail : reason
    }

    /// The notices that send the user to Settings → Connection, where the
    /// existing buttons do the work. A notice by itself changes nothing.
    var opensConnectionSettings: Bool {
        switch kind {
        case .claudeNeedsReview, .codexPluginUpdateAvailable, .codexConnectionMissing, .repairFailed: true
        // The scope is changed in the Projects tab, not the Connection tab.
        case .offerAutoMaintain, .repairedClaude, .movedCodexScopeToAllFolders: false
        }
    }
}

enum PetConnectionAutoMaintainText {
    static var title: String { PetL10n.text("Keep Connections Working", korean: "연결 자동 유지") }

    /// Under the Settings switch. Turning auto-maintain on is also what lets
    /// the next start widen a home-only Codex scope, so every text that asks
    /// for this consent ends with `scopeWidening`.
    static var explanation: String {
        PetL10n.text("When Blabee starts, it repairs connections you already set up and tells you about what it cannot fix. It never sets up a new connection.",
                     korean: "Blabee를 켤 때 이미 설정한 연결이 끊겼으면 스스로 고치고, 못 고치는 것은 알려 드려요. 없던 연결을 새로 만들지는 않아요.")
            + " " + scopeWidening
    }

    /// The one change auto-maintain makes that is not a repair.
    static var scopeWidening: String {
        PetL10n.text("If the Codex scope is only your home folder, the next start widens it to all folders once. You can turn that off in Settings → Projects.",
                     korean: "Codex 범위가 홈 폴더뿐이면 다음에 켤 때 모든 폴더로 한 번 넓혀요. 설정의 프로젝트 탭에서 끌 수 있어요.")
    }

    /// The offer on the Pet, which shows three lines of it. It is shorter
    /// than the Settings text so that the scope sentence is not cut off.
    static var offerDetail: String {
        PetL10n.text("When Blabee starts, it repairs connections you already set up.",
                     korean: "Blabee를 켤 때 끊긴 연결을 스스로 고치고, 못 고치는 것은 알려 드려요.")
            + " " + scopeWidening
    }

    /// Under the shared card's Connect button, while the choice is still open.
    static var connectNote: String {
        PetL10n.text("After you connect, Blabee keeps the connection working automatically. You can turn this off in Settings.",
                     korean: "연결한 뒤에는 Blabee가 연결을 자동으로 유지합니다. 설정에서 끌 수 있어요.")
            + " " + scopeWidening
    }

    /// First run asks on the step before the setup step, with the choice on.
    /// It is the one place that also starts a connection, so it names what
    /// connecting installs and edits. That connection saves all folders at
    /// once, so the scope is told here in its own words and not with
    /// `scopeWidening`, whose "next start" would be the wrong time.
    static var firstRunChoiceTitle: String {
        PetL10n.text("Connect Codex and Claude Automatically", korean: "Codex·Claude 자동 연결")
    }

    static var firstRunChoiceCaption: String {
        PetL10n.text("Tool connection", korean: "도구 연결")
    }

    static var firstRunChoiceDetail: String {
        PetL10n.text("Connects your installed Codex and Claude in the next step. After that, when Blabee starts it repairs a broken connection and tells you about what it cannot fix. It installs the Blabee Plugin in Codex and adds a connection block to ~/.zshrc for Claude. Codex cards come from all folders; a folder list you chose is kept, and you can change this in Settings → Projects. Turn this off to connect by hand in the next step.",
                     korean: "다음 단계에서 설치된 Codex와 Claude를 바로 연결하고, 그 뒤로는 Blabee를 켤 때 끊긴 연결을 스스로 고치고 못 고치는 것은 알려 드려요. Codex에는 Blabee Plugin을 설치하고, Claude용으로 ~/.zshrc에 연결 블록을 추가합니다. Codex 카드는 모든 폴더에서 받아요. 직접 고른 폴더 목록은 그대로 두고, 설정의 프로젝트 탭에서 바꿀 수 있어요. 끄면 다음 단계에서 직접 연결하면 돼요.")
    }

    static var turnOn: String { PetL10n.text("Turn On", korean: "자동 유지 켜기") }
    static var notNow: String { PetL10n.text("Not Now", korean: "지금은 안 함") }
    static var openConnectionSettings: String { PetL10n.text("Open Connection Settings", korean: "연결 설정 열기") }
    static var close: String { PetL10n.text("Close", korean: "닫기") }
}

/// The switch in Settings → Connection. Undecided shows as off: nothing is
/// maintained until the user turns it on.
struct PetConnectionAutoMaintainSwitch: Equatable, Sendable {
    let isOn: Bool
    /// Turning it on runs a check at once, so it waits for other connection work.
    let canChange: Bool

    init(consent: PetConnectionAutoMaintainConsent, isBusy: Bool) {
        isOn = consent == .enabled
        canChange = !isBusy
    }
}

/// What auto-maintain does with a state it read. These only decide; the view
/// model reads and acts. Nothing here installs or updates a Codex Plugin,
/// creates a scope, or turns on setup the user does not have, and nothing
/// here needs Codex to be run: the Codex decisions take saved values only.
enum PetConnectionMaintenanceRules {
    typealias Kind = PetConnectionMaintenanceNotice.Kind

    enum ClaudeAction: Equatable, Sendable { case nothing, repair, review }

    /// A Blabee block that is still in .zshrc is repaired when its connection
    /// file is gone or the block is in an older format, whether or not Claude
    /// is in the saved selection: the Claude detail button saves no
    /// selection. Other problems are only reported, and only for a selected
    /// Claude.
    static func claudeAction(for inspection: ClaudeAutoConnectSetup.Inspection, isSelected: Bool) -> ClaudeAction {
        if (inspection.needsShimRepair || inspection.needsSetupRefresh) && inspection.canEnable { return .repair }
        guard isSelected, !inspection.automaticConnectionReady else { return .nothing }
        // Auto-maintain never turns on setup that is off and does not mention it.
        return isOff(inspection) ? .nothing : .review
    }

    /// What to say after the one repair, from the setup read back afterwards.
    /// Setup that is off by then had its block taken out between the check
    /// and the repair. The repair wrote nothing, and that is not a failure.
    static func claudeRepairNotice(after inspection: ClaudeAutoConnectSetup.Inspection) -> Kind? {
        if inspection.automaticConnectionReady { return .repairedClaude }
        return isOff(inspection) ? nil : .repairFailed
    }

    /// No block and no connection file: never set up, or turned off by the user.
    private static func isOff(_ inspection: ClaudeAutoConnectSetup.Inspection) -> Bool {
        !inspection.isEnabled && !inspection.needsShimRepair && inspection.issue != .manualReview
    }

    /// The saved Codex scope. Reading it runs nothing.
    enum CodexScope: Equatable, Sendable { case unreadable, missing, empty, saved }

    enum CodexScopeDecision: Equatable, Sendable {
        case notify(Kind)
        case leaveAlone
        case comparePluginVersion
    }

    static func codexScopeDecision(_ scope: CodexScope) -> CodexScopeDecision {
        switch scope {
        case .missing: .notify(.codexConnectionMissing)
        // An unreadable file is reported by the connection screen when it is
        // opened. An empty list is how the user turns Codex off.
        case .unreadable, .empty: .leaveAlone
        case .saved: .comparePluginVersion
        }
    }

    /// The Plugin in the app against the installed version that a check the
    /// user started last read. Either one missing means nothing to tell. A
    /// Plugin that was removed, turned off or left untrusted since then is
    /// not seen here: knowing that needs Codex to be run.
    static func codexPluginUpdateNotice(bundledVersion: String?, lastSeenInstalledVersion: String?) -> Kind? {
        guard let bundledVersion, let lastSeenInstalledVersion,
              !bundledVersion.isEmpty, !lastSeenInstalledVersion.isEmpty,
              bundledVersion != lastSeenInstalledVersion else { return nil }
        return .codexPluginUpdateAvailable
    }
}
