import Foundation
import Testing
@testable import BlabeeCoordinator

/// The saved choice, the saved Plugin version, the decisions made from a
/// state that was read, and the wording. Nothing here reads a shell file, runs
/// Codex or touches a real preferences domain; the launch behavior itself is
/// covered on the shared setup fixtures in PetConnectionSetupIntegrationTests.swift.
@Suite("Connection auto-maintain: the saved choice, the rules and the wording", .petLanguage(.korean))
@MainActor
struct PetConnectionAutoMaintainTests {
    private typealias Inspection = ClaudeAutoConnectSetup.Inspection
    private typealias Rules = PetConnectionMaintenanceRules
    private typealias Notice = PetConnectionMaintenanceNotice

    @Test("The choice is one saved Bool, and a missing or unusable value is undecided")
    func savedChoice() {
        let key = "com.biadone.blabee.connection.autoMaintain.v1"
        #expect(PetConnectionAutoMaintainStore.defaultsKey == key)
        let defaults = SetupIntegrationDefaults()
        let store = PetConnectionAutoMaintainStore(defaults: defaults)
        #expect(store.consent == .undecided)
        // Reading an undecided choice saves nothing.
        #expect(defaults.object(forKey: key) == nil)

        store.consent = .enabled
        #expect(store.consent == .enabled && defaults.object(forKey: key) as? Bool == true)
        store.consent = .disabled
        #expect(store.consent == .disabled && defaults.object(forKey: key) as? Bool == false)
        // Another reader of the same preferences sees the same choice.
        #expect(PetConnectionAutoMaintainStore(defaults: defaults).consent == .disabled)
        store.consent = .undecided
        #expect(store.consent == .undecided && defaults.object(forKey: key) == nil)

        defaults.set("yes", forKey: key)
        #expect(store.consent == .undecided)
    }

    @Test("Claude: only a block that is still in .zshrc is repaired; setup that is off is never turned on")
    func claudeRules() {
        let missingShim = Inspection(isEnabled: false, canEnable: true, canDisable: false, detail: "", canLaunch: true,
                                     needsShimRepair: true)
        let olderBlock = Inspection(isEnabled: true, canEnable: true, canDisable: true, detail: "", canLaunch: true,
                                    needsSetupRefresh: true)
        for selected in [true, false] {
            #expect(Rules.claudeAction(for: missingShim, isSelected: selected) == .repair)
            #expect(Rules.claudeAction(for: olderBlock, isSelected: selected) == .repair)
        }

        // No block and no connection file. Enabling is possible, and must not happen.
        let off = Inspection(isEnabled: false, canEnable: true, canDisable: false, detail: "", canLaunch: true)
        let offWithoutClaude = Inspection(isEnabled: false, canEnable: false, canDisable: false, detail: "",
                                          canLaunch: false, issue: .executableUnavailable)
        let otherShell = Inspection(isEnabled: false, canEnable: false, canDisable: false, detail: "", canLaunch: true,
                                    shellName: "fish", issue: .unsupportedShell)
        let healthy = Inspection(isEnabled: true, canEnable: false, canDisable: true, detail: "", canLaunch: true)
        for quiet in [off, offWithoutClaude, otherShell, healthy] {
            #expect(Rules.claudeAction(for: quiet, isSelected: true) == .nothing)
            #expect(Rules.claudeAction(for: quiet, isSelected: false) == .nothing)
        }

        // Broken, and not something Blabee may write over: say so, to a user who selected Claude.
        let edited = Inspection(isEnabled: false, canEnable: false, canDisable: false, detail: "", canLaunch: true,
                                issue: .manualReview)
        let missingShimWithoutClaude = Inspection(isEnabled: false, canEnable: false, canDisable: false, detail: "",
                                                  canLaunch: false, issue: .executableUnavailable, needsShimRepair: true)
        let savedExecutableGone = Inspection(isEnabled: true, canEnable: false, canDisable: true, detail: "",
                                             canLaunch: true, savedExecutableAvailable: false,
                                             issue: .savedExecutableUnavailable)
        let savedForAnotherShell = Inspection(isEnabled: true, canEnable: false, canDisable: true, detail: "",
                                              canLaunch: true, shellName: "fish", issue: .unsupportedShell)
        let olderBlockNotUpdatable = Inspection(isEnabled: true, canEnable: false, canDisable: true, detail: "",
                                                canLaunch: false, issue: .executableUnavailable, needsSetupRefresh: true)
        for broken in [edited, missingShimWithoutClaude, savedExecutableGone, savedForAnotherShell, olderBlockNotUpdatable] {
            #expect(Rules.claudeAction(for: broken, isSelected: true) == .review)
            #expect(Rules.claudeAction(for: broken, isSelected: false) == .nothing)
        }
    }

    @Test("Claude after a repair: setup that is off by then was turned off in between, and nothing is said")
    func claudeRepairResultRules() {
        let repaired = Inspection(isEnabled: true, canEnable: false, canDisable: true, detail: "", canLaunch: true)
        #expect(Rules.claudeRepairNotice(after: repaired) == .repairedClaude)
        // The block was gone when the repair looked again: neither a failure nor a repair.
        let off = Inspection(isEnabled: false, canEnable: true, canDisable: false, detail: "", canLaunch: true)
        let offWithoutClaude = Inspection(isEnabled: false, canEnable: false, canDisable: false, detail: "",
                                          canLaunch: false, issue: .executableUnavailable)
        #expect(Rules.claudeRepairNotice(after: off) == nil)
        #expect(Rules.claudeRepairNotice(after: offWithoutClaude) == nil)
        // Still broken, or no longer something Blabee may write over.
        let stillMissing = Inspection(isEnabled: false, canEnable: true, canDisable: false, detail: "", canLaunch: true,
                                      needsShimRepair: true)
        let stillOlder = Inspection(isEnabled: true, canEnable: true, canDisable: true, detail: "", canLaunch: true,
                                    needsSetupRefresh: true)
        let edited = Inspection(isEnabled: false, canEnable: false, canDisable: false, detail: "", canLaunch: true,
                                issue: .manualReview)
        for failed in [stillMissing, stillOlder, edited] {
            #expect(Rules.claudeRepairNotice(after: failed) == .repairFailed)
        }
    }

    @Test("Codex scope: only a missing file is reported; an unreadable or emptied one is left alone")
    func codexScopeRules() {
        #expect(Rules.codexScopeDecision(.missing) == .notify(.codexConnectionMissing))
        // The connection screen already says so when it is opened.
        #expect(Rules.codexScopeDecision(.unreadable) == .leaveAlone)
        #expect(Rules.codexScopeDecision(.empty) == .leaveAlone)
        #expect(Rules.codexScopeDecision(.saved) == .comparePluginVersion)
    }

    @Test("Codex Plugin: an update is told from two saved versions, and a missing one means nothing to tell")
    func codexPluginUpdateRules() {
        #expect(Rules.codexPluginUpdateNotice(bundledVersion: "0.1.4", lastSeenInstalledVersion: "0.1.3")
            == .codexPluginUpdateAvailable)
        // Any difference counts: the app's Plugin is the one to install.
        #expect(Rules.codexPluginUpdateNotice(bundledVersion: "0.1.3", lastSeenInstalledVersion: "0.1.4")
            == .codexPluginUpdateAvailable)
        #expect(Rules.codexPluginUpdateNotice(bundledVersion: "0.1.4", lastSeenInstalledVersion: "0.1.4") == nil)
        // Never read by a check the user started, or the app's own Plugin files could not be read.
        #expect(Rules.codexPluginUpdateNotice(bundledVersion: "0.1.4", lastSeenInstalledVersion: nil) == nil)
        #expect(Rules.codexPluginUpdateNotice(bundledVersion: nil, lastSeenInstalledVersion: "0.1.3") == nil)
        #expect(Rules.codexPluginUpdateNotice(bundledVersion: "", lastSeenInstalledVersion: "0.1.3") == nil)
        #expect(Rules.codexPluginUpdateNotice(bundledVersion: "0.1.4", lastSeenInstalledVersion: "") == nil)
    }

    @Test("The installed Plugin version last read is one saved String that follows the state a check found")
    func pluginVersionStore() {
        let key = "com.biadone.blabee.connection.codexPluginVersion.v1"
        #expect(PetCodexPluginVersionStore.defaultsKey == key)
        let defaults = SetupIntegrationDefaults()
        let store = PetCodexPluginVersionStore(defaults: defaults)
        #expect(store.installedVersion == nil && defaults.object(forKey: key) == nil)

        store.record(.installedNeedsHookReview(version: "0.1.4"))
        #expect(store.installedVersion == "0.1.4" && defaults.object(forKey: key) as? String == "0.1.4")
        // The installed one, not the one in the app.
        store.record(.updateAvailable(installedVersion: "0.1.3", bundledVersion: "0.1.4"))
        #expect(store.installedVersion == "0.1.3")
        #expect(PetCodexPluginVersionStore(defaults: defaults).installedVersion == "0.1.3")

        // A state that says nothing about the installed Plugin leaves the value alone.
        let confirmation = CodexPluginSetupLegacyMigrationConfirmation(marketplaceName: "fixture",
            marketplaceRootPath: "/tmp/fixture", pluginSelector: "blabee@fixture", pluginRootPath: "/tmp/fixture/plugin",
            pluginIsInstalled: true, pluginVersion: "0.0.1", filesystemIdentity: .allMissing)
        for silent in [CodexPluginSetupState.unchecked, .unavailable(reason: "fixture"), .conflict(reason: "fixture"),
                       .error(code: "codex_native_not_installed"),
                       .legacyInstallationDetected(marketplaceName: "fixture", confirmation: confirmation)] {
            store.record(silent)
            #expect(store.installedVersion == "0.1.3")
        }

        // Read as not installed: there is nothing left to compare.
        store.record(.notInstalled)
        #expect(store.installedVersion == nil && defaults.object(forKey: key) == nil)
        store.record(.installedNeedsHookReview(version: "0.1.4"))
        store.record(.marketplaceInstalledNeedsPlugin)
        #expect(store.installedVersion == nil && defaults.object(forKey: key) == nil)

        // Anything that is not a saved, non-empty String is no version.
        defaults.set(true, forKey: key)
        #expect(store.installedVersion == nil)
        defaults.set("", forKey: key)
        #expect(store.installedVersion == nil)
    }

    @Test("Each notice says one thing, and only the ones the Connection tab can fix lead there")
    func noticeWording() {
        let expected: [(Notice.Kind, String, Bool)] = [
            (.repairedClaude, "Claude 자동 연결을 복구했어요. 새 터미널부터 적용됩니다.", false),
            (.claudeNeedsReview, "Claude 자동 연결을 확인해 주세요.", true),
            (.codexPluginUpdateAvailable, "Codex Plugin 업데이트가 있어요.", true),
            (.codexConnectionMissing, "Codex 연결이 빠져 있어요.", true),
            // Changed in the Projects tab, so it does not lead to the Connection tab.
            (.movedCodexScopeToAllFolders, "Codex 범위를 모든 폴더로 넓혔어요. 설정의 프로젝트 탭에서 끌 수 있어요.", false),
            (.repairFailed, "Claude 자동 연결을 복구하지 못했어요.", true),
        ]
        for (kind, message, opensSettings) in expected {
            let notice = Notice(kind: kind)
            #expect(notice.message == message)
            #expect(notice.opensConnectionSettings == opensSettings)
            #expect(!notice.isOffer && notice.detail == nil)
        }
        // The state that was found is repeated as it was reported.
        #expect(Notice(kind: .claudeNeedsReview, reason: "터미널 설정을 확인할 수 없습니다.").detail == "터미널 설정을 확인할 수 없습니다.")
        // What Blabee did or offers is not shown as a problem.
        for kind in [Notice.Kind.offerAutoMaintain, .repairedClaude, .movedCodexScopeToAllFolders] {
            #expect(Notice(kind: kind).isInformational)
        }
        for kind in [Notice.Kind.claudeNeedsReview, .codexPluginUpdateAvailable, .codexConnectionMissing, .repairFailed] {
            #expect(!Notice(kind: kind).isInformational)
        }

        let offer = Notice(kind: .offerAutoMaintain)
        #expect(offer.isOffer && !offer.opensConnectionSettings)
        #expect(offer.message == "Blabee가 연결을 자동으로 유지할까요?")
        #expect(offer.detail == PetConnectionAutoMaintainText.offerDetail)
        #expect(PetConnectionAutoMaintainText.turnOn == "자동 유지 켜기")
        #expect(PetConnectionAutoMaintainText.notNow == "지금은 안 함")
        #expect(PetConnectionAutoMaintainText.openConnectionSettings == "연결 설정 열기")
        // Two notices of one kind are still two rows to close.
        #expect(Notice(kind: .repairFailed) != Notice(kind: .repairFailed))
    }

    @Test("The Settings switch is named, explained in one paragraph, and shows undecided as off")
    func settingsSwitch() {
        #expect(PetConnectionAutoMaintainText.title == "연결 자동 유지")
        #expect(PetConnectionAutoMaintainText.explanation
            == "Blabee를 켤 때 이미 설정한 연결이 끊겼으면 스스로 고치고, 못 고치는 것은 알려 드려요. 없던 연결을 새로 만들지는 않아요."
            + " Codex 범위가 홈 폴더뿐이면 다음에 켤 때 모든 폴더로 한 번 넓혀요. 설정의 프로젝트 탭에서 끌 수 있어요.")
        #expect(!PetConnectionAutoMaintainText.explanation.contains("\n"))
        #expect(PetConnectionAutoMaintainSwitch(consent: .enabled, isBusy: false).isOn)
        #expect(!PetConnectionAutoMaintainSwitch(consent: .disabled, isBusy: false).isOn)
        #expect(!PetConnectionAutoMaintainSwitch(consent: .undecided, isBusy: false).isOn)
        #expect(PetConnectionAutoMaintainSwitch(consent: .undecided, isBusy: false).canChange)
        // Turning it on checks at once, so it waits for other connection work.
        #expect(!PetConnectionAutoMaintainSwitch(consent: .disabled, isBusy: true).canChange)
    }

    @Test("Every place that asks for consent says that a home-only Codex scope is widened to all folders once")
    func consentWordingNamesTheScopeMove() {
        let widening = "Codex 범위가 홈 폴더뿐이면 다음에 켤 때 모든 폴더로 한 번 넓혀요. 설정의 프로젝트 탭에서 끌 수 있어요."
        #expect(PetConnectionAutoMaintainText.scopeWidening == widening)
        // The Settings switch, the note under Connect, and the offer to a user who connected earlier.
        #expect(PetConnectionAutoMaintainText.explanation.hasSuffix(" " + widening))
        #expect(PetConnectionAutoMaintainText.connectNote
            == "연결한 뒤에는 Blabee가 연결을 자동으로 유지합니다. 설정에서 끌 수 있어요. " + widening)
        #expect(PetConnectionAutoMaintainText.offerDetail
            == "Blabee를 켤 때 끊긴 연결을 스스로 고치고, 못 고치는 것은 알려 드려요. " + widening)
        #expect(Notice(kind: .offerAutoMaintain).detail?.contains(widening) == true)
        // The Pet shows the offer in three lines, so it is the shorter of the two.
        #expect(PetConnectionAutoMaintainText.offerDetail.count < PetConnectionAutoMaintainText.explanation.count)
        #expect(!PetConnectionAutoMaintainText.offerDetail.contains("\n"))
        // First run asks on the step before the setup step, and there it
        // also names what connecting installs and edits. That connection
        // saves all folders at once, so the scope is told in its own words:
        // "the next start" would be the wrong time.
        #expect(PetConnectionAutoMaintainText.firstRunChoiceTitle == "Codex·Claude 자동 연결")
        #expect(PetConnectionAutoMaintainText.firstRunChoiceCaption == "도구 연결")
        #expect(PetConnectionAutoMaintainText.firstRunChoiceDetail
            == "다음 단계에서 설치된 Codex와 Claude를 바로 연결하고, 그 뒤로는 Blabee를 켤 때 끊긴 연결을 스스로 고치고 못 고치는 것은 알려 드려요. "
            + "Codex에는 Blabee Plugin을 설치하고, Claude용으로 ~/.zshrc에 연결 블록을 추가합니다. "
            + "Codex 카드는 모든 폴더에서 받아요. 직접 고른 폴더 목록은 그대로 두고, 설정의 프로젝트 탭에서 바꿀 수 있어요. "
            + "끄면 다음 단계에서 직접 연결하면 돼요.")
        #expect(!PetConnectionAutoMaintainText.firstRunChoiceDetail.contains("다음에 켤 때"))
    }

    @Test("English wording is complete and names the scope move too", .petLanguage(.english))
    func englishWording() {
        let widening = "If the Codex scope is only your home folder, the next start widens it to all folders once. "
            + "You can turn that off in Settings → Projects."
        #expect(PetConnectionAutoMaintainText.title == "Keep Connections Working")
        #expect(PetConnectionAutoMaintainText.scopeWidening == widening)
        #expect(PetConnectionAutoMaintainText.explanation
            == "When Blabee starts, it repairs connections you already set up and tells you about what it cannot fix. "
            + "It never sets up a new connection. " + widening)
        #expect(PetConnectionAutoMaintainText.connectNote
            == "After you connect, Blabee keeps the connection working automatically. You can turn this off in Settings. "
            + widening)
        #expect(PetConnectionAutoMaintainText.offerDetail
            == "When Blabee starts, it repairs connections you already set up. " + widening)
        #expect(Notice(kind: .offerAutoMaintain).detail == PetConnectionAutoMaintainText.offerDetail)
        #expect(PetConnectionAutoMaintainText.offerDetail.count < PetConnectionAutoMaintainText.explanation.count)
        #expect(PetConnectionAutoMaintainText.firstRunChoiceTitle == "Connect Codex and Claude Automatically")
        #expect(PetConnectionAutoMaintainText.firstRunChoiceCaption == "Tool connection")
        #expect(PetConnectionAutoMaintainText.firstRunChoiceDetail
            == "Connects your installed Codex and Claude in the next step. After that, when Blabee starts it repairs a broken connection and tells you about what it cannot fix. "
            + "It installs the Blabee Plugin in Codex and adds a connection block to ~/.zshrc for Claude. "
            + "Codex cards come from all folders; a folder list you chose is kept, and you can change this in Settings → Projects. "
            + "Turn this off to connect by hand in the next step.")
        #expect(Notice(kind: .offerAutoMaintain).message == "Let Blabee keep your connections working?")
        #expect(Notice(kind: .codexPluginUpdateAvailable).message == "A Codex Plugin update is available.")
        #expect(Notice(kind: .movedCodexScopeToAllFolders).message
            == "The Codex scope was widened to all folders. You can turn that off in Settings → Projects.")
        #expect(Notice(kind: .repairedClaude).message == "Claude auto-connect was repaired. It applies from a new terminal.")
    }
}
