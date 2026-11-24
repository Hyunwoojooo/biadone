import AppKit
import SwiftUI
import Testing
@testable import BlabeeCoordinator

@Suite("Persistent app update window", .petLanguage(.korean)) @MainActor
struct PetAppUpdateWindowTests {
    @Test("opening and reopening share preparation and never confirm session closure")
    func preparationIsSingleFlightAndRequiresConfirmation() async throws {
        let f = try UpdateWindowFixture()
        f.window.prepareIfNeeded(f.release)
        f.window.prepareIfNeeded(f.release)
        try await waitUntil { f.controller.phase == .review }
        let review = try #require(f.controller.preparedReview)
        f.window.prepareIfNeeded(nil)
        f.window.prepareIfNeeded(f.release)
        await Task.yield()

        #expect(await f.download.preparations == 1)
        #expect(f.controller.preparedReview?.release == review.release)
        #expect(f.controller.preparedReview?.currentVersion == review.currentVersion)
        #expect(f.helperCalls == 0 && f.terminationCalls == 0)
        #expect(f.window.window == nil)
        f.window.close()
    }

    @Test("focus changes and minimization preserve verified download and user confirmation")
    func focusAndMinimizationDoNotCancelOrInstall() async throws {
        let f = try UpdateWindowFixture()
        await f.controller.prepare(f.release)
        let review = try #require(f.controller.preparedReview)
        let delegate: any NSWindowDelegate = f.window
        delegate.windowDidResignKey?(.init(name: NSWindow.didResignKeyNotification))
        delegate.windowDidMiniaturize?(.init(name: NSWindow.didMiniaturizeNotification))
        delegate.windowDidDeminiaturize?(.init(name: NSWindow.didDeminiaturizeNotification))
        delegate.windowDidBecomeKey?(.init(name: NSWindow.didBecomeKeyNotification))
        await Task.yield()

        #expect(f.controller.phase == .review)
        #expect(f.controller.preparedReview?.release == review.release)
        #expect(f.controller.preparedReview?.currentVersion == review.currentVersion)
        #expect(await f.download.cleanups == 0)
        #expect(f.helperCalls == 0 && f.terminationCalls == 0)
        #expect(f.window.window == nil)
        f.window.close()
    }

    @Test("closing before preparation starts cancels synchronously")
    func closeBeforeFirstTaskTurn() async throws {
        let f = try UpdateWindowFixture()
        f.window.prepareIfNeeded(f.release)
        f.window.close()
        #expect(f.controller.phase == .idle && f.controller.canPrepare)
        for _ in 0..<5 { await Task.yield() }
        #expect(await f.download.preparations == 0)
        #expect(f.helperCalls == 0 && f.terminationCalls == 0)
    }

    @Test("explicit close invalidates the review before any cleanup await", arguments: [false, true])
    func explicitCloseIsSynchronous(delegateNotification: Bool) async throws {
        let f = try UpdateWindowFixture()
        await f.controller.prepare(f.release)
        if delegateNotification {
            f.window.windowWillClose(.init(name: NSWindow.willCloseNotification))
        } else {
            f.window.close()
        }
        #expect(f.controller.phase == .idle)
        #expect(f.controller.preparedReview == nil)
        f.controller.confirmClosedSessionsAndInstall()
        await Task.yield()
        #expect(f.helperCalls == 0 && f.terminationCalls == 0)
        #expect(f.window.window == nil)
    }

    @Test("closing while checking session exit ignores a late successful response")
    func closeDuringSessionWait() async throws {
        var response: CheckedContinuation<Void, Never>?
        let f = try UpdateWindowFixture(waiter: .init(requireReady: { _ in
            await withCheckedContinuation { response = $0 }
        }))
        await f.controller.prepare(f.release)
        f.controller.confirmClosedSessionsAndInstall()
        try await waitUntil { response != nil }
        #expect(f.controller.phase == .waitingForSessionExit)
        f.window.close()
        #expect(f.controller.phase == .idle && f.controller.preparedReview == nil)
        response?.resume()
        for _ in 0..<5 { await Task.yield() }
        #expect(f.helperCalls == 0 && f.terminationCalls == 0)
        #expect(f.controller.phase == .idle)
    }

    @Test("recovery preparation is single flight and never installs or restarts")
    func recoveryPreparationRequiresRestart() async throws {
        var response: CheckedContinuation<ClaudeRuntimePayloadUse.RecoveryPreparation, Never>?
        let f = try UpdateWindowFixture(prepareRecovery: {
            await withCheckedContinuation { response = $0 }
        })
        await f.controller.prepare(f.release)
        let review = try #require(f.controller.preparedReview)
        f.controller.prepareConnectionRecoveryAfterRestart()
        f.controller.prepareConnectionRecoveryAfterRestart()
        f.controller.confirmClosedSessionsAndInstall()
        try await waitUntil { response != nil }
        #expect(f.recoveryCalls == 1)
        #expect(f.controller.phase == .preparingConnectionRecovery)
        #expect(!f.controller.canBeginInstallation && f.controller.canCancel)
        #expect(f.controller.preparedReview?.release == review.release)
        #expect(await f.download.cleanups == 0)

        response?.resume(returning: .restartRequired(outstandingUseCount: 1))
        try await waitUntil { f.controller.phase == .connectionRestartRequired }
        f.controller.loadLastResult()
        f.controller.confirmClosedSessionsAndInstall()
        f.controller.prepareConnectionRecoveryAfterRestart()
        await Task.yield()
        #expect(f.controller.phase == .connectionRestartRequired)
        #expect(f.controller.detail == PetAppUpdatePresentation.connectionRecoveryRestartInstructions)
        #expect(!f.controller.canBeginInstallation && !f.controller.canPrepareConnectionRecovery)
        #expect(f.recoveryCalls == 1 && f.helperCalls == 0 && f.terminationCalls == 0)
        f.window.close()
    }

    @Test("An abandoned update record is closed from the installed app, or by the person, and updates work again",
          arguments: ["previous-installed", "candidate-installed", "unprovable"])
    func abandonedRecordResolution(_ case_: String) throws {
        // The fixture's candidate build is "b". "a" is the previous build;
        // "d" is some other build that proves nothing.
        let installed = "sha256:" + String(repeating: case_ == "previous-installed" ? "a"
            : case_ == "candidate-installed" ? "b" : "d", count: 64)
        let f = try UpdateWindowFixture(installedIdentity: installed)
        defer { try? FileManager.default.removeItem(at: f.rootURL) }
        let jobID = UUID().uuidString.lowercased()
        let journal = AppUpdateJournal(schema: 3, jobID: jobID, nonce: UUID().uuidString.lowercased(),
            parentPID: 1, parentStartTime: 1, createdAt: .now,
            previousIdentity: "sha256:" + String(repeating: "a", count: 64),
            candidateIdentity: f.prepared.runtimeIdentity,
            download: try .init(f.prepared),
            helperApplicationURL: f.rootURL.appendingPathComponent("helper-runtime-\(jobID)/Blabee.app"),
            phase: .installing, sessions: [], detail: "Interrupted", updatedAt: .now)
        try f.store.save(journal)
        f.controller.loadLastResult()
        switch case_ {
        case "previous-installed":
            #expect(f.controller.phase == .failed)
            #expect(try f.store.latest()?.phase == .failed)
        case "candidate-installed":
            #expect(f.controller.phase == .succeeded)
            #expect(try f.store.latest()?.phase == .succeeded)
        default:
            #expect(f.controller.phase == .recoveryRequired)
            #expect(!f.controller.canPrepare)
            f.controller.acknowledgeUnresolvedUpdate()
            #expect(f.controller.phase == .failed)
            #expect(try f.store.latest()?.phase == .failed)
        }
        #expect(f.controller.canPrepare)
        f.window.close()
    }

    @Test("recovery pauses session waiting and only explicit confirmation can resume installation")
    func recoveryFencesWaitingResponseAndKeepsDownload() async throws {
        var waitingResponse: CheckedContinuation<Void, Never>?
        var readinessCalls = 0
        let f = try UpdateWindowFixture(waiter: .init(requireReady: { _ in
            readinessCalls += 1
            if readinessCalls == 1 {
                await withCheckedContinuation { waitingResponse = $0 }
            }
        }))
        await f.controller.prepare(f.release)
        f.controller.confirmClosedSessionsAndInstall()
        try await waitUntil { waitingResponse != nil }
        f.controller.prepareConnectionRecoveryAfterRestart()
        try await waitUntil { f.controller.phase == .review }
        waitingResponse?.resume()
        for _ in 0..<5 { await Task.yield() }
        #expect(f.controller.phase == .review)
        #expect(f.controller.detail == PetAppUpdatePresentation.connectionRecoveryClear)
        #expect(f.helperCalls == 0 && f.terminationCalls == 0)
        #expect(await f.download.preparations == 1)
        #expect(await f.download.cleanups == 0)
        f.controller.confirmClosedSessionsAndInstall()
        try await waitUntil { f.terminationCalls == 1 }
        #expect(readinessCalls == 2 && f.helperCalls == 1)
    }

    @Test("closing before recovery starts prevents its persistent preparation")
    func closeBeforeRecoveryTaskStarts() async throws {
        let f = try UpdateWindowFixture()
        await f.controller.prepare(f.release)
        f.controller.prepareConnectionRecoveryAfterRestart()
        f.window.close()
        for _ in 0..<5 { await Task.yield() }
        #expect(f.recoveryCalls == 0)
        #expect(f.controller.phase == .idle && f.controller.preparedReview == nil)
        #expect(f.helperCalls == 0 && f.terminationCalls == 0)
    }

    @Test("cancelled recovery replies cannot overwrite a new review", arguments: [false, true])
    func cancelledRecoveryCannotOverwriteNewReview(fails: Bool) async throws {
        var response: CheckedContinuation<ClaudeRuntimePayloadUse.RecoveryPreparation, any Error>?
        let f = try UpdateWindowFixture(prepareRecovery: {
            try await withCheckedThrowingContinuation { response = $0 }
        })
        await f.controller.prepare(f.release)
        f.controller.prepareConnectionRecoveryAfterRestart()
        try await waitUntil { response != nil }
        f.window.close()
        await f.controller.prepare(f.release)
        let detail = f.controller.detail
        if fails { response?.resume(throwing: AppUpdateAdmissionError.unavailable) }
        else { response?.resume(returning: .restartRequired(outstandingUseCount: 1)) }
        for _ in 0..<10 { await Task.yield() }
        #expect(f.controller.phase == .review && f.controller.detail == detail)
        #expect(f.recoveryCalls == 1 && f.helperCalls == 0 && f.terminationCalls == 0)
        await f.controller.cancel()
    }

    @Test("failed recovery preparation permits an explicit retry without installation")
    func recoveryFailureCanRetry() async throws {
        var attempts = 0
        let f = try UpdateWindowFixture(prepareRecovery: {
            attempts += 1
            if attempts == 1 { throw AppUpdateAdmissionError.unavailable }
            return .clear
        })
        await f.controller.prepare(f.release)
        f.controller.prepareConnectionRecoveryAfterRestart()
        try await waitUntil { f.controller.phase == .deferred }
        #expect(f.controller.canPrepareConnectionRecovery)
        f.controller.prepareConnectionRecoveryAfterRestart()
        try await waitUntil { f.controller.phase == .review }
        #expect(attempts == 2 && f.controller.canBeginInstallation)
        #expect(f.helperCalls == 0 && f.terminationCalls == 0)
        f.window.close()
    }

    @Test("close requests cannot interrupt helper handoff or the verified update")
    func helperHandoffPreventsClose() async throws {
        var helperResponse: CheckedContinuation<Void, Never>?
        let f = try UpdateWindowFixture(holdHelper: {
            await withCheckedContinuation { helperResponse = $0 }
        })
        await f.controller.prepare(f.release)
        f.controller.confirmClosedSessionsAndInstall()
        try await waitUntil { helperResponse != nil }
        #expect(f.controller.phase == .startingHelper)
        f.controller.prepareConnectionRecoveryAfterRestart()
        #expect(f.recoveryCalls == 0)
        #expect(!f.window.requestClose())
        f.window.close()
        f.window.windowWillClose(.init(name: NSWindow.willCloseNotification))
        #expect(f.controller.phase == .startingHelper)
        #expect(f.controller.preparedReview != nil)

        helperResponse?.resume()
        try await waitUntil { f.terminationCalls == 1 }
        #expect(f.controller.phase == .updating)
        #expect(!f.window.requestClose())
        #expect(f.helperCalls == 1 && f.terminationCalls == 1)
        #expect(await f.download.cleanups == 0)
        #expect(f.window.window == nil)
    }

    @Test("closing a result preserves recovery restrictions and completed status",
          arguments: [AppUpdateJournal.Phase.recoveryRequired, .succeeded, .partialRestore])
    func closingResultKeepsStatus(_ phase: AppUpdateJournal.Phase) throws {
        let f = try UpdateWindowFixture()
        defer { try? FileManager.default.removeItem(at: f.rootURL) }
        let jobID = UUID().uuidString.lowercased()
        // Neither the previous nor the candidate build is installed here, so
        // the record cannot be closed automatically.
        let journal = AppUpdateJournal(schema: 3, jobID: jobID, nonce: UUID().uuidString.lowercased(),
            parentPID: 1, parentStartTime: 1, createdAt: .now,
            previousIdentity: "sha256:" + String(repeating: "c", count: 64),
            candidateIdentity: f.prepared.runtimeIdentity, download: try .init(f.prepared),
            helperApplicationURL: f.rootURL.appendingPathComponent("helper-runtime-\(jobID)/Blabee.app"),
            phase: phase, sessions: [], detail: "Saved result", updatedAt: .now)
        try f.store.save(journal)
        f.controller.loadLastResult()
        let displayedPhase = f.controller.phase
        #expect(f.controller.preparedReview == nil)
        if phase == .recoveryRequired {
            #expect(displayedPhase == .recoveryRequired)
            #expect(!f.controller.canPrepare)
        }

        f.window.close()
        #expect(f.controller.phase == displayedPhase)
        #expect(f.controller.detail == "Saved result")
        #expect(f.controller.lastResult == journal)
        if phase == .recoveryRequired { #expect(!f.controller.canPrepare) }
        #expect(f.helperCalls == 0 && f.terminationCalls == 0)
    }

    @Test("session instructions wrap in both languages without claiming sessions were detected")
    func instructionsRenderAndWrap() throws {
        let full = AppUpdateOpenSessionSummary(claudeConnectionCount: 13, mayNeedReopenForCodex: true)
        for language in PetUILanguage.allCases {
            try PetL10n.$languageOverride.withValue(language) {
                let notes = PetAppUpdatePresentation.openSessionNotes(full)
                let wide = NSHostingView(rootView: PetAppUpdateSessionInstructionsView(notes: notes).frame(width: 480))
                let narrow = NSHostingView(rootView: PetAppUpdateSessionInstructionsView(notes: notes).frame(width: 280))
                #expect(abs(narrow.fittingSize.width - 280) < 0.01)
                #expect(narrow.fittingSize.height > wide.fittingSize.height + 20)
                #expect(notes.count == 3)
                #expect(PetAppUpdatePresentation.confirmationTitle == (language == .english ? "Update" : "업데이트"))
                // Nothing is counted until the inspection answers, and a zero
                // count is never shown as a detected number of sessions.
                let empty = AppUpdateOpenSessionSummary(claudeConnectionCount: 0, mayNeedReopenForCodex: false)
                let wording = (PetAppUpdatePresentation.openSessionNotes(nil)
                    + PetAppUpdatePresentation.openSessionNotes(empty)).joined(separator: " ")
                    + PetAppUpdatePresentation.restartExplanation
                #expect(!wording.contains("0 sessions") && !wording.contains("0개") && !wording.contains("0 Claude"))

                narrow.frame = NSRect(origin: .zero, size: narrow.fittingSize)
                narrow.layoutSubtreeIfNeeded()
                let bitmap = try #require(narrow.bitmapImageRepForCachingDisplay(in: narrow.bounds))
                narrow.cacheDisplay(in: narrow.bounds, to: bitmap)
                #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
            }
        }
    }

    @Test("recovery instructions render in both languages and describe the persistent restart step")
    func recoveryInstructionsRenderAndWrap() throws {
        for language in PetUILanguage.allCases {
            try PetL10n.$languageOverride.withValue(language) {
                let wide = NSHostingView(rootView: PetAppUpdateConnectionRecoveryInstructionsView(
                    canPrepare: true, prepare: {}).frame(width: 480))
                let narrow = NSHostingView(rootView: PetAppUpdateConnectionRecoveryInstructionsView(
                    canPrepare: true, prepare: {}).frame(width: 280))
                #expect(abs(narrow.fittingSize.width - 280) < 0.01)
                #expect(narrow.fittingSize.height > wide.fittingSize.height + 20)
                let message = PetAppUpdatePresentation.connectionRecoveryRestartInstructions
                #expect(message.contains(language == .english ? "restart your Mac" : "Mac을 재시동"))
                #expect(message.contains(language == .english ? "does not undo" : "취소되지 않습니다"))
                narrow.frame = NSRect(origin: .zero, size: narrow.fittingSize)
                narrow.layoutSubtreeIfNeeded()
                let bitmap = try #require(narrow.bitmapImageRepForCachingDisplay(in: narrow.bounds))
                narrow.cacheDisplay(in: narrow.bounds, to: bitmap)
                #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
            }
        }
    }

    @Test("independent update window keeps controls reachable at its compact size")
    func confirmationWindowLayout() async throws {
        for language in PetUILanguage.allCases {
            try await PetL10n.$languageOverride.withValue(language) {
                let f = try UpdateWindowFixture()
                await f.controller.prepare(f.release)
                defer { f.window.close() }
                for dark in [false, true] {
                    let view = PetAppUpdateWindowView(controller: f.controller, onClose: {})
                        .frame(width: 460, height: 480)
                        .background(Color(nsColor: .windowBackgroundColor))
                        .environment(\.colorScheme, dark ? .dark : .light)
                    let host = NSHostingView(rootView: view)
                    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 460, height: 480),
                        styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.appearance = host.appearance
                    window.contentView = host
                    // No ordering, activation, real update window, or live app.
                    defer { window.contentView = nil; window.close() }
                    #expect(abs(host.fittingSize.width - 460) < 0.01)
                    #expect(abs(host.fittingSize.height - 480) < 0.01)
                    host.frame = NSRect(origin: .zero, size: host.fittingSize)
                    for _ in 0..<5 {
                        host.layoutSubtreeIfNeeded()
                        window.displayIfNeeded()
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.effectiveAppearance.performAsCurrentDrawingAppearance {
                        host.cacheDisplay(in: host.bounds, to: bitmap)
                    }
                    #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
                    if let directory = ProcessInfo.processInfo.environment["BLABEE_APP_UPDATE_RENDER_DIRECTORY"] {
                        let data = try #require(bitmap.representation(using: .png, properties: [:]))
                        try data.write(to: URL(fileURLWithPath: directory, isDirectory: true)
                            .appendingPathComponent("app-update-window-\(language.rawValue)-\(dark ? "dark" : "light").png"))
                    }
                }
            }
        }
    }

    @Test("The update button starts an installation that keeps sessions open")
    func updateButtonKeepsSessionsOpen() async throws {
        var response: CheckedContinuation<Void, Never>?
        var closureChecks = 0
        let f = try UpdateWindowFixture(
            waiter: .init(requireReady: { _ in closureChecks += 1 }),
            openWaiter: .init(requireReady: { _ in await withCheckedContinuation { response = $0 } }),
            helperPolicy: .keepSessionsOpen)
        let view = PetAppUpdateWindowView(controller: f.controller, onClose: {})
        #expect(PetAppUpdateWindowView.startUpdateIdentifier == "start-update-keeping-sessions-open")
        // Nothing has been downloaded or reviewed yet, so the button cannot start anything.
        view.startUpdate()
        await f.controller.prepare(f.release)
        #expect(f.controller.phase == .review && f.helperCalls == 0)

        view.startUpdate()
        try await waitUntil { response != nil }
        #expect(f.controller.phase == .waitingForSafePoint)
        #expect(PetAppUpdatePresentation.title(for: f.controller.phase) == "Blabee 재시작 전 확인 중")
        #expect(f.helperCalls == 0 && f.terminationCalls == 0)
        response?.resume()
        try await waitUntil { f.terminationCalls == 1 }
        #expect(f.helperPolicies == [.keepSessionsOpen])
        #expect(closureChecks == 0)
        #expect(f.controller.phase == .updating)
    }

    @Test("closing while the update waits with sessions open ignores a late successful response")
    func closeDuringOpenSessionWait() async throws {
        var response: CheckedContinuation<Void, Never>?
        let f = try UpdateWindowFixture(openWaiter: .init(requireReady: { _ in
            await withCheckedContinuation { response = $0 }
        }), helperPolicy: .keepSessionsOpen)
        await f.controller.prepare(f.release)
        PetAppUpdateWindowView(controller: f.controller, onClose: {}).startUpdate()
        try await waitUntil { response != nil }
        #expect(f.controller.phase == .waitingForSafePoint)
        f.window.close()
        #expect(f.controller.phase == .idle && f.controller.preparedReview == nil)
        response?.resume()
        for _ in 0..<5 { await Task.yield() }
        #expect(f.helperCalls == 0 && f.terminationCalls == 0)
        #expect(f.controller.phase == .idle)
    }

    @Test("The update window does not offer connection recovery while sessions stay open")
    func windowDoesNotOfferConnectionRecovery() async throws {
        var response: CheckedContinuation<Void, any Error>?
        let f = try UpdateWindowFixture(
            openWaiter: .init(requireReady: { _ in
                try await withCheckedThrowingContinuation { response = $0 }
            }),
            helperPolicy: .keepSessionsOpen,
            // What the recovery would answer with Claude windows open: the
            // restart advice that is false for an update keeping them open.
            prepareRecovery: { .restartRequired(outstandingUseCount: 13) })
        defer { f.window.close() }
        let view = PetAppUpdateWindowView(controller: f.controller, onClose: {})
        #expect(PetAppUpdateWindowView.connectionPolicy == .keepSessionsOpen)
        #expect(!PetAppUpdatePresentation.offersConnectionRecovery(policy: .keepSessionsOpen))
        // The retained flow keeps its condition for the policies that wait on Claude records.
        #expect(PetAppUpdatePresentation.offersConnectionRecovery(policy: .userConfirmedSessionClosure))
        #expect(PetAppUpdatePresentation.offersConnectionRecovery(policy: .preserve))

        // Review: the Update button is live and the disclosure is absent.
        await f.controller.prepare(f.release)
        #expect(f.controller.phase == .review && f.controller.canBeginInstallation)
        #expect(!view.offersConnectionRecovery)

        // While the update waits on an unfinished request.
        view.startUpdate()
        try await waitUntil { response != nil }
        #expect(f.controller.phase == .waitingForSafePoint)
        #expect(!view.offersConnectionRecovery)

        // The wait ended without a helper: Update is offered again, recovery still is not.
        response?.resume(throwing: AppUpdateTransitionError.unverified)
        try await waitUntil { f.controller.phase == .deferred }
        #expect(f.controller.canBeginInstallation && !view.offersConnectionRecovery)

        // Nothing here started the recovery, and the verified download is intact.
        #expect(f.recoveryCalls == 0 && f.helperCalls == 0 && f.terminationCalls == 0)
        #expect(f.controller.preparedReview != nil)
        #expect(await f.download.cleanups == 0)
    }

    @Test("Open-session notes list Claude windows and the Codex caveat only when present")
    func openSessionNotesFollowTheSummary() {
        func notes(_ claude: Int, _ codex: Bool) -> [String] {
            PetAppUpdatePresentation.openSessionNotes(
                .init(claudeConnectionCount: claude, mayNeedReopenForCodex: codex))
        }
        let base = "열려 있는 세션은 닫지 않아도 됩니다."
        let claude = "Claude 창 13개: 대화는 그대로 이어집니다. Blabee 카드는 그 창을 다시 열면 돌아옵니다. "
            + "지금 떠 있는 Claude 카드와 아직 전달되지 않은 선택은 사라집니다."
        let codex = "두 버전보다 오래된 Blabee로 연 Codex 창이 있다면 그 창도 다시 열어야 카드가 뜹니다."
        // Before the inspection answers, and when it fails, only the base line.
        #expect(PetAppUpdatePresentation.openSessionNotes(nil) == [base])
        #expect(notes(0, false) == [base])
        #expect(notes(13, false) == [base, claude])
        #expect(notes(0, true) == [base, codex])
        #expect(notes(13, true) == [base, claude, codex])
        #expect(notes(1, false).last?.hasPrefix("Claude 창 1개: ") == true)
        // The runtime inventory cannot count Codex windows, so that line never has a number.
        let codexLineHasNumber = codex.contains { $0.isNumber }
        #expect(!codexLineHasNumber)

        PetL10n.$languageOverride.withValue(.english) {
            let english = notes(13, true)
            #expect(english.count == 3)
            #expect(english[0] == "You do not need to close open sessions.")
            #expect(english[1].hasPrefix("13 Claude window(s): "))
            let englishCodexLineHasNumber = english[2].contains { $0.isNumber }
            #expect(english[2].contains("Codex") && !englishCodexLineHasNumber)
            #expect(PetAppUpdatePresentation.openSessionNotes(nil) == [english[0]])
        }
    }

    @Test("The review step no longer lists session-closure steps")
    func reviewShowsOpenSessionNotesInsteadOfClosureSteps() async throws {
        let summary = AppUpdateOpenSessionSummary(claudeConnectionCount: 13, mayNeedReopenForCodex: true)
        let inspection = UpdateWindowInspectionProbe(result: summary)
        let f = try UpdateWindowFixture(inspectOpenSessions: { await inspection.inspect($0) })
        defer { f.window.close() }
        let view = PetAppUpdateWindowView(controller: f.controller, onClose: {})
        await f.controller.prepare(f.release)
        try await waitUntil { inspection.isWaiting }

        // The review is complete and usable while the summary is still unknown.
        #expect(f.controller.phase == .review && f.controller.canBeginInstallation)
        #expect(f.controller.openSessionSummary == nil)
        #expect(view.openSessionNotes == ["열려 있는 세션은 닫지 않아도 됩니다."])
        #expect(PetAppUpdatePresentation.title(for: .review) == "업데이트할 준비가 됐습니다")
        #expect(PetAppUpdatePresentation.confirmationTitle == "업데이트")

        // A late answer adds its lines without changing the step.
        inspection.release()
        try await waitUntil { f.controller.openSessionSummary == summary }
        #expect(view.openSessionNotes == PetAppUpdatePresentation.openSessionNotes(summary))
        #expect(view.openSessionNotes.count == 3)
        #expect(f.controller.phase == .review && f.controller.canBeginInstallation)
        #expect(inspection.candidates == [f.prepared.applicationURL])

        // Everything the review step shows, in both languages: no instruction
        // to close Codex or Claude sessions, and no confirmation of closure.
        let asked = ["종료해 주세요", "종료하세요", "종료한 뒤", "종료해도", "세션 종료 완료", "Sessions Closed",
                     "Close those sessions", "close connected", "Close connected", "closing connected",
                     "Claude is closed"]
        for language in PetUILanguage.allCases {
            PetL10n.$languageOverride.withValue(language) {
                let wording = ([PetAppUpdatePresentation.title(for: .review),
                                PetAppUpdatePresentation.confirmationTitle,
                                PetAppUpdatePresentation.restartExplanation,
                                PetAppUpdatePresentation.returnExplanation,
                                PetAppUpdatePresentation.connectionRecoveryTitle,
                                PetAppUpdatePresentation.connectionRecoveryExplanation,
                                PetAppUpdatePresentation.connectionRecoveryClear]
                    + PetAppUpdatePresentation.openSessionNotes(nil)
                    + PetAppUpdatePresentation.openSessionNotes(summary)).joined(separator: "\n")
                for phrase in asked { #expect(!wording.contains(phrase), "\(language): \(phrase)") }
                #expect(PetAppUpdatePresentation.title(for: .review)
                    == (language == .english ? "Ready to update" : "업데이트할 준비가 됐습니다"))
            }
        }
        #expect(!f.controller.detail.contains("종료"))

        // The notes are what the step renders: more notes take more room.
        let short = NSHostingView(rootView: PetAppUpdateSessionInstructionsView(
            notes: PetAppUpdatePresentation.openSessionNotes(nil)).frame(width: 420))
        let long = NSHostingView(rootView: PetAppUpdateSessionInstructionsView(
            notes: view.openSessionNotes).frame(width: 420))
        #expect(long.fittingSize.height > short.fittingSize.height + 20)
        #expect(f.helperCalls == 0 && f.terminationCalls == 0)
    }

    @Test("The pending-request note says the update waits and need not be cancelled")
    func pendingRequestNoteDoesNotAskToCancel() {
        // Shown under the session notes in review, while waiting and when deferred.
        #expect(PetAppUpdatePresentation.returnExplanation
            == "Blabee에 선택이나 승인 요청이 남아 있으면 업데이트가 기다립니다. "
            + "요청을 처리하거나 선택 카드에서 ‘선택 건너뛰기’를 누르면 이어집니다. "
            + "업데이트를 취소할 필요는 없습니다. 창에 ‘업데이트’ 버튼이 다시 보이면 한 번 더 눌러 주세요.")
        PetL10n.$languageOverride.withValue(.english) {
            let english = PetAppUpdatePresentation.returnExplanation
            #expect(english.contains("the update waits") && english.contains("do not need to cancel the update"))
            #expect(english.contains("Skip Choices") && english.contains("press it once more"))
            // The old instruction: cancelling discards the verified download.
            #expect(!english.contains("cancel the update,") && !english.contains("Then retry"))
        }
    }

    @Test("The available-update description no longer announces closing sessions")
    func availableDescriptionKeepsSessionsOpen() throws {
        let f = try UpdateWindowFixture()
        #expect(PetAppUpdateState.available(f.release).detail
            == "업데이트를 누르면 설치 파일을 다운로드하고 검증합니다. 별도 창에서 확인한 뒤 Blabee를 재시작합니다. "
            + "열려 있는 Codex·Claude 세션은 닫지 않아도 됩니다.")
        PetL10n.$languageOverride.withValue(.english) {
            let english = PetAppUpdateState.available(f.release).detail
            #expect(english.contains("do not need to close") && !english.contains("close connected"))
        }
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline { await Task.yield() }
        #expect(condition())
    }
}

private actor UpdateWindowDownloadProbe {
    let prepared: AppUpdatePreparedDownload
    private(set) var preparations = 0
    private(set) var cleanups = 0
    init(prepared: AppUpdatePreparedDownload) { self.prepared = prepared }
    func prepare() -> AppUpdatePreparedDownload { preparations += 1; return prepared }
    func cleanup() { cleanups += 1 }
}

@MainActor
private final class UpdateWindowFixture {
    let release: PetAppUpdateRelease
    let rootURL: URL
    let store: AppUpdateJournalStore
    let prepared: AppUpdatePreparedDownload
    let download: UpdateWindowDownloadProbe
    let controller: AppUpdateTransactionController
    lazy var window = PetAppUpdateWindowController(controller: controller)
    private let counts: UpdateWindowCounts
    var helperCalls: Int { counts.helperCalls }
    var helperPolicies: [AppUpdateConnectionPolicy] { counts.helperPolicies }
    var terminationCalls: Int { counts.terminationCalls }
    var recoveryCalls: Int { counts.recoveryCalls }

    /// Every dependency is inert here. In particular the open-session waiter
    /// and inspection never fall back to the live preflight or the live stores.
    init(installedIdentity: String = "sha256:" + String(repeating: "a", count: 64),
         waiter: AppUpdateSafePointWaiter = .init(requireReady: { _ in }),
         openWaiter: AppUpdateSafePointWaiter = .init(requireReady: { _ in }),
         inspectOpenSessions: @escaping @Sendable (URL) async -> AppUpdateOpenSessionSummary? = { _ in nil },
         helperPolicy: AppUpdateConnectionPolicy = .userConfirmedSessionClosure,
         prepareRecovery: (@MainActor () async throws -> ClaudeRuntimePayloadUse.RecoveryPreparation)? = nil,
         holdHelper: (@MainActor () async -> Void)? = nil) throws {
        let version = try #require(PetAppUpdateVersion(version: "0.1.0", build: "84"))
        let current = try #require(PetAppUpdateVersion(version: "0.1.0", build: "83"))
        let name = AppUpdateDownloadPolicy.diskImageName(version)
        let base = try #require(URL(string: "https://github.com/test/Blabee/releases/download/blabee-v0.1.0+build.84/"))
        release = PetAppUpdateRelease(version: version,
            releaseURL: try #require(URL(string: "https://github.com/test/Blabee/releases/tag/blabee-v0.1.0+build.84")),
            installerAssets: .init(dmg: .init(name: name, url: base.appendingPathComponent(name), size: 100),
                checksum: .init(name: name + ".sha256", url: base.appendingPathComponent(name + ".sha256"), size: 100)))
        let root = URL(fileURLWithPath: "/private/tmp/blabee-update-window-tests-\(UUID().uuidString)", isDirectory: true)
        rootURL = root
        let prepared = AppUpdatePreparedDownload(release: release, workRootURL: root,
            applicationURL: root.appendingPathComponent("Blabee.app"), diskImageURL: root.appendingPathComponent(name),
            sha256: String(repeating: "b", count: 64), runtimeIdentity: "sha256:" + String(repeating: "b", count: 64))
        self.prepared = prepared
        let store = AppUpdateJournalStore(rootURL: root.appendingPathComponent("journal"))
        self.store = store
        let download = UpdateWindowDownloadProbe(prepared: prepared)
        self.download = download
        let counts = UpdateWindowCounts()
        self.counts = counts
        controller = AppUpdateTransactionController(store: store,
            closedSessionsWaiter: waiter,
            openSessionsWaiter: openWaiter,
            inspectOpenSessions: inspectOpenSessions,
            prepareDownload: { _ in await download.prepare() },
            cleanupDownload: { _ in await download.cleanup() },
            installedVersion: { (version: current, identity: installedIdentity) },
            prepareConnectionRecovery: {
                counts.recoveryCalls += 1
                return try await prepareRecovery?() ?? .clear
            },
            prepareHelper: { _, policy in
                #expect(policy == helperPolicy)
                counts.helperPolicies.append(policy)
                counts.helperCalls += 1
                if let holdHelper { await holdHelper() }
            }, terminateApplication: { counts.terminationCalls += 1 })
    }
}

@MainActor
private final class UpdateWindowCounts {
    var helperCalls = 0
    var helperPolicies: [AppUpdateConnectionPolicy] = []
    var terminationCalls = 0
    var recoveryCalls = 0
}

/// Holds the single open-session inspection until the test releases it, so a
/// late answer can be observed. It never reads a real store.
private final class UpdateWindowInspectionProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let result: AppUpdateOpenSessionSummary?
    private var asked: [URL] = []
    private var waiter: CheckedContinuation<Void, Never>?
    private var released = false

    init(result: AppUpdateOpenSessionSummary?) { self.result = result }

    var candidates: [URL] { lock.withLock { asked } }
    var isWaiting: Bool { lock.withLock { waiter != nil } }

    func inspect(_ candidate: URL) async -> AppUpdateOpenSessionSummary? {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                asked.append(candidate)
                if released { return true }
                waiter = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
        return result
    }

    func release() {
        let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released = true
            defer { waiter = nil }
            return waiter
        }
        pending?.resume()
    }
}
