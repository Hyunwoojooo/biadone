import CoordinatorSwift
import Foundation
import Testing
@testable import BlabeeCoordinator

@Test("BlabeePet strictly parses operational state and packet detail", .petLanguage(.korean))
func blabeePetStrictModelParsing() throws {
    let snapshot = try PetSnapshot.parse(petTestSnapshotData(
        cards: [PetTestCard(suffix: "strict", rollbackEnabled: true)],
        foregroundSuffix: "strict",
        permissionRequests: [PetTestPermissionRequest(suffix: "strict")],
        permissionNoticeCount: 2
    ))
    #expect(snapshot.projects.count == 1)
    #expect(snapshot.sessions.count == 1)
    #expect(snapshot.interactions.count == 1)
    #expect(snapshot.routing.foreground == snapshot.interactions[0].identity)
    #expect(snapshot.interactions[0].outcome?.status == "completed")
    #expect(snapshot.interactions[0].reportedSideEffects.count == 1)
    #expect(snapshot.interactions[0].evidence.first?.source == "local_verified")
    #expect(snapshot.interactions[0].checkpoint.isRecoveryCapable)
    #expect(snapshot.permissionRequests.count == 1)
    #expect(snapshot.permissionRequests[0].toolName == "Bash")
    #expect(snapshot.permissionRequests[0].commandPreview == "npm test")
    #expect(snapshot.permissionRequests[0].arrivalSequence == 1)
    #expect(!snapshot.permissionRequests[0].allowOnceAvailable)
    #expect(!snapshot.permissionRequests[0].deliveryPending)
    #expect(PetPermissionRequest.maximumCommandScalars == 16_384)

    var unknownTopLevel = petTestSnapshotObject(cards: [PetTestCard(suffix: "unknown")])
    unknownTopLevel["unexpected"] = true
    var rejectedUnknown = false
    do {
        _ = try PetSnapshot.parse(petTestData(unknownTopLevel))
    } catch {
        rejectedUnknown = true
    }
    #expect(rejectedUnknown)

    var unknownRisk = petTestSnapshotObject(cards: [PetTestCard(suffix: "risk")])
    var interactions = try #require(unknownRisk["interactions"] as? [[String: Any]])
    interactions[0]["risk"] = ["level": "surprise", "reasons": []]
    unknownRisk["interactions"] = interactions
    var rejectedRisk = false
    do {
        _ = try PetSnapshot.parse(petTestData(unknownRisk))
    } catch {
        rejectedRisk = true
    }
    #expect(rejectedRisk)
}

@Test("BlabeePet displays typed suggestion kinds and keeps legacy cards neutral", .petLanguage(.korean))
func blabeePetSuggestionKindParsing() throws {
    let cases: [(BlabeeSuggestionKind?, String)] = [
        (.currentTask, "현재 작업의 다음 선택"),
        (.newSuggestion, "새로운 제안"),
        (nil, "다음 선택"),
    ]
    for (kind, expectedLabel) in cases {
        for includesCWD in [false, true] {
            for includesOutcome in [false, true] {
                var object = petTestSnapshotObject(cards: [PetTestCard(suffix: "suggestion_kind")])
                var interactions = try #require(object["interactions"] as? [[String: Any]])
                if let kind { interactions[0]["suggestion_kind"] = kind.rawValue }
                if !includesCWD { interactions[0].removeValue(forKey: "cwd") }
                if !includesOutcome {
                    interactions[0].removeValue(forKey: "outcome")
                    interactions[0].removeValue(forKey: "reported_side_effects")
                }
                object["interactions"] = interactions

                let snapshot = try PetSnapshot.parse(petTestData(object))
                let interaction = try #require(snapshot.interactions.first)
                #expect(interaction.suggestionKind == kind)
                #expect(interaction.suggestionKindLabel == expectedLabel)
                #expect(interaction.isSelectionReady)
                #expect(interaction.choices.count == 4)
            }
        }
    }
}

@Test("BlabeePet rejects null, unknown and non-string suggestion kinds", .petLanguage(.korean))
func blabeePetSuggestionKindRejectsInvalid() throws {
    let invalidKinds: [Any] = [NSNull(), "", "background", "CURRENT_TASK", 1, true, [], [:]]
    for invalidKind in invalidKinds {
        var object = petTestSnapshotObject(cards: [PetTestCard(suffix: "invalid_suggestion_kind")])
        var interactions = try #require(object["interactions"] as? [[String: Any]])
        interactions[0]["suggestion_kind"] = invalidKind
        object["interactions"] = interactions
        #expect(throws: PetModelError.invalid("interaction.suggestion_kind")) {
            _ = try PetSnapshot.parse(petTestData(object))
        }
    }

    var object = petTestSnapshotObject(cards: [PetTestCard(suffix: "unknown_suggestion_field")])
    var interactions = try #require(object["interactions"] as? [[String: Any]])
    interactions[0]["suggestion_kind"] = "current_task"
    interactions[0]["unexpected"] = true
    object["interactions"] = interactions
    #expect(throws: PetModelError.invalid("interaction")) {
        _ = try PetSnapshot.parse(petTestData(object))
    }
}

@Test(
    "BlabeePet always displays three fixed permission choices regardless of response availability",
    arguments: [false, true], [false, true]
)
func blabeePetPermissionChoiceNumbersAreStable(
    allowOnceAvailable: Bool,
    deliveryPending: Bool
) throws {
    let snapshot = try PetSnapshot.parse(petTestSnapshotData(
        cards: [],
        permissionRequests: [PetTestPermissionRequest(
            suffix: "fixed_choices",
            allowOnceAvailable: allowOnceAvailable,
            deliveryPending: deliveryPending
        )]
    ))
    let request = try #require(snapshot.permissionRequests.first)
    #expect(request.displayedDecisions == [.allowOnce, .deny, .deferToCodex])
    #expect(request.displayedDecisions.map(\.choiceNumber) == [1, 2, 3])
    #expect(request.availableDecisions == (allowOnceAvailable
        ? [.allowOnce, .deny, .deferToCodex] : [.deny, .deferToCodex]))
    #expect(PetPermissionDecision(choiceNumber: 1) == .allowOnce)
    #expect(PetPermissionDecision(choiceNumber: 2) == .deny)
    #expect(PetPermissionDecision(choiceNumber: 3) == .deferToCodex)
    for number in [-1, 0, 4, Int.max] {
        #expect(PetPermissionDecision(choiceNumber: number) == nil)
    }
}

@Test("BlabeePet strictly joins and orders permission requests", .petLanguage(.korean))
func blabeePetPermissionRequestParsing() throws {
    let first = PetTestPermissionRequest(suffix: "permission_a")
    let second = PetTestPermissionRequest(
        suffix: "permission_b",
        toolName: "mcp__server__tool",
        requestDescription: nil,
        commandPreview: "safe command",
        allowOnceAvailable: true,
        deliveryPending: true
    )
    let snapshot = try PetSnapshot.parse(petTestSnapshotData(
        cards: [],
        permissionRequests: [first, second],
        permissionNoticeCount: 2
    ))
    #expect(snapshot.permissionRequests.map(\.requestID) == [
        "permission_permission_a", "permission_permission_b",
    ])
    #expect(snapshot.permissionRequests[1].displaySummary == "safe command")
    #expect(snapshot.permissionRequests[1].allowOnceAvailable)
    #expect(snapshot.permissionRequests[1].deliveryPending)
    #expect(snapshot.permissionRequests[0].availableDecisions == [.deny, .deferToCodex])
    #expect(snapshot.permissionRequests[1].availableDecisions == [.allowOnce, .deny, .deferToCodex])
    #expect(PetPermissionDecision.allCases.map(\.displayTitle) == [
        "이번만 승인", "거절", "Codex에서 직접 선택",
    ])
    #expect(PetPermissionDecision.allCases.map(\.rawValue) == [
        "allow_once", "deny", "defer_to_codex",
    ])
    #expect(PetPermissionDecision(rawValue: "allow") == nil)
    #expect(PetPermissionDecision(rawValue: "acceptForSession") == nil)
    #expect(throws: (any Error).self) {
        _ = try PetPermissionResolutionRequest(
            request: snapshot.permissionRequests[0],
            responseID: "response_unqualified",
            decision: .allowOnce
        )
    }

    var mismatched = petTestSnapshotObject(
        cards: [],
        permissionRequests: [first]
    )
    var requests = try #require(
        mismatched["permission_requests"] as? [[String: Any]]
    )
    requests[0]["turn_id"] = "turn_other"
    mismatched["permission_requests"] = requests
    #expect(throws: (any Error).self) {
        _ = try PetSnapshot.parse(petTestData(mismatched))
    }

    var missingCommand = petTestSnapshotObject(
        cards: [],
        permissionRequests: [first]
    )
    var commandlessRequests = try #require(
        missingCommand["permission_requests"] as? [[String: Any]]
    )
    commandlessRequests[0]["command_preview"] = NSNull()
    missingCommand["permission_requests"] = commandlessRequests
    #expect(throws: (any Error).self) {
        _ = try PetSnapshot.parse(petTestData(missingCommand))
    }

    for missingField in ["arrival_sequence", "allow_once_available", "delivery_pending"] {
        var missing = petTestSnapshotObject(
            cards: [],
            permissionRequests: [first]
        )
        var missingFieldRequests = try #require(
            missing["permission_requests"] as? [[String: Any]]
        )
        missingFieldRequests[0].removeValue(forKey: missingField)
        missing["permission_requests"] = missingFieldRequests
        #expect(throws: (any Error).self) {
            _ = try PetSnapshot.parse(petTestData(missing))
        }
    }

    let invalidFlags: [Any] = [0, 1, -1, 1.0, "true", "false", NSNull(), [], [:]]
    for invalidFlag in invalidFlags {
        var invalid = petTestSnapshotObject(cards: [], permissionRequests: [first])
        var invalidRequests = try #require(invalid["permission_requests"] as? [[String: Any]])
        invalidRequests[0]["allow_once_available"] = invalidFlag
        invalid["permission_requests"] = invalidRequests
        #expect(throws: (any Error).self) {
            _ = try PetSnapshot.parse(petTestData(invalid))
        }
    }

    var invalidDeliveryPending = petTestSnapshotObject(
        cards: [],
        permissionRequests: [first]
    )
    var invalidDeliveryPendingRequests = try #require(
        invalidDeliveryPending["permission_requests"] as? [[String: Any]]
    )
    invalidDeliveryPendingRequests[0]["delivery_pending"] = 0
    invalidDeliveryPending["permission_requests"] = invalidDeliveryPendingRequests
    #expect(throws: (any Error).self) {
        _ = try PetSnapshot.parse(petTestData(invalidDeliveryPending))
    }

    for command in ["printf first\nprintf second\n\techo done",
                    String(repeating: "x", count: 512),
                    String(repeating: "x", count: HookPermissionPolicy.maximumCommandScalars)] {
        var valid = petTestSnapshotObject(cards: [], permissionRequests: [first])
        var requests = try #require(valid["permission_requests"] as? [[String: Any]])
        requests[0]["command_preview"] = command
        valid["permission_requests"] = requests
        let parsed = try PetSnapshot.parse(petTestData(valid))
        #expect(parsed.permissionRequests[0].commandPreview.utf8.elementsEqual(command.utf8))
    }

    for unsafeCommand in [
        "\n\t ",
        "echo first\rsecond",
        "echo hidden\u{1b}[0m",
        "echo safe\u{202e}txt",
        String(repeating: "x", count: HookPermissionPolicy.maximumCommandScalars + 1),
    ] {
        var unsafe = petTestSnapshotObject(
            cards: [],
            permissionRequests: [first]
        )
        var unsafeRequests = try #require(
            unsafe["permission_requests"] as? [[String: Any]]
        )
        unsafeRequests[0]["command_preview"] = unsafeCommand
        unsafe["permission_requests"] = unsafeRequests
        #expect(throws: (any Error).self) {
            _ = try PetSnapshot.parse(petTestData(unsafe))
        }
    }
}

@Test("BlabeePet preserves a Hook caller's path while joining its normalized project", .petLanguage(.korean),
      arguments: ["", "/.", "//"])
func blabeePetPermissionPreservesCallerCWD(pathSuffix: String) throws {
    let suffix = "cwd_\(UUID().uuidString.lowercased())"
    var object = petTestSnapshotObject(
        cards: [], permissionRequests: [PetTestPermissionRequest(suffix: suffix, allowOnceAvailable: true)]
    )
    let directoryPath = "/private/tmp/blabee-pet-\(suffix)"
    try FileManager.default.createDirectory(atPath: directoryPath, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: directoryPath) }
    let callerCWD = directoryPath + pathSuffix
    var requests = try #require(object["permission_requests"] as? [[String: Any]])
    requests[0]["cwd"] = callerCWD
    object["permission_requests"] = requests
    let snapshot = try PetSnapshot.parse(petTestData(object))
    let request = try #require(snapshot.permissionRequests.first)
    #expect(request.cwd.utf8.elementsEqual(callerCWD.utf8))

    requests[0]["cwd"] = directoryPath + "-another-project"
    object["permission_requests"] = requests
    #expect(throws: (any Error).self) { try PetSnapshot.parse(petTestData(object)) }
}

// The service has accepted a command in any folder of the session's project
// since 2026-11-14 (`permissionPath(_:belongsTo:)`), and reports the command's
// real folder. The Pet must resolve the same request instead of rejecting the
// whole snapshot.
@Test("BlabeePet resolves a prompt-bound permission request from a project subfolder",
      .petLanguage(.korean))
func blabeePetPermissionRequestFromProjectSubfolder() throws {
    var object = petTestSnapshotObject(
        cards: [], permissionRequests: [PetTestPermissionRequest(suffix: "subfolder")]
    )
    var projects = try #require(object["projects"] as? [[String: Any]])
    projects[0]["cwd"] = "/tmp/p"
    object["projects"] = projects
    var requests = try #require(object["permission_requests"] as? [[String: Any]])
    requests[0]["cwd"] = "/tmp/p/sub"
    object["permission_requests"] = requests

    let snapshot = try PetSnapshot.parse(petTestData(object))
    let request = try #require(snapshot.permissionRequests.first)
    #expect(!request.isNativeSubagent)
    #expect(request.projectID == "project_subfolder")
    #expect(request.cwd == "/tmp/p/sub")
}

private func petScopedPermissionSnapshotObject(project: String, cwd: String) throws -> [String: Any] {
    var object = petTestSnapshotObject(
        cards: [], permissionRequests: [PetTestPermissionRequest(suffix: "scope")]
    )
    var projects = try #require(object["projects"] as? [[String: Any]])
    projects[0]["cwd"] = project
    object["projects"] = projects
    var requests = try #require(object["permission_requests"] as? [[String: Any]])
    requests[0]["cwd"] = cwd
    object["permission_requests"] = requests
    return object
}

// The project "/" means all folders: every absolute folder belongs to it.
@Test("BlabeePet resolves prompt-bound permission requests under the all-folders project",
      .petLanguage(.korean), arguments: ["/Users/x/a", "/private/tmp/b", "/"])
func blabeePetPermissionRequestUnderAllFoldersProject(cwd: String) throws {
    let object = try petScopedPermissionSnapshotObject(project: "/", cwd: cwd)
    let snapshot = try PetSnapshot.parse(petTestData(object))
    #expect(snapshot.projects.map(\.cwd) == ["/"])
    let request = try #require(snapshot.permissionRequests.first)
    #expect(!request.isNativeSubagent)
    #expect(request.projectID == "project_scope")
    #expect(request.cwd == cwd)
}

@Test("BlabeePet keeps rejecting prompt-bound permission requests outside their project",
      .petLanguage(.korean),
      arguments: [("/a", "/b"), ("/a", "/ab"), ("/a/b", "/a"), ("/a", "/")])
func blabeePetPermissionRequestOutsideProject(project: String, cwd: String) throws {
    let object = try petScopedPermissionSnapshotObject(project: project, cwd: cwd)
    #expect(throws: PetModelError.invalid("permission_requests.binding")) {
        try PetSnapshot.parse(petTestData(object))
    }
}

@Test("BlabeePet parses managed approvals independently from Hook sessions", .petLanguage(.korean))
func blabeePetManagedCommandApprovalParsing() throws {
    let first = PetTestManagedCommandApproval(
        suffix: "managed_first",
        jsonRPCRequestID: .string("rpc-managed-first")
    )
    let second = PetTestManagedCommandApproval(
        suffix: "managed_second",
        jsonRPCRequestID: .integer(Int64.max),
        approvalID: nil,
        allowOnceAvailable: false,
        deliveryPending: true
    )
    let snapshot = try PetSnapshot.parse(petTestSnapshotData(
        cards: [],
        managedCommandApprovals: [first, second],
        managedCommandApprovalNoticeCount: 2
    ))
    #expect(snapshot.projects.isEmpty)
    #expect(snapshot.sessions.isEmpty)
    #expect(snapshot.managedCommandApprovals.map(\.managedRequestID) == [
        "managed_request_managed_first", "managed_request_managed_second",
    ])
    #expect(snapshot.managedCommandApprovals[0].jsonRPCRequestID
        == .string("rpc-managed-first"))
    #expect(snapshot.managedCommandApprovals[1].jsonRPCRequestID
        == .integer(Int64.max))
    #expect(snapshot.managedCommandApprovals[1].approvalID == nil)
    #expect(snapshot.managedCommandApprovals[0].environmentID == "local")
    #expect(snapshot.managedCommandApprovals[0].arrivalSequence == 1)
    #expect(!snapshot.managedCommandApprovals[1].allowOnceAvailable)
    #expect(snapshot.managedCommandApprovals[1].deliveryPending)
    #expect(PetManagedCommandApprovalDecision.allCases.map(\.displayTitle) == [
        "이번만 승인", "거절", "Codex에서 직접 선택",
    ])
    #expect(!PetManagedCommandApprovalDecision.allCases.map(\.rawValue)
        .contains("acceptForSession"))

    var unsafe = petTestSnapshotObject(
        cards: [],
        managedCommandApprovals: [first]
    )
    var approvals = try #require(
        unsafe["managed_command_approvals"] as? [[String: Any]]
    )
    approvals[0]["command_preview"] = "echo safe\u{202e}txt"
    unsafe["managed_command_approvals"] = approvals
    #expect(throws: (any Error).self) {
        _ = try PetSnapshot.parse(petTestData(unsafe))
    }

    for missingField in ["arrival_sequence", "delivery_pending"] {
        var missing = petTestSnapshotObject(
            cards: [],
            managedCommandApprovals: [first]
        )
        var missingFieldApprovals = try #require(
            missing["managed_command_approvals"] as? [[String: Any]]
        )
        missingFieldApprovals[0].removeValue(forKey: missingField)
        missing["managed_command_approvals"] = missingFieldApprovals
        #expect(throws: (any Error).self) {
            _ = try PetSnapshot.parse(petTestData(missing))
        }
    }

    var invalidDeliveryPending = petTestSnapshotObject(
        cards: [],
        managedCommandApprovals: [first]
    )
    var invalidDeliveryPendingApprovals = try #require(
        invalidDeliveryPending["managed_command_approvals"] as? [[String: Any]]
    )
    invalidDeliveryPendingApprovals[0]["delivery_pending"] = "false"
    invalidDeliveryPending["managed_command_approvals"] = invalidDeliveryPendingApprovals
    #expect(throws: (any Error).self) {
        _ = try PetSnapshot.parse(petTestData(invalidDeliveryPending))
    }
}

@Test("BlabeePet chooses one global approval head by arrival sequence", .petLanguage(.korean))
func blabeePetGlobalApprovalHeadOrdering() throws {
    let hookFirst = try PetSnapshot.parse(petTestSnapshotData(
        cards: [],
        permissionRequests: [PetTestPermissionRequest(
            suffix: "hook_first",
            arrivalSequence: 11
        )],
        managedCommandApprovals: [PetTestManagedCommandApproval(
            suffix: "managed_second",
            arrivalSequence: 12
        )]
    ))
    #expect(PetApprovalHead.first(
        permissionRequests: hookFirst.permissionRequests,
        managedCommandApprovals: hookFirst.managedCommandApprovals
    )?.identity == .permission(requestID: "permission_hook_first"))

    let managedFirst = try PetSnapshot.parse(petTestSnapshotData(
        cards: [],
        permissionRequests: [PetTestPermissionRequest(
            suffix: "hook_second",
            arrivalSequence: 22
        )],
        managedCommandApprovals: [PetTestManagedCommandApproval(
            suffix: "managed_first",
            arrivalSequence: 21
        )]
    ))
    #expect(PetApprovalHead.first(
        permissionRequests: managedFirst.permissionRequests,
        managedCommandApprovals: managedFirst.managedCommandApprovals
    )?.identity == .managed(managedRequestID: "managed_request_managed_first"))

    let duplicated = petTestSnapshotObject(
        cards: [],
        permissionRequests: [PetTestPermissionRequest(
            suffix: "duplicate_hook",
            arrivalSequence: 31
        )],
        managedCommandApprovals: [PetTestManagedCommandApproval(
            suffix: "duplicate_managed",
            arrivalSequence: 31
        )]
    )
    #expect(throws: (any Error).self) {
        _ = try PetSnapshot.parse(petTestData(duplicated))
    }
}

@Test("BlabeePet preserves private tmp cwd through managed approval resolution", .petLanguage(.korean))
func blabeePetManagedCommandApprovalPreservesPrivateTmpCWD() throws {
    let request = PetTestManagedCommandApproval(suffix: "private_tmp")
    let directoryName = "blabee-pet-private-tmp-\(UUID().uuidString.lowercased())"
    let canonicalCWD = "/tmp/\(directoryName)"
    let privateCWD = "/private\(canonicalCWD)"
    try FileManager.default.createDirectory(
        atPath: canonicalCWD,
        withIntermediateDirectories: false
    )
    defer { try? FileManager.default.removeItem(atPath: canonicalCWD) }
    #expect(
        URL(fileURLWithPath: privateCWD).standardizedFileURL.path
            == canonicalCWD
    )

    var object = petTestSnapshotObject(
        cards: [],
        managedCommandApprovals: [request],
        managedCommandApprovalNoticeCount: 1
    )
    var approvals = try #require(
        object["managed_command_approvals"] as? [[String: Any]]
    )
    approvals[0]["cwd"] = privateCWD
    object["managed_command_approvals"] = approvals

    let snapshot = try PetSnapshot.parse(petTestData(object))
    let parsedRequest = try #require(snapshot.managedCommandApprovals.first)
    #expect(parsedRequest.cwd == privateCWD)
    let resolution = try PetManagedCommandApprovalResolutionRequest(
        request: parsedRequest,
        responseID: "response_private_tmp",
        decision: .acceptOnce
    )
    #expect(resolution.jsonObject["cwd"] as? String == privateCWD)

    approvals[0]["cwd"] = "/"
    object["managed_command_approvals"] = approvals
    #expect(
        try PetSnapshot.parse(petTestData(object))
            .managedCommandApprovals.first?.cwd == "/"
    )
}

@Test("BlabeePet rejects unsafe managed approval cwd values", .petLanguage(.korean))
func blabeePetManagedCommandApprovalRejectsUnsafeCWD() throws {
    let request = PetTestManagedCommandApproval(suffix: "unsafe_cwd")
    let unsafePaths = [
        "/tmp/blabee-managed/./cwd",
        "/tmp/blabee-managed/../cwd",
        "tmp/blabee-managed-relative",
        "/tmp/blabee-managed//cwd",
        "/tmp/blabee-managed/cwd/",
        "/tmp/blabee-managed\nspoofed",
        "/tmp/cafe\u{301}",
        "/tmp/blabee\u{200b}hidden",
    ]
    for cwd in unsafePaths {
        var object = petTestSnapshotObject(
            cards: [],
            managedCommandApprovals: [request],
            managedCommandApprovalNoticeCount: 1
        )
        var approvals = try #require(
            object["managed_command_approvals"] as? [[String: Any]]
        )
        approvals[0]["cwd"] = cwd
        object["managed_command_approvals"] = approvals
        #expect(throws: (any Error).self) {
            _ = try PetSnapshot.parse(petTestData(object))
        }
    }
}

@Test("BlabeePet distinguishes ranked actions from the legacy fixed choices", .petLanguage(.korean))
func blabeePetRankedAndLegacyChoiceShapes() throws {
    for count in 2...4 {
        let snapshot = try PetSnapshot.parse(petTestSnapshotData(cards: [PetTestCard(
            suffix: "ranked_\(count)",
            rankedActionCount: count
        )]))
        let interaction = try #require(snapshot.interactions.first)
        #expect(interaction.usesRankedNextActions)
        #expect(interaction.actionChoices.count == count)
        #expect(interaction.legacyPauseChoice == nil)
    }

    let legacy = try PetSnapshot.parse(petTestSnapshotData(cards: [PetTestCard(
        suffix: "legacy_choices"
    )]))
    let legacyInteraction = try #require(legacy.interactions.first)
    #expect(!legacyInteraction.usesRankedNextActions)
    #expect(legacyInteraction.legacyPauseChoice?.slot == 3)
    #expect(legacyInteraction.legacyRollbackChoice?.slot == 4)

    var hybrid = petTestSnapshotObject(cards: [PetTestCard(suffix: "hybrid")])
    var interactions = try #require(hybrid["interactions"] as? [[String: Any]])
    var choices = try #require(interactions[0]["choices"] as? [[String: Any]])
    choices.removeLast()
    interactions[0]["choices"] = choices
    hybrid["interactions"] = interactions
    var rejectedHybrid = false
    do {
        _ = try PetSnapshot.parse(petTestData(hybrid))
    } catch {
        rejectedHybrid = true
    }
    #expect(rejectedHybrid)

    var disabledRanked = petTestSnapshotObject(cards: [PetTestCard(
        suffix: "disabled_ranked",
        alternativeEnabled: false
    )])
    var disabledInteractions = try #require(
        disabledRanked["interactions"] as? [[String: Any]]
    )
    var disabledChoices = try #require(
        disabledInteractions[0]["choices"] as? [[String: Any]]
    )
    disabledChoices.removeLast(2)
    disabledInteractions[0]["choices"] = disabledChoices
    disabledRanked["interactions"] = disabledInteractions
    var rejectedDisabledRanked = false
    do {
        _ = try PetSnapshot.parse(petTestData(disabledRanked))
    } catch {
        rejectedDisabledRanked = true
    }
    #expect(rejectedDisabledRanked)
}

@Test("BlabeePet rejects routing joins that differ by any immutable identity field", .petLanguage(.korean))
func blabeePetExactRoutingJoin() throws {
    var object = petTestSnapshotObject(
        cards: [PetTestCard(suffix: "join")],
        foregroundSuffix: "join"
    )
    var routing = try #require(object["routing"] as? [String: Any])
    var pending = try #require(routing["pending"] as? [[String: Any]])
    pending[0]["revision"] = 2
    routing["pending"] = pending
    object["routing"] = routing

    var rejected = false
    do {
        _ = try PetSnapshot.parse(petTestData(object))
    } catch {
        rejected = true
    }
    #expect(rejected)
}

@Test("BlabeePet uses routing order and requires a bijective pending join", .petLanguage(.korean))
func blabeePetRoutingOrderAndReverseJoin() throws {
    let cardA = PetTestCard(suffix: "order_a")
    let cardB = PetTestCard(suffix: "order_b")
    var object = petTestSnapshotObject(cards: [cardA, cardB])
    var interactions = try #require(object["interactions"] as? [[String: Any]])
    interactions.reverse()
    object["interactions"] = interactions

    let snapshot = try PetSnapshot.parse(petTestData(object))
    #expect(snapshot.interactions.map(\.identity.interactionID) == [
        "interaction_order_a", "interaction_order_b",
    ])

    object["interactions"] = [interactions[0]]
    var rejectedMissingInteraction = false
    do {
        _ = try PetSnapshot.parse(petTestData(object))
    } catch {
        rejectedMissingInteraction = true
    }
    #expect(rejectedMissingInteraction)
}

@Test("BlabeePet rejects numeric booleans at snapshot and response boundaries", .petLanguage(.korean))
func blabeePetRejectsNumericBooleans() throws {
    let numericBooleans: [NSNumber] = [
        NSNumber(value: 0), NSNumber(value: 1),
        NSNumber(value: 0.0), NSNumber(value: 1.0),
    ]
    for numericBoolean in numericBooleans {
        var snapshotObject = petTestSnapshotObject(cards: [PetTestCard(suffix: "bool")])
        var projects = try #require(snapshotObject["projects"] as? [[String: Any]])
        projects[0]["enabled"] = numericBoolean
        snapshotObject["projects"] = projects
        var rejectedSnapshot = false
        do {
            _ = try PetSnapshot.parse(petTestData(snapshotObject))
        } catch {
            rejectedSnapshot = true
        }
        #expect(rejectedSnapshot)

        var rejectedFocus = false
        do {
            try PetTransportResponse.requireFocused(petTestData(["focused": numericBoolean]))
        } catch {
            rejectedFocus = true
        }
        #expect(rejectedFocus)

        var rejectedSelection = false
        do {
            _ = try PetTransportResponse.requireAcceptedSelection(petTestData([
                "accepted": numericBoolean,
                "outcome": ["kind": "pause"],
            ]))
        } catch {
            rejectedSelection = true
        }
        #expect(rejectedSelection)

        var rejectedPermission = false
        do {
            try PetTransportResponse.requireResolvedPermission(
                petTestData([
                    "resolved": numericBoolean,
                    "request_id": "permission_numeric",
                    "response_id": "permission_response_numeric",
                    "decision": "deny",
                ]),
                requestID: "permission_numeric",
                responseID: "permission_response_numeric",
                expectedDecision: .deny
            )
        } catch {
            rejectedPermission = true
        }
        #expect(rejectedPermission)
    }
}

@Test("BlabeePet accepts only pause or an acknowledged next-turn queue receipt", .petLanguage(.korean))
func blabeePetSelectionResponseContract() throws {
    let nextTurn = try PetTransportResponse.requireAcceptedSelection(petTestData([
        "accepted": true,
        "outcome": [
            "kind": "next_turn",
            "continuation_id": "continuation_test",
            "queued_submission_id": "queued_submission_test",
        ],
    ]))
    #expect(nextTurn == "next_turn")

    let pause = try PetTransportResponse.requireAcceptedSelection(petTestData([
        "accepted": true,
        "outcome": ["kind": "pause"],
    ]))
    #expect(pause == "pause")

    let rejectedOutcomes: [[String: Any]] = [
        ["kind": "continuation", "continuation_id": "legacy"],
        ["kind": "next_turn", "continuation_id": "missing_queue_receipt"],
        [
            "kind": "next_turn",
            "continuation_id": "",
            "queued_submission_id": "queued_submission_test",
        ],
        [
            "kind": "next_turn",
            "continuation_id": "continuation_test",
            "queued_submission_id": "",
        ],
    ]
    for outcome in rejectedOutcomes {
        var rejected = false
        do {
            _ = try PetTransportResponse.requireAcceptedSelection(petTestData([
                "accepted": true,
                "outcome": outcome,
            ]))
        } catch {
            rejected = true
        }
        #expect(rejected)
    }
}

@Test("BlabeePet rejects ambiguous option ids and inconsistent rollback checkpoints", .petLanguage(.korean))
func blabeePetChoiceIdentityAndCheckpointConsistency() throws {
    var duplicateOptions = petTestSnapshotObject(cards: [PetTestCard(suffix: "duplicate")])
    var duplicateInteractions = try #require(
        duplicateOptions["interactions"] as? [[String: Any]]
    )
    var choices = try #require(duplicateInteractions[0]["choices"] as? [[String: Any]])
    choices[1]["option_id"] = choices[0]["option_id"]
    duplicateInteractions[0]["choices"] = choices
    duplicateOptions["interactions"] = duplicateInteractions
    var rejectedDuplicate = false
    do {
        _ = try PetSnapshot.parse(petTestData(duplicateOptions))
    } catch {
        rejectedDuplicate = true
    }
    #expect(rejectedDuplicate)

    var mismatchedRollback = petTestSnapshotObject(cards: [
        PetTestCard(suffix: "rollback", rollbackEnabled: true),
    ])
    var rollbackInteractions = try #require(
        mismatchedRollback["interactions"] as? [[String: Any]]
    )
    var rollbackChoices = try #require(
        rollbackInteractions[0]["choices"] as? [[String: Any]]
    )
    rollbackChoices[3]["target_checkpoint_id"] = "checkpoint_other"
    rollbackInteractions[0]["choices"] = rollbackChoices
    mismatchedRollback["interactions"] = rollbackInteractions
    var rejectedRollback = false
    do {
        _ = try PetSnapshot.parse(petTestData(mismatchedRollback))
    } catch {
        rejectedRollback = true
    }
    #expect(rejectedRollback)
}

@Test("BlabeePet serializes the exact sixteen-field selection and fourteen-field focus", .petLanguage(.korean))
func blabeePetExactSelectionSerialization() throws {
    let snapshot = try PetSnapshot.parse(petTestSnapshotData(
        cards: [PetTestCard(suffix: "serialize")],
        foregroundSuffix: "serialize"
    ))
    let interaction = try #require(snapshot.interactions.first)
    let choice = try #require(interaction.choice(slot: 1))
    let request = try PetSelectionRequest(
        identity: interaction.identity,
        selectionID: "selection_fresh_1",
        optionID: choice.optionID
    )
    let object = try petTestObject(request.data())
    #expect(Set(object.keys) == [
        "schema_version", "kind", "selection_id", "interaction_id", "packet_id",
        "revision", "option_id", "project_id", "session_id", "source_turn_id",
        "source_prompt_id", "episode_id", "episode_root_prompt_id",
        "episode_baseline_checkpoint_id", "decision_boundary_id", "boundary_sequence",
    ])
    #expect(object.count == 16)
    #expect(object["kind"] as? String == "blabee_selection_request")
    #expect(object["option_id"] as? String == choice.optionID)
    #expect(object["selection_id"] as? String == "selection_fresh_1")

    let focus = try petTestObject(PetFocusRequest(identity: interaction.identity).data())
    #expect(focus.count == 14)
    #expect(focus["kind"] as? String == "blabee_pet_focus_request")
    #expect(focus["interaction_id"] as? String == interaction.identity.interactionID)
}

@Test("BlabeePet labels dynamic, fixed, and disabled slots without remapping", .petLanguage(.korean))
func blabeePetSlotLabels() throws {
    let snapshot = try PetSnapshot.parse(petTestSnapshotData(cards: [
        PetTestCard(suffix: "labels", alternativeEnabled: false),
    ]))
    let choices = try #require(snapshot.interactions.first?.choices)
    #expect(choices[0].displayTitle == "Recommended labels")
    #expect(choices[1].displayTitle == "대안 없음")
    #expect(choices[1].enabled == false)
    #expect(choices[1].disabledReason == "no_safe_meaningful_alternative")
    #expect(choices[2].displayTitle == "보류")
    #expect(choices[3].displayTitle == "롤백")
    #expect(choices[3].enabled == false)
}
