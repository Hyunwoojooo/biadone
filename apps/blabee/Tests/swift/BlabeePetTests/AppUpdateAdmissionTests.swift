import CoordinatorSwift
import Darwin
import Foundation
import Testing
@testable import BlabeeCoordinator

@Suite("Update admission and preserved-connection readiness")
struct AppUpdateAdmissionTests {
    @Test("Concurrent first requests share one admission lock until every lease releases", arguments: 0..<20)
    func concurrentFreshAdmission(_: Int) async throws {
        let f = try Fixture(); defer { f.remove() }
        let directory = f.directory
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        let start = ConcurrentStart(participants: 8)
        let requests = try await withThrowingTaskGroup(of: AppUpdateAdmissionLease.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    await start.wait()
                    return try AppUpdateAdmissionGate.acquireRequest(directoryURL: directory)
                }
            }
            var leases: [AppUpdateAdmissionLease] = []
            for try await lease in group { leases.append(lease) }
            return leases
        }
        defer { for request in requests { request.release() } }
        #expect(requests.count == 8)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["transition.lock"])
        for request in requests {
            // Even after the first seven releases, the last shared lease must
            // still exclude replacement; successful opens never share one FD.
            #expect(throws: AppUpdateAdmissionError.busy) {
                try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: directory)
            }
            request.release()
        }
        let update = try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: directory)
        defer { update.release() }
        try update.verifyForUpdate()
    }

    @Test("All in-flight requests release before replacement, and new ingress is fenced")
    func sharedRequestsAndExclusiveUpdate() throws {
        let f = try Fixture(); defer { f.remove() }
        let first = try AppUpdateAdmissionGate.acquireRequest(directoryURL: f.directory)
        let second = try AppUpdateAdmissionGate.acquireRequest(directoryURL: f.directory)
        #expect(throws: AppUpdateAdmissionError.busy) {
            try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: f.directory)
        }
        first.release()
        #expect(throws: AppUpdateAdmissionError.busy) {
            try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: f.directory)
        }
        second.release()
        let update = try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: f.directory)
        try update.verifyForUpdate()
        #expect(throws: AppUpdateAdmissionError.busy) {
            try AppUpdateAdmissionGate.acquireRequest(directoryURL: f.directory)
        }
        update.release(); update.release()
        #expect(throws: AppUpdateAdmissionError.unavailable) { try update.verifyForUpdate() }
        let next = try AppUpdateAdmissionGate.acquireRequest(directoryURL: f.directory)
        withExtendedLifetime(next) {}
    }

    @Test("A bridge request keeps update admission continuously through exec adoption")
    func continuousExecAdmission() throws {
        let f = try Fixture(); defer { f.remove() }
        let original = try AppUpdateAdmissionGate.acquireRequest(directoryURL: f.directory)
        let inherited = dup(try original.prepareForExec())
        guard inherited >= 3 else { throw CocoaError(.fileReadUnknown) }
        var ownsInherited = true
        defer { if ownsInherited { close(inherited) } }
        original.release() // Model exec closing the original process's normal descriptions.
        #expect(throws: AppUpdateAdmissionError.busy) {
            try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: f.directory)
        }
        let adopted = try AppBridgeRuntimeBootstrap.acquireStartupAdmission(
            inheritedDescriptor: String(inherited), directoryURL: f.directory
        )
        ownsInherited = false
        #expect(fcntl(inherited, F_GETFD) == -1)
        #expect(throws: AppUpdateAdmissionError.busy) {
            try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: f.directory)
        }
        // main releases this only after the final runtime inode lease exists.
        adopted.release()
        let update = try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: f.directory)
        try update.verifyForUpdate()
    }

    @Test("A direct copied launch cannot bypass active update admission")
    func copiedLaunchParticipatesInGate() throws {
        let f = try Fixture(); defer { f.remove() }
        let update = try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: f.directory)
        #expect(throws: AppUpdateAdmissionError.busy) {
            try AppBridgeRuntimeBootstrap.acquireStartupAdmission(inheritedDescriptor: nil, directoryURL: f.directory)
        }
        #expect(throws: AppUpdateAdmissionError.unavailable) { try update.prepareForExec() }
        try update.verifyForUpdate()
        update.release()
        let startup = try AppBridgeRuntimeBootstrap.acquireStartupAdmission(inheritedDescriptor: nil, directoryURL: f.directory)
        #expect(throws: AppUpdateAdmissionError.busy) {
            try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: f.directory)
        }
        startup.release()
    }

    @Test("Exec adoption preserves unrelated descriptors and cannot weaken an exclusive update")
    func untrustedExecDescriptor() throws {
        let f = try Fixture(); defer { f.remove() }
        let unrelatedURL = f.root.appendingPathComponent("unrelated")
        try Data().write(to: unrelatedURL)
        #expect(chmod(unrelatedURL.path, 0o600) == 0)
        let unrelated = open(unrelatedURL.path, O_RDWR | O_NOFOLLOW)
        guard unrelated >= 3 else { throw CocoaError(.fileReadUnknown) }
        defer { close(unrelated) }
        #expect(throws: AppUpdateAdmissionError.unavailable) {
            try AppUpdateAdmissionGate.adoptInheritedRequest(descriptor: unrelated, directoryURL: f.directory)
        }
        #expect(fcntl(unrelated, F_GETFD) >= 0)
        let update = try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: f.directory)
        let unlockedAlias = open(f.directory.appendingPathComponent("transition.lock").path, O_RDWR | O_NOFOLLOW)
        guard unlockedAlias >= 3 else { throw CocoaError(.fileReadUnknown) }
        defer { close(unlockedAlias) }
        #expect(throws: AppUpdateAdmissionError.busy) {
            try AppUpdateAdmissionGate.adoptInheritedRequest(descriptor: unlockedAlias, directoryURL: f.directory)
        }
        #expect(fcntl(unlockedAlias, F_GETFD) >= 0)
        try update.verifyForUpdate()
    }

    @Test("Shared admission cannot authorize replacement and inode replacement is detected")
    func changedLock() throws {
        let f = try Fixture(); defer { f.remove() }
        let request = try AppUpdateAdmissionGate.acquireRequest(directoryURL: f.directory)
        #expect(throws: AppUpdateAdmissionError.unavailable) { try request.verifyForUpdate() }
        request.release()
        let update = try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: f.directory)
        let file = f.directory.appendingPathComponent("transition.lock")
        try FileManager.default.moveItem(at: file, to: f.root.appendingPathComponent("old-lock"))
        try Data().write(to: file); #expect(chmod(file.path, 0o600) == 0)
        #expect(throws: AppUpdateAdmissionError.unavailable) { try update.verifyForUpdate() }
    }

    @Test("Symlinks, hardlinks and public admission files do not become transition authority")
    func unsafeLock() throws {
        let f = try Fixture(); defer { f.remove() }
        let marker = f.root.appendingPathComponent("untouched")
        try Data("keep".utf8).write(to: marker)
        let file = f.directory.appendingPathComponent("transition.lock")
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: marker)
        #expect(throws: AppUpdateAdmissionError.unavailable) {
            try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: f.directory)
        }
        #expect(try Data(contentsOf: marker) == Data("keep".utf8))
        try FileManager.default.removeItem(at: file)
        #expect(chmod(marker.path, 0o600) == 0)
        #expect(link(marker.path, file.path) == 0)
        #expect(throws: AppUpdateAdmissionError.unavailable) {
            try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: f.directory)
        }
        try FileManager.default.removeItem(at: file)
        try Data().write(to: file); #expect(chmod(file.path, 0o644) == 0)
        #expect(throws: AppUpdateAdmissionError.unavailable) {
            try AppUpdateAdmissionGate.acquireForUpdate(directoryURL: f.directory)
        }
    }

    @Test("Only long-lived client entrypoints move into the runtime store")
    func bootstrapModes() {
        for command in ["mcp", "claude-installed-launcher"] {
            #expect(AppBridgeRuntimeBootstrap.requiresDetachedRuntime(commandLine: ["coordinator", command]))
        }
        for command in ["pet", "service", "app-service", "update-helper", "hook", "claude-auto-connect", "claude-auto-launch", "runtime-identity"] {
            #expect(!AppBridgeRuntimeBootstrap.requiresDetachedRuntime(commandLine: ["coordinator", command]))
        }
        #expect(!AppBridgeRuntimeBootstrap.requiresDetachedRuntime(commandLine: []))
    }

    @Test("Active previous generations need the exact signed MCP request policy")
    func compatibility() throws {
        let current = "sha256:" + String(repeating: "a", count: 64)
        let old = "sha256:" + String(repeating: "b", count: 64)
        let other = "sha256:" + String(repeating: "c", count: 64)
        let requests = ["emit_decision", "session_start", "stop", "user_prompt_submit"]
        let candidate = OperationalRuntimeIdentitySnapshot(runtimeIdentity: current,
            compatiblePreviousRuntimes: [.init(runtimeIdentity: old, allowedRequestTypes: requests)])
        try AppUpdateTransitionPreflight.requireCompatibleRuntimes(candidate: candidate, activeIdentities: [old, current])
        #expect(throws: (any Error).self) {
            try AppUpdateTransitionPreflight.requireCompatibleRuntimes(candidate: candidate, activeIdentities: [other])
        }
        #expect(throws: (any Error).self) {
            try AppUpdateTransitionPreflight.requireCompatibleRuntimes(candidate: .init(runtimeIdentity: current,
                compatiblePreviousRuntimes: [.init(runtimeIdentity: old, allowedRequestTypes: ["emit_decision"])]),
                activeIdentities: [old])
        }
        #expect(candidate.allowedRequestTypes(forCompatibleIdentity: old)?.contains("permission_request") == false)
    }

    @Test("Unknown Claude evidence defers even if no running PID was found")
    func claudeReadiness() throws {
        try AppUpdateTransitionPreflight.requireClaudeReady(.init(status: .clear, outstandingUseCount: 0, referencedRuntimeIdentities: []))
        #expect(throws: (any Error).self) {
            try AppUpdateTransitionPreflight.requireClaudeReady(.init(status: .inUse, outstandingUseCount: 1, referencedRuntimeIdentities: []))
        }
        #expect(throws: AppUpdateTransitionError.unverified) {
            try AppUpdateTransitionPreflight.requireClaudeReady(.init(status: .unavailable, outstandingUseCount: nil, referencedRuntimeIdentities: []))
        }
    }

    @Test("Update preparation rechecks Claude evidence after prior-boot recovery", arguments: [false, true])
    func claudeReadinessAfterRecovery(newUsePresent: Bool) throws {
        var calls: [String] = []
        let operation = {
            try AppUpdateTransitionPreflight.recoverAndRequireClaudeReady(recover: {
                calls.append("recover"); return 2
            }, inspect: {
                calls.append("inspect")
                return .init(status: newUsePresent ? .inUse : .clear,
                    outstandingUseCount: newUsePresent ? 1 : 0, referencedRuntimeIdentities: [])
            })
        }
        if newUsePresent {
            #expect(throws: AppUpdateTransitionError.self) { try operation() }
        } else { try operation() }
        #expect(calls == ["recover", "inspect"])
    }

    @Test("Failed Claude recovery never falls through to an apparently clear inspection")
    func claudeRecoveryFailureBlocks() {
        var inspected = false
        #expect(throws: AppUpdateTransitionError.unverified) {
            try AppUpdateTransitionPreflight.recoverAndRequireClaudeReady(recover: {
                throw CoordinatorError("claude_runtime_payload_unavailable")
            }, inspect: {
                inspected = true
                return .init(status: .clear, outstandingUseCount: 0, referencedRuntimeIdentities: [])
            })
        }
        #expect(!inspected)
    }

    @Test("Readiness rejects ambiguous replies and pending delivery acknowledgments")
    func readinessReply() throws {
        var object: [String: Any] = ["schema_version": "1.0", "kind": "blabee_update_status", "ready": true,
            "pending_approvals": 0, "pending_deliveries": 0, "pending_cards": 0, "pending_queued_actions": 0,
            "pending_reconciliation": 0, "pending_claim_responses": 0, "pending_prompt_contexts": 0,
            "service_pid": 123, "service_parent_pid": 122]
        try AppUpdateServiceReadiness.parse(JSONSerialization.data(withJSONObject: object)).requireReady()
        object["pending_deliveries"] = 1
        #expect(throws: (any Error).self) {
            try AppUpdateServiceReadiness.parse(JSONSerialization.data(withJSONObject: object))
        }
        object["ready"] = false
        let waiting = try AppUpdateServiceReadiness.parse(JSONSerialization.data(withJSONObject: object))
        #expect(throws: (any Error).self) { try waiting.requireReady() }
        object["pending_deliveries"] = -1
        #expect(throws: (any Error).self) {
            try AppUpdateServiceReadiness.parse(JSONSerialization.data(withJSONObject: object))
        }
    }

    @Test("Only explicit normal shutdown can leave volatile prompt context behind")
    func confirmedShutdownReadiness() throws {
        var object: [String: Any] = ["schema_version": "1.0", "kind": "blabee_update_status", "ready": false,
            "pending_approvals": 0, "pending_deliveries": 0, "pending_cards": 0, "pending_queued_actions": 0,
            "pending_reconciliation": 0, "pending_claim_responses": 0, "pending_prompt_contexts": 1,
            "service_pid": 123, "service_parent_pid": 122]
        let promptOnly = try AppUpdateServiceReadiness.parse(JSONSerialization.data(withJSONObject: object))
        #expect(throws: AppUpdateTransitionError.self) { try promptOnly.requireReady() }
        try promptOnly.requireReady(policy: .userConfirmedSessionClosure)
        for counter in ["pending_approvals", "pending_deliveries", "pending_cards", "pending_queued_actions",
                        "pending_reconciliation", "pending_claim_responses"] {
            object[counter] = 1
            let pending = try AppUpdateServiceReadiness.parse(JSONSerialization.data(withJSONObject: object))
            #expect(throws: AppUpdateTransitionError.self) {
                try pending.requireReady(policy: .userConfirmedSessionClosure)
            }
            object[counter] = 0
        }
        // Consent never relaxes parsing or turns a contradictory reply into authority.
        object["ready"] = true
        #expect(throws: AppUpdateTransitionError.unverified) {
            try AppUpdateServiceReadiness.parse(JSONSerialization.data(withJSONObject: object))
                .requireReady(policy: .userConfirmedSessionClosure)
        }
    }

    @Test("User confirmation still requires every bridge runtime to close, including compatible ones")
    func confirmedShutdownRequiresNoRuntimes() throws {
        let current = "sha256:" + String(repeating: "a", count: 64)
        let old = "sha256:" + String(repeating: "b", count: 64)
        let candidate = OperationalRuntimeIdentitySnapshot(runtimeIdentity: current,
            compatiblePreviousRuntimes: [.init(runtimeIdentity: old,
                allowedRequestTypes: ["emit_decision", "session_start", "stop", "user_prompt_submit"])])
        try AppUpdateTransitionPreflight.requireRuntimeConnections(candidate: candidate,
            activeIdentities: [], policy: .userConfirmedSessionClosure)
        for identity in [current, old] {
            try AppUpdateTransitionPreflight.requireRuntimeConnections(candidate: candidate,
                activeIdentities: [identity], policy: .preserve)
            #expect(throws: AppUpdateTransitionError.self) {
                try AppUpdateTransitionPreflight.requireRuntimeConnections(candidate: candidate,
                    activeIdentities: [identity], policy: .userConfirmedSessionClosure)
            }
        }
    }

    @Test("The live status adapter retries only transport outages, never invalid identity or shape")
    func statusFailureClassification() throws {
        for code in ["operational_connect_failed", "operational_connect_timeout", "operational_connect_refused",
                     "operational_socket_unavailable",
                     "operational_response_timeout", "operational_transport_closed", "operational_transport_failed"] {
            #expect(throws: AppUpdateTransitionError.serviceUnavailable) {
                _ = try AppUpdateTransitionPreflight.serviceReadiness { throw CoordinatorError(code) }
            }
        }
        for code in ["operational_runtime_identity_mismatch", "operational_response_invalid",
                     "operational_peer_rejected", "operational_socket_unsafe", "operational_request_unknown"] {
            #expect(throws: AppUpdateTransitionError.unverified) {
                _ = try AppUpdateTransitionPreflight.serviceReadiness { throw CoordinatorError(code) }
            }
        }
        let malformedReplies: [[String: Any]] = [[:], ["schema_version": "1.0", "kind": "wrong"],
                                                ["ready": true, "pending_prompt_contexts": "zero"]]
        for malformed in malformedReplies {
            #expect(throws: AppUpdateTransitionError.unverified) {
                _ = try AppUpdateTransitionPreflight.serviceReadiness { malformed }
            }
        }
    }

    @Test("Keeping sessions open ignores outstanding Claude use records")
    func keepSessionsOpenIgnoresClaudeUses() throws {
        let identity = "sha256:" + String(repeating: "b", count: 64)
        let inUse = ClaudeRuntimePayloadUse.UpdateInspection(status: .inUse, outstandingUseCount: 13,
                                                             referencedRuntimeIdentities: [identity])
        var calls: [String] = []
        let observed = try AppUpdateTransitionPreflight.recoverAndRequireClaudeReadable(recover: {
            calls.append("recover"); return 2
        }, inspect: { calls.append("inspect"); return inUse })
        // Prior-boot recovery still runs first, and the count reaches the caller for display.
        #expect(calls == ["recover", "inspect"])
        #expect(observed == inUse)
        let clear = ClaudeRuntimePayloadUse.UpdateInspection(status: .clear, outstandingUseCount: 0,
                                                             referencedRuntimeIdentities: [])
        #expect(try AppUpdateTransitionPreflight.recoverAndRequireClaudeReadable(recover: { 0 }, inspect: { clear }) == clear)
        // The same evidence keeps blocking the two existing policies.
        #expect(throws: AppUpdateTransitionError.self) {
            try AppUpdateTransitionPreflight.recoverAndRequireClaudeReady(recover: { 0 }, inspect: { inUse })
        }

        // Real records in an isolated store: two connected windows, one of them orphaned.
        let fixture = try ClaudeRuntimePayloadFixture()
        defer { fixture.cleanup() }
        let store = fixture.storeRoot
        let prepared = try fixture.prepare()
        let owner = try ClaudeRuntimePayloadUse.begin(prepared: prepared, runtimeIdentity: identity, storeRootURL: store)
        var orphan: ClaudeRuntimePayloadUse? = try ClaudeRuntimePayloadUse.begin(prepared: prepared,
            runtimeIdentity: identity, storeRootURL: store)
        #expect(orphan != nil)
        orphan = nil
        let live = try AppUpdateTransitionPreflight.recoverAndRequireClaudeReadable(
            recover: { try ClaudeRuntimePayloadUse.recoverAfterRestart(storeRootURL: store) },
            inspect: { ClaudeRuntimePayloadUse.inspectForUpdate(storeRootURL: store) })
        #expect(live == .init(status: .inUse, outstandingUseCount: 2, referencedRuntimeIdentities: [identity]))
        // Reading for the update releases nothing.
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.appendingPathComponent("uses").path).count == 2)
        try owner.complete()
    }

    @Test("Keeping sessions open still defers when Claude use evidence is unreadable")
    func keepSessionsOpenDefersOnUnreadableClaudeEvidence() throws {
        let unavailable = ClaudeRuntimePayloadUse.UpdateInspection(status: .unavailable, outstandingUseCount: nil,
                                                                   referencedRuntimeIdentities: [])
        #expect(throws: AppUpdateTransitionError.unverified) {
            _ = try AppUpdateTransitionPreflight.recoverAndRequireClaudeReadable(recover: { 0 }, inspect: { unavailable })
        }
        // A failed recovery never falls through to an apparently readable inspection.
        var inspected = false
        #expect(throws: AppUpdateTransitionError.unverified) {
            _ = try AppUpdateTransitionPreflight.recoverAndRequireClaudeReadable(recover: {
                throw CoordinatorError("claude_runtime_unavailable")
            }, inspect: {
                inspected = true
                return .init(status: .inUse, outstandingUseCount: 1, referencedRuntimeIdentities: [])
            })
        }
        #expect(!inspected)
        // A reply that contradicts itself is not a count either.
        for contradictory in [
            ClaudeRuntimePayloadUse.UpdateInspection(status: .clear, outstandingUseCount: 1, referencedRuntimeIdentities: []),
            .init(status: .clear, outstandingUseCount: nil, referencedRuntimeIdentities: []),
            .init(status: .inUse, outstandingUseCount: nil, referencedRuntimeIdentities: []),
            .init(status: .inUse, outstandingUseCount: 0, referencedRuntimeIdentities: []),
        ] {
            #expect(throws: AppUpdateTransitionError.unverified) {
                _ = try AppUpdateTransitionPreflight.recoverAndRequireClaudeReadable(recover: { 0 }, inspect: { contradictory })
            }
        }

        // A real record that can no longer be read, with and without a working recovery step.
        let fixture = try ClaudeRuntimePayloadFixture()
        defer { fixture.cleanup() }
        let store = fixture.storeRoot
        let identity = "sha256:" + String(repeating: "b", count: 64)
        _ = try ClaudeRuntimePayloadUse.begin(prepared: fixture.prepare(), runtimeIdentity: identity, storeRootURL: store)
        let uses = store.appendingPathComponent("uses")
        let name = try #require(FileManager.default.contentsOfDirectory(atPath: uses.path).first)
        try Data("{}".utf8).write(to: uses.appendingPathComponent(name))
        #expect(throws: AppUpdateTransitionError.unverified) {
            _ = try AppUpdateTransitionPreflight.recoverAndRequireClaudeReadable(
                recover: { try ClaudeRuntimePayloadUse.recoverAfterRestart(storeRootURL: store) },
                inspect: { ClaudeRuntimePayloadUse.inspectForUpdate(storeRootURL: store) })
        }
        #expect(throws: AppUpdateTransitionError.unverified) {
            _ = try AppUpdateTransitionPreflight.recoverAndRequireClaudeReadable(
                recover: { 0 }, inspect: { ClaudeRuntimePayloadUse.inspectForUpdate(storeRootURL: store) })
        }
        #expect(FileManager.default.fileExists(atPath: uses.appendingPathComponent(name).path))
    }

    @Test("Keeping sessions open does not block on active runtimes, compatible or not")
    func keepSessionsOpenAllowsActiveRuntimes() throws {
        let current = "sha256:" + String(repeating: "a", count: 64)
        let old = "sha256:" + String(repeating: "b", count: 64)
        let other = "sha256:" + String(repeating: "c", count: 64)
        let candidate = OperationalRuntimeIdentitySnapshot(runtimeIdentity: current,
            compatiblePreviousRuntimes: [.init(runtimeIdentity: old,
                allowedRequestTypes: ["emit_decision", "session_start", "stop", "user_prompt_submit"])])
        let activeSets: [Set<String>] = [[], [current], [old], [other], [current, old, other]]
        for active in activeSets {
            try AppUpdateTransitionPreflight.requireRuntimeConnections(candidate: candidate,
                activeIdentities: active, policy: .keepSessionsOpen)
            for unverified in [0, 3] {
                // Under this policy only the inventory is read, and nothing it returns blocks.
                try AppUpdateTransitionPreflight.requireRuntimeStoreReady(candidate: candidate, policy: .keepSessionsOpen,
                    activeIdentities: {
                        Issue.record("Keeping sessions open must read the inventory, not the strict listing")
                        return []
                    }, inventory: { .init(activeIdentities: active, unverifiedEntryCount: unverified) })
            }
        }
        // The two existing policies still refuse the same connections.
        #expect(throws: AppUpdateTransitionError.self) {
            try AppUpdateTransitionPreflight.requireRuntimeConnections(candidate: candidate,
                activeIdentities: [other], policy: .preserve)
        }
        #expect(throws: AppUpdateTransitionError.self) {
            try AppUpdateTransitionPreflight.requireRuntimeConnections(candidate: candidate,
                activeIdentities: [old], policy: .userConfirmedSessionClosure)
        }
        for policy in [AppUpdateConnectionPolicy.preserve, .userConfirmedSessionClosure] {
            #expect(throws: AppUpdateTransitionError.self) {
                try AppUpdateTransitionPreflight.requireRuntimeStoreReady(candidate: candidate, policy: policy,
                    activeIdentities: { [other] }, inventory: {
                        Issue.record("The existing policies must keep using the strict listing")
                        return .init(activeIdentities: [], unverifiedEntryCount: 0)
                    })
            }
        }
    }

    @Test("Keeping sessions open waits for a starting runtime store and defers on a store-level failure")
    func keepSessionsOpenRuntimeStoreFailures() throws {
        let candidate = OperationalRuntimeIdentitySnapshot(
            runtimeIdentity: "sha256:" + String(repeating: "a", count: 64), compatiblePreviousRuntimes: [])
        func failure(_ policy: AppUpdateConnectionPolicy, _ code: String) -> AppUpdateTransitionError? {
            do {
                try AppUpdateTransitionPreflight.requireRuntimeStoreReady(candidate: candidate, policy: policy,
                    activeIdentities: { throw CoordinatorError(code) }, inventory: { throw CoordinatorError(code) })
                return nil
            } catch { return error as? AppUpdateTransitionError }
        }
        // Busy keeps the wording and the retry behaviour the other policies already have.
        let busy = try #require(failure(.keepSessionsOpen, "app_bridge_runtime_store_busy"))
        guard case .waiting = busy else {
            Issue.record("A starting connection must be a wait, got \(busy)")
            return
        }
        #expect(AppUpdateTransitionPreflight.isTransient(busy))
        #expect(busy == failure(.preserve, "app_bridge_runtime_store_busy"))
        #expect(busy == failure(.userConfirmedSessionClosure, "app_bridge_runtime_store_busy"))
        // Whatever else the inventory cannot establish postpones the update.
        for code in ["app_bridge_runtime_store_unverified", "app_bridge_runtime_staging_unverified", "anything_else"] {
            #expect(failure(.keepSessionsOpen, code) == .unverified)
        }
        #expect(throws: AppUpdateTransitionError.unverified) {
            try AppUpdateTransitionPreflight.requireRuntimeStoreReady(candidate: candidate, policy: .keepSessionsOpen,
                activeIdentities: { [] }, inventory: { throw CocoaError(.fileReadUnknown) })
        }
        // Unchanged mapping for the existing policies.
        for policy in [AppUpdateConnectionPolicy.preserve, .userConfirmedSessionClosure] {
            #expect(failure(policy, "app_bridge_runtime_store_unverified") == .unverified)
            guard case .reconnect = failure(policy, "app_bridge_runtime_staging_unverified") else {
                Issue.record("An unverified stage must stay a reconnect request for \(policy)")
                continue
            }
        }
    }

    @Test("Keeping sessions open still waits for a live managed Codex session")
    func keepSessionsOpenWaitsForManagedCodex() {
        let keeping = AppUpdateTransitionPreflight.liveManagedCodexSessionError(policy: .keepSessionsOpen)
        guard case .waiting = keeping else {
            Issue.record("A live managed Codex host must be a wait, got \(keeping)")
            return
        }
        #expect(AppUpdateTransitionPreflight.isTransient(keeping))
        #expect(keeping == AppUpdateTransitionPreflight.liveManagedCodexSessionError(policy: .userConfirmedSessionClosure))
        guard case .reconnect = AppUpdateTransitionPreflight.liveManagedCodexSessionError(policy: .preserve) else {
            Issue.record("The preserve policy must keep asking for a reconnect")
            return
        }
    }

    @Test("Keeping sessions open still waits for pending approvals, deliveries, queued actions, cards and reconciliation")
    func keepSessionsOpenWaitsForPendingWork() throws {
        for counter in ["pending_approvals", "pending_deliveries", "pending_cards", "pending_queued_actions",
                        "pending_reconciliation", "pending_claim_responses"] {
            for promptContexts in [0, 4] {
                let pending = try readiness([counter: 1, "pending_prompt_contexts": promptContexts])
                func failure(_ policy: AppUpdateConnectionPolicy) -> AppUpdateTransitionError? {
                    do { try pending.requireReady(policy: policy); return nil }
                    catch { return error as? AppUpdateTransitionError }
                }
                let keeping = try #require(failure(.keepSessionsOpen))
                guard case .waiting = keeping else {
                    Issue.record("\(counter) must be a wait, got \(keeping)")
                    continue
                }
                // A wait is retried without a deadline while the user acts on it,
                // and the wording is the one the closure policy already shows.
                #expect(AppUpdateTransitionPreflight.isTransient(keeping))
                #expect(keeping == failure(.userConfirmedSessionClosure))
            }
        }
        // The policy never relaxes parsing or turns a contradictory reply into authority.
        var contradictory = statusObject(["pending_cards": 1])
        contradictory["ready"] = true
        #expect(throws: AppUpdateTransitionError.unverified) {
            try AppUpdateServiceReadiness.parse(JSONSerialization.data(withJSONObject: contradictory))
                .requireReady(policy: .keepSessionsOpen)
        }
    }

    @Test("Keeping sessions open ignores in-flight Codex prompts")
    func keepSessionsOpenIgnoresPromptContexts() throws {
        for count in [1, 13] {
            let promptOnly = try readiness(["pending_prompt_contexts": count])
            #expect(!promptOnly.ready)
            try promptOnly.requireReady(policy: .keepSessionsOpen)
            // Unchanged: preserve waits on the turn, confirmed closure does not.
            #expect(throws: AppUpdateTransitionError.self) { try promptOnly.requireReady() }
            try promptOnly.requireReady(policy: .userConfirmedSessionClosure)
        }
        try readiness([:]).requireReady(policy: .keepSessionsOpen)
    }

    @Test("Open-session summary counts Claude connections and flags non-allowlisted or unverified runtimes")
    func openSessionSummary() throws {
        let current = "sha256:" + String(repeating: "a", count: 64)
        let old = "sha256:" + String(repeating: "b", count: 64)
        let partial = "sha256:" + String(repeating: "c", count: 64)
        let unlisted = "sha256:" + String(repeating: "d", count: 64)
        let candidate = OperationalRuntimeIdentitySnapshot(runtimeIdentity: current, compatiblePreviousRuntimes: [
            .init(runtimeIdentity: old, allowedRequestTypes: ["emit_decision", "session_start", "stop", "user_prompt_submit"]),
            .init(runtimeIdentity: partial, allowedRequestTypes: ["emit_decision", "session_start", "stop"]),
        ])
        func summary(claude: Int?, active: Set<String>, unverified: Int = 0) -> AppUpdateOpenSessionSummary {
            AppUpdateTransitionPreflight.openSessionSummary(candidate: candidate,
                claude: .init(status: claude == 0 ? .clear : .inUse, outstandingUseCount: claude,
                              referencedRuntimeIdentities: []),
                inventory: .init(activeIdentities: active, unverifiedEntryCount: unverified))
        }
        #expect(summary(claude: 0, active: []) == .init(claudeConnectionCount: 0, mayNeedReopenForCodex: false))
        #expect(summary(claude: 13, active: [current, old]) == .init(claudeConnectionCount: 13, mayNeedReopenForCodex: false))
        #expect(summary(claude: nil, active: []).claudeConnectionCount == 0)
        // Not listed by the new app, or listed without all four long-lived request types.
        #expect(summary(claude: 0, active: [unlisted]) == .init(claudeConnectionCount: 0, mayNeedReopenForCodex: true))
        #expect(summary(claude: 2, active: [current, old, partial]) == .init(claudeConnectionCount: 2, mayNeedReopenForCodex: true))
        // An entry that could not be verified may be such a runtime, so it is flagged too.
        #expect(summary(claude: 0, active: [], unverified: 1).mayNeedReopenForCodex)
        #expect(summary(claude: 0, active: [current, old], unverified: 2).mayNeedReopenForCodex)

        // The live variant refuses a candidate it cannot identify before it reads any store.
        let f = try Fixture(); defer { f.remove() }
        #expect(throws: AppUpdateTransitionError.unverified) {
            _ = try AppUpdateTransitionPreflight.openSessionSummary(
                candidateApplicationURL: f.root.appendingPathComponent("Missing.app"))
        }
    }

    private func statusObject(_ counts: [String: Int]) -> [String: Any] {
        var object: [String: Any] = ["schema_version": "1.0", "kind": "blabee_update_status",
            "pending_approvals": 0, "pending_deliveries": 0, "pending_cards": 0, "pending_queued_actions": 0,
            "pending_reconciliation": 0, "pending_claim_responses": 0, "pending_prompt_contexts": 0,
            "service_pid": 123, "service_parent_pid": 122]
        for (key, value) in counts { object[key] = value }
        object["ready"] = counts.values.allSatisfy { $0 == 0 }
        return object
    }

    private func readiness(_ counts: [String: Int]) throws -> AppUpdateServiceReadiness {
        try AppUpdateServiceReadiness.parse(JSONSerialization.data(withJSONObject: statusObject(counts)))
    }

    private actor ConcurrentStart {
        let participants: Int
        var waiting: [CheckedContinuation<Void, Never>] = []
        init(participants: Int) { self.participants = participants }
        func wait() async {
            await withCheckedContinuation { continuation in
                waiting.append(continuation)
                if waiting.count == participants {
                    for continuation in waiting { continuation.resume() }
                    waiting.removeAll()
                }
            }
        }
    }

    private struct Fixture {
        let root: URL, directory: URL
        init() throws {
            let base = try #require(AppUpdateRuntimeCopy.physicalPath(FileManager.default.temporaryDirectory))
            root = URL(fileURLWithPath: base).appendingPathComponent("blabee-update-admission-test-" + UUID().uuidString)
            directory = root.appendingPathComponent("admission")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}
