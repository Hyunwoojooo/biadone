import CoordinatorSwift
import Darwin
import Dispatch
import Foundation
import Testing
@testable import BlabeeCoordinator

@Suite("Persistent Claude payload admission", .serialized)
struct ClaudeRuntimePayloadUseTests {
    private let identity = "sha256:" + String(repeating: "a", count: 64)

    @Test("Missing-store inspection is read-only and installation retains admission until release")
    func missingStoreAndGuard() throws {
        let fixture = try ClaudeRuntimePayloadFixture()
        defer { fixture.cleanup() }
        #expect(ClaudeRuntimePayloadUse.inspect(storeRootURL: fixture.storeRoot) == .clear)
        #expect(ClaudeRuntimePayloadUse.inspectForUpdate(storeRootURL: fixture.storeRoot) ==
            .init(status: .clear, outstandingUseCount: 0, referencedRuntimeIdentities: []))
        #expect(!FileManager.default.fileExists(atPath: fixture.storeRoot.path))
        let guardToken = try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: fixture.storeRoot)
        #expect(ClaudeRuntimePayloadUse.inspect(storeRootURL: fixture.storeRoot) == .unavailable)
        #expect(ClaudeRuntimePayloadUse.inspectForUpdate(storeRootURL: fixture.storeRoot) ==
            .init(status: .unavailable, outstandingUseCount: nil, referencedRuntimeIdentities: []))
        #expect(throws: CoordinatorError("claude_runtime_unavailable")) {
            try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: fixture.storeRoot)
        }
        guardToken.release()
        #expect(ClaudeRuntimePayloadUse.inspect(storeRootURL: fixture.storeRoot) == .clear)
    }

    @Test("Only explicit completion releases one use; losing an owner object leaves persistent evidence")
    func persistentUses() throws {
        let fixture = try ClaudeRuntimePayloadFixture()
        defer { fixture.cleanup() }
        let prepared = try fixture.prepare()
        let first = try ClaudeRuntimePayloadUse.begin(prepared: prepared, runtimeIdentity: identity, storeRootURL: fixture.storeRoot)
        var orphan: ClaudeRuntimePayloadUse? = try ClaudeRuntimePayloadUse.begin(prepared: prepared, runtimeIdentity: identity,
                                                                               storeRootURL: fixture.storeRoot)
        #expect(orphan != nil)
        try first.complete()
        try first.complete()
        orphan = nil
        #expect(ClaudeRuntimePayloadUse.inspect(storeRootURL: fixture.storeRoot) == .inUse)
        #expect(throws: CoordinatorError("claude_runtime_in_use")) {
            try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: fixture.storeRoot)
        }
        #expect(FileManager.default.fileExists(atPath: prepared.nodeExecutable.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.storeRoot.appendingPathComponent("uses").path).count == 1)
    }

    @Test("Update inspection retains every referenced generation and counts unreleased evidence, not processes")
    func updateInspectionRetainsGenerations() throws {
        let fixture = try ClaudeRuntimePayloadFixture()
        defer { fixture.cleanup() }
        let prepared = try fixture.prepare()
        let newerIdentity = "sha256:" + String(repeating: "b", count: 64)
        let first = try ClaudeRuntimePayloadUse.begin(prepared: prepared, runtimeIdentity: identity,
                                                      storeRootURL: fixture.storeRoot)
        let second = try ClaudeRuntimePayloadUse.begin(prepared: prepared, runtimeIdentity: newerIdentity,
                                                       storeRootURL: fixture.storeRoot)
        var unknown: ClaudeRuntimePayloadUse? = try ClaudeRuntimePayloadUse.begin(prepared: prepared,
            runtimeIdentity: identity, storeRootURL: fixture.storeRoot)
        #expect(unknown != nil)
        unknown = nil
        let inspection = ClaudeRuntimePayloadUse.inspectForUpdate(storeRootURL: fixture.storeRoot)
        #expect(inspection.status == .inUse)
        #expect(inspection.outstandingUseCount == 3)
        #expect(inspection.referencedRuntimeIdentities == [identity, newerIdentity])
        #expect(throws: CoordinatorError("claude_runtime_in_use")) {
            try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: fixture.storeRoot)
        }
        try first.complete()
        try second.complete()
        // Losing the owner object is no evidence of child exit, including
        // after its native executable has moved to the detached runtime store.
        #expect(ClaudeRuntimePayloadUse.inspectForUpdate(storeRootURL: fixture.storeRoot) ==
            .init(status: .inUse, outstandingUseCount: 1, referencedRuntimeIdentities: [identity]))
    }

    @Test("A normally reaped/no-spawn completion leaves the payload and permits installation")
    func completedUse() throws {
        let fixture = try ClaudeRuntimePayloadFixture()
        defer { fixture.cleanup() }
        let prepared = try fixture.prepare()
        let use = try ClaudeRuntimePayloadUse.begin(prepared: prepared, runtimeIdentity: identity, storeRootURL: fixture.storeRoot)
        let uses = fixture.storeRoot.appendingPathComponent("uses")
        let names = try FileManager.default.contentsOfDirectory(atPath: uses.path)
        let record = try StrictJSONTransport.object(from: Data(contentsOf: uses.appendingPathComponent(try #require(names.first))))
        #expect(Set(record.keys) == ["schema_version", "use_id", "payload_digest", "runtime_identity", "boot_session_id"])
        #expect(record["schema_version"] as? String == "blabee.claude-runtime-use.v2")
        #expect(record["runtime_identity"] as? String == identity)
        try use.complete()
        #expect(ClaudeRuntimePayloadUse.inspect(storeRootURL: fixture.storeRoot) == .clear)
        let guardToken = try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: fixture.storeRoot)
        defer { guardToken.release() }
        #expect(throws: (any Error).self) {
            try ClaudeRuntimePayloadUse.begin(prepared: prepared, runtimeIdentity: identity, storeRootURL: fixture.storeRoot)
        }
        #expect(FileManager.default.fileExists(atPath: prepared.rootURL.path))
    }

    @Test("Invalid or unknown records prevent installation and cannot be removed by a use token",
           arguments: ["corrupt", "unknown", "symlink", "hardlink", "mode", "rebound"])
    func invalidUseRecord(kind: String) throws {
        let fixture = try ClaudeRuntimePayloadFixture()
        defer { fixture.cleanup() }
        let use = try ClaudeRuntimePayloadUse.begin(prepared: fixture.prepare(), runtimeIdentity: identity, storeRootURL: fixture.storeRoot)
        let uses = fixture.storeRoot.appendingPathComponent("uses")
        let existingNames = try FileManager.default.contentsOfDirectory(atPath: uses.path)
        let name = try #require(existingNames.first)
        let path = uses.appendingPathComponent(name)
        switch kind {
        case "corrupt": try Data("{}".utf8).write(to: path)
        case "unknown": try Data().write(to: uses.appendingPathComponent(".registering-interrupted"))
        case "symlink":
            let outside = fixture.container.appendingPathComponent("outside-record")
            try FileManager.default.moveItem(at: path, to: outside)
            try FileManager.default.createSymbolicLink(at: path, withDestinationURL: outside)
        case "hardlink": #expect(link(path.path, fixture.container.appendingPathComponent("record-link").path) == 0)
        case "mode": #expect(chmod(path.path, 0o644) == 0)
        default:
            var record = try StrictJSONTransport.object(from: Data(contentsOf: path))
            record["runtime_identity"] = "sha256:" + String(repeating: "b", count: 64)
            try StrictJSONTransport.data(forJSONObject: record).write(to: path)
            #expect(chmod(path.path, 0o600) == 0)
        }
        #expect(ClaudeRuntimePayloadUse.inspect(storeRootURL: fixture.storeRoot) == (kind == "rebound" ? .inUse : .unavailable))
        if kind != "rebound" {
            let inspection = ClaudeRuntimePayloadUse.inspectForUpdate(storeRootURL: fixture.storeRoot)
            #expect(inspection.status == .unavailable)
            #expect(inspection.outstandingUseCount == nil)
            #expect(inspection.referencedRuntimeIdentities.isEmpty)
        }
        #expect(throws: (any Error).self) { try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: fixture.storeRoot) }
        if kind == "unknown" {
            // An unrelated interrupted registration cannot suppress positive
            // no-child/reaped completion of this owner's exact record.
            try use.complete()
            #expect(!FileManager.default.fileExists(atPath: path.path))
            #expect(ClaudeRuntimePayloadUse.inspect(storeRootURL: fixture.storeRoot) == .unavailable)
        } else {
            #expect(throws: (any Error).self) { try use.complete() }
            #expect(FileManager.default.fileExists(atPath: path.path))
        }
    }

    @Test("Installation guard allowing outstanding uses tolerates records and still excludes new launches")
    func installationGuardAllowingOutstandingUses() throws {
        let fixture = try ClaudeRuntimePayloadFixture()
        defer { fixture.cleanup() }
        let store = fixture.storeRoot
        let prepared = try fixture.prepare()
        let first = try ClaudeRuntimePayloadUse.begin(prepared: prepared, runtimeIdentity: identity, storeRootURL: store)
        var orphan: ClaudeRuntimePayloadUse? = try ClaudeRuntimePayloadUse.begin(prepared: prepared, runtimeIdentity: identity,
                                                                               storeRootURL: store)
        #expect(orphan != nil)
        orphan = nil
        let uses = store.appendingPathComponent("uses")
        let recorded = try Set(FileManager.default.contentsOfDirectory(atPath: uses.path))
        #expect(recorded.count == 2)
        // The default guard, which runtime-copy cleanup relies on, still refuses any record.
        #expect(throws: CoordinatorError("claude_runtime_in_use")) {
            try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: store)
        }
        #expect(throws: CoordinatorError("claude_runtime_in_use")) {
            try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: store, allowingOutstandingUses: false)
        }
        #expect(try probeClaudeAdmission(store) == 0)

        let guardToken = try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: store, allowingOutstandingUses: true)
        defer { guardToken.release() }
        // The admission is exclusive for as long as the guard lives: no new
        // launch, no second installer, no reader, from this or another process.
        #expect(throws: (any Error).self) {
            try ClaudeRuntimePayloadUse.begin(prepared: prepared, runtimeIdentity: identity, storeRootURL: store)
        }
        #expect(throws: (any Error).self) {
            try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: store, allowingOutstandingUses: true)
        }
        #expect(ClaudeRuntimePayloadUse.inspect(storeRootURL: store) == .unavailable)
        #expect(try probeClaudeAdmission(store) == 19)
        // Accepting the records is not releasing them.
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: uses.path)) == recorded)
        guardToken.release()
        #expect(try probeClaudeAdmission(store) == 0)
        #expect(ClaudeRuntimePayloadUse.inspectForUpdate(storeRootURL: store) ==
            .init(status: .inUse, outstandingUseCount: 2, referencedRuntimeIdentities: [identity]))
        #expect(throws: CoordinatorError("claude_runtime_in_use")) {
            try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: store)
        }
        try first.complete()
        #expect(try FileManager.default.contentsOfDirectory(atPath: uses.path).count == 1)

        // Prior-boot recovery still runs under the relaxed guard, and only on a proven later boot.
        let bootA = "11111111-1111-4111-8111-111111111111", bootB = "22222222-2222-4222-8222-222222222222"
        let restarted = try ClaudeRuntimePayloadFixture()
        defer { restarted.cleanup() }
        _ = try ClaudeRuntimePayloadUse.begin(prepared: restarted.prepare(), runtimeIdentity: identity,
            storeRootURL: restarted.storeRoot, bootSessionID: { bootA })
        let restartedUses = restarted.storeRoot.appendingPathComponent("uses")
        try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: restarted.storeRoot, bootSessionID: { bootA },
            allowingOutstandingUses: true).release()
        #expect(try FileManager.default.contentsOfDirectory(atPath: restartedUses.path).count == 1)
        try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: restarted.storeRoot, bootSessionID: { bootB },
            allowingOutstandingUses: true).release()
        #expect(try FileManager.default.contentsOfDirectory(atPath: restartedUses.path).isEmpty)
    }

    @Test("Installation guard allowing outstanding uses still fails on a malformed record",
          arguments: ["corrupt", "unknown", "partial", "symlink", "hardlink", "mode"])
    func installationGuardAllowingOutstandingUsesRejectsMalformedRecord(kind: String) throws {
        let fixture = try ClaudeRuntimePayloadFixture()
        defer { fixture.cleanup() }
        let store = fixture.storeRoot
        _ = try ClaudeRuntimePayloadUse.begin(prepared: fixture.prepare(), runtimeIdentity: identity, storeRootURL: store)
        let uses = store.appendingPathComponent("uses")
        let name = try #require(FileManager.default.contentsOfDirectory(atPath: uses.path).first)
        let path = uses.appendingPathComponent(name)
        // The intact record alone is accepted.
        try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: store, allowingOutstandingUses: true).release()
        let original = try Data(contentsOf: path)
        switch kind {
        case "corrupt": try Data("{}".utf8).write(to: path)
        case "unknown": try Data().write(to: uses.appendingPathComponent(".registering-interrupted"))
        case "partial":
            // A registration interrupted before publication is not a readable record.
            let partial = uses.appendingPathComponent(".registering-" + UUID().uuidString.lowercased())
            try Data("{\"schema_version\":".utf8).write(to: partial)
            #expect(chmod(partial.path, 0o600) == 0)
        case "symlink":
            let outside = fixture.container.appendingPathComponent("outside-record")
            try FileManager.default.moveItem(at: path, to: outside)
            try FileManager.default.createSymbolicLink(at: path, withDestinationURL: outside)
        case "hardlink": #expect(link(path.path, fixture.container.appendingPathComponent("record-link").path) == 0)
        default: #expect(chmod(path.path, 0o644) == 0)
        }
        // Unreadable evidence is refused as unavailable, not as "in use", and
        // the failed attempt leaves neither a held lock nor a changed record.
        #expect(throws: CoordinatorError("claude_runtime_unavailable")) {
            try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: store, allowingOutstandingUses: true)
        }
        #expect(try probeClaudeAdmission(store) == 0)
        #expect(ClaudeRuntimePayloadUse.inspect(storeRootURL: store) == .unavailable)
        if kind == "unknown" || kind == "partial" || kind == "hardlink" || kind == "mode" {
            #expect(try Data(contentsOf: path) == original)
        }
    }

    @Test("Concurrent begin and installation have one winner and no admission gap")
    func simultaneousAdmission() throws {
        let fixture = try ClaudeRuntimePayloadFixture()
        defer { fixture.cleanup() }
        let prepared = try fixture.prepare()
        let results = ClaudeUseRaceResults()
        let start = DispatchSemaphore(value: 0), done = DispatchGroup()
        let runtimeIdentity = identity
        for installation in [false, true] {
            done.enter()
            DispatchQueue.global().async {
                defer { done.leave() }
                guard start.wait(timeout: .now() + 5) == .success else { return }
                do {
                    if installation { results.add(try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: fixture.storeRoot)) }
                    else { results.add(try ClaudeRuntimePayloadUse.begin(prepared: prepared, runtimeIdentity: runtimeIdentity, storeRootURL: fixture.storeRoot)) }
                } catch { results.failed() }
            }
        }
        defer { start.signal(); start.signal(); results.cleanup() }
        start.signal(); start.signal()
        try #require(done.wait(timeout: .now() + 5) == .success)
        #expect(results.successes == 1 && results.failures == 1)
    }

    @Test("The admission flock excludes a separate process and releases only with its guard")
    func crossProcessAdmission() throws {
        let fixture = try ClaudeRuntimePayloadFixture()
        defer { fixture.cleanup() }
        let guardToken = try ClaudeRuntimePayloadUse.acquireInstallationGuard(storeRootURL: fixture.storeRoot)
        defer { guardToken.release() }
        #expect(try probeClaudeAdmission(fixture.storeRoot) == 19)
        guardToken.release()
        #expect(try probeClaudeAdmission(fixture.storeRoot) == 0)
    }

    @Test("Known completion waits through transient admission contention without deleting uncertain evidence")
    func completionContention() throws {
        let fixture = try ClaudeRuntimePayloadFixture()
        defer { fixture.cleanup() }
        let use = try ClaudeRuntimePayloadUse.begin(prepared: fixture.prepare(), runtimeIdentity: identity, storeRootURL: fixture.storeRoot)
        let held = try ClaudePayloadAdmission.acquire(rootURL: fixture.storeRoot, create: false)
        defer { held.release() }
        let completed = DispatchSemaphore(value: 0)
        let result = ClaudeCompletionResult()
        DispatchQueue.global().async {
            do { try use.complete(); result.markSuccess() } catch { result.markFailure() }
            completed.signal()
        }
        defer { held.release(); _ = completed.wait(timeout: .now() + 6) }
        #expect(completed.wait(timeout: .now() + .milliseconds(100)) == .timedOut)
        held.release()
        try #require(completed.wait(timeout: .now() + 6) == .success)
        #expect(result.succeeded && !result.failed)
        #expect(ClaudeRuntimePayloadUse.inspect(storeRootURL: fixture.storeRoot) == .clear)
        // Restore the semaphore permit consumed above for unconditional cleanup.
        completed.signal()
    }

    @Test("Full record capacity rejects admission before writing and keeps existing completion usable")
    func fullCapacity() throws {
        let fixture = try ClaudeRuntimePayloadFixture()
        defer { fixture.cleanup() }
        let prepared = try fixture.prepare()
        let owner = try ClaudeRuntimePayloadUse.begin(prepared: prepared, runtimeIdentity: identity, storeRootURL: fixture.storeRoot)
        let uses = fixture.storeRoot.appendingPathComponent("uses")
        for _ in 1..<ClaudeRuntimePayloadUse.maximumUseRecords {
            let id = UUID().uuidString.lowercased()
            let data = try StrictJSONTransport.data(forJSONObject: ["schema_version": "blabee.claude-runtime-use.v1",
                "use_id": id, "payload_digest": prepared.digest, "runtime_identity": identity])
            let path = uses.appendingPathComponent(id + ".json")
            try data.write(to: path)
            try #require(chmod(path.path, 0o600) == 0)
        }
        #expect(throws: CoordinatorError("claude_runtime_unavailable")) {
            try ClaudeRuntimePayloadUse.begin(prepared: prepared, runtimeIdentity: identity, storeRootURL: fixture.storeRoot)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: uses.path).count == ClaudeRuntimePayloadUse.maximumUseRecords)
        try owner.complete()
        #expect(try FileManager.default.contentsOfDirectory(atPath: uses.path).count == ClaudeRuntimePayloadUse.maximumUseRecords - 1)
        #expect(ClaudeRuntimePayloadUse.inspect(storeRootURL: fixture.storeRoot) == .inUse)
    }
}

private final class ClaudeCompletionResult: @unchecked Sendable {
    private let lock = NSLock()
    private var success = false, failure = false
    func markSuccess() { lock.withLock { success = true } }
    func markFailure() { lock.withLock { failure = true } }
    var succeeded: Bool { lock.withLock { success } }
    var failed: Bool { lock.withLock { failure } }
}

private final class ClaudeUseRaceResults: @unchecked Sendable {
    private let lock = NSLock()
    private var uses: [ClaudeRuntimePayloadUse] = []
    private var guards: [ClaudeRuntimePayloadUse.InstallationGuard] = []
    private var errors = 0
    func add(_ value: ClaudeRuntimePayloadUse) { lock.withLock { uses.append(value) } }
    func add(_ value: ClaudeRuntimePayloadUse.InstallationGuard) { lock.withLock { guards.append(value) } }
    func failed() { lock.withLock { errors += 1 } }
    var successes: Int { lock.withLock { uses.count + guards.count } }
    var failures: Int { lock.withLock { errors } }
    func cleanup() { lock.withLock { guards.forEach { $0.release() }; uses.forEach { try? $0.complete() } } }
}

private func probeClaudeAdmission(_ root: URL) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    process.arguments = ["-e", "use Fcntl qw(:DEFAULT :flock); sysopen(my $f,$ARGV[0],O_RDWR) or exit 20; exit(flock($f,LOCK_EX|LOCK_NB) ? 0 : 19);",
                         root.appendingPathComponent("admission.lock").path]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    let deadline = ContinuousClock.now + .seconds(3)
    while process.isRunning {
        guard ContinuousClock.now < deadline else { throw CoordinatorError("claude_payload_fixture_timeout") }
        usleep(10_000)
    }
    return process.terminationStatus
}
