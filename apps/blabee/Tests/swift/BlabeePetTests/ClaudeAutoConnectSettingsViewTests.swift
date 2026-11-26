import Foundation
import Testing
@testable import BlabeeCoordinator

/// The Claude detail pane decides its two buttons from inspected state only.
/// These checks never render the view, read a shell file or open a panel.
@Suite("Claude detail offers terminal auto-connect first and a window from the app second", .petLanguage(.korean))
@MainActor
struct ClaudeAutoConnectSettingsViewTests {
    private typealias Inspection = ClaudeAutoConnectSetup.Inspection
    private typealias Presentation = ClaudeAutoConnectSettingsPresentation

    private let off = Inspection(isEnabled: false, canEnable: true, canDisable: false, detail: "off", canLaunch: true)
    private let saved = Inspection(isEnabled: true, canEnable: false, canDisable: true, detail: "saved", canLaunch: true)

    private func presentation(
        _ inspection: Inspection?, setup: PetConnectionSetupStatus = .available, setupDetail: String = "shared card detail",
        supportsSetup: Bool = true, isBusy: Bool = false, canStartWindow: Bool = true, hasTerminal: Bool = true
    ) -> Presentation {
        Presentation(inspection: inspection, setup: .init(status: setup, detail: setupDetail),
                     supportsSetup: supportsSetup, isBusy: isBusy, canStartWindow: canStartWindow, hasTerminal: hasTerminal)
    }

    @Test("The main button turns on terminal auto-connect; only the window button talks about a folder")
    func buttonCopy() {
        #expect(Presentation.enableTitle == "터미널 자동 연결 켜기")
        #expect(Presentation.openWindowTitle == "앱에서 새 Claude 창 열기")
        #expect(!Presentation.enableDetail.contains("작업 폴더"))
        #expect(Presentation.enableDetail.contains("폴더를 고르지 않아도"))
        let window = presentation(off)
        #expect(!window.windowIsOnlyOption)
        #expect(window.openWindowDetail == "작업 폴더를 선택하면 그 폴더에서 연결된 새 Claude 창을 엽니다.")
    }

    @Test("Setup that is off can be turned on, and saved setup is done by the shared card's rule")
    func offThenSaved() {
        let before = presentation(off)
        #expect(before.canEnable && !before.isReady && before.canOpenWindow)
        #expect(before.status == "터미널 자동 연결: 꺼짐" && before.detail == nil)

        let done = presentation(saved, setup: .configured)
        #expect(done.isReady && !done.canEnable && done.canOpenWindow && !done.windowIsOnlyOption)
        #expect(done.status == "터미널 자동 연결: 켜짐")
        #expect(done.detail == "새 터미널에서 claude를 실행하세요.")

        // Saved, but the shared card has not confirmed it (for example the
        // service answers while the Claude directory does not): not done.
        let unconfirmed = presentation(saved, setup: .needsAction, setupDetail: "Claude 연결 상태를 아직 확인하지 못했습니다.")
        #expect(!unconfirmed.isReady && !unconfirmed.canEnable)
        #expect(unconfirmed.status == "터미널 자동 연결: 확인 필요")
        #expect(unconfirmed.detail == "Claude 연결 상태를 아직 확인하지 못했습니다.")
    }

    @Test("A missing connection file is offered as a repair instead of looking like setup that is off")
    func missingShim() {
        let broken = Inspection(isEnabled: false, canEnable: true, canDisable: false, detail: "연결 파일이 없습니다.",
                                canLaunch: true, needsShimRepair: true)
        let shown = presentation(broken)
        #expect(shown.canEnable && !shown.isReady && !shown.windowIsOnlyOption)
        #expect(shown.status == "터미널 자동 연결: 복구 필요")
        // The shell setup's own explanation of the missing file is shown.
        #expect(shown.detail == "연결 파일이 없습니다.")
        // The same files where nothing can be enabled: the reason is shown, not a repair.
        let unrepairable = Inspection(isEnabled: false, canEnable: false, canDisable: false, detail: "Claude를 찾을 수 없습니다.",
                                      canLaunch: false, issue: .executableUnavailable, needsShimRepair: true)
        let blocked = presentation(unrepairable)
        #expect(!blocked.canEnable && !blocked.windowIsOnlyOption)
        #expect(blocked.status == "터미널 자동 연결: 확인 필요" && blocked.detail == "Claude를 찾을 수 없습니다.")
    }

    @Test("An older saved block can be updated with the main button")
    func olderBlock() {
        let older = Inspection(isEnabled: true, canEnable: true, canDisable: true, detail: "업데이트해 주세요.",
                               canLaunch: true, needsSetupRefresh: true)
        let shown = presentation(older)
        #expect(shown.canEnable && !shown.isReady && !shown.windowIsOnlyOption)
        #expect(shown.status == "터미널 자동 연결: 업데이트 필요" && shown.detail == "업데이트해 주세요.")
    }

    @Test("Where zsh setup cannot be used the main button is off and the window button is offered with the reason",
          arguments: ["unsupported-shell", "manual-review", "saved-for-another-shell"])
    func windowIsTheOnlyWay(_ variation: String) {
        let inspection: Inspection
        let status: String
        switch variation {
        case "unsupported-shell":
            inspection = .init(isEnabled: false, canEnable: false, canDisable: false,
                               detail: "현재 fish 환경에는 터미널 자동 연결 설정을 적용하지 않습니다.",
                               canLaunch: true, shellName: "fish", issue: .unsupportedShell)
            status = "터미널 자동 연결: 사용할 수 없음"
        case "manual-review":
            inspection = .init(isEnabled: false, canEnable: false, canDisable: false,
                               detail: "터미널 설정을 안전하게 확인할 수 없습니다.", canLaunch: true, issue: .manualReview)
            status = "터미널 자동 연결: 확인 필요"
        default:
            inspection = .init(isEnabled: true, canEnable: false, canDisable: true,
                               detail: "저장된 설정은 zsh용입니다.", canLaunch: true,
                               shellName: "bash", issue: .unsupportedShell)
            status = "터미널 자동 연결: 확인 필요"
        }
        let shown = presentation(inspection)
        #expect(!shown.canEnable && !shown.isReady)
        #expect(shown.canOpenWindow && shown.windowIsOnlyOption)
        #expect(shown.status == status && shown.detail == inspection.detail)
        #expect(shown.openWindowDetail.contains("이 환경에서는 터미널 자동 연결을 쓸 수 없습니다"))
        #expect(shown.openWindowDetail.contains("작업 폴더를 선택하면"))
        // No terminal app, or a window request already waiting, still blocks the window button.
        #expect(!presentation(inspection, hasTerminal: false).canOpenWindow)
        #expect(!presentation(inspection, canStartWindow: false).canOpenWindow)
    }

    @Test("Nothing is offered before the first inspection, while other setup work runs, or outside the installed app")
    func unavailableStates() {
        let unchecked = presentation(nil)
        #expect(!unchecked.canEnable && !unchecked.isReady && !unchecked.windowIsOnlyOption)
        #expect(unchecked.status == "터미널 자동 연결: 확인 중" && unchecked.detail == nil)
        #expect(!presentation(off, isBusy: true).canEnable)
        let unsupported = presentation(off, setup: .needsAction, setupDetail: "응용 프로그램 폴더에 설치된 Blabee에서 준비해 주세요.",
                                       supportsSetup: false)
        #expect(!unsupported.canEnable && !unsupported.canOpenWindow)
        #expect(unsupported.detail == "응용 프로그램 폴더에 설치된 Blabee에서 준비해 주세요.")
    }

    @Test("English copy names the same two buttons", .petLanguage(.english))
    func englishCopy() {
        #expect(Presentation.enableTitle == "Turn On Terminal Auto-Connect")
        #expect(Presentation.openWindowTitle == "Open a New Claude Window from the App")
        #expect(presentation(off).status == "Terminal auto-connect: off")
        let done = presentation(saved, setup: .configured)
        #expect(done.status == "Terminal auto-connect: on" && done.detail == "Run claude in a new terminal.")
    }
}
