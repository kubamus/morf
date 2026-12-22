import Foundation
import XCTest
@testable import MorfCore

/// Stands in for macOS. Time only moves when the worker sleeps or a test advances it.
private final class FakeSystem: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var flags: [LidSleepFlag: Bool] = [.sleepDisabled: false, .lidClosed: false, .lidCausesSleep: true]
    private var time: TimeInterval = 1000
    private var log: [String] = []
    private var installs = 0

    /// Replaces the default "succeed and update the registry" write.
    var onWrite: ((Bool) throws -> LidSleepCommandOutput)?
    var onList: (() -> Void)?
    var onSleepNow: (() throws -> LidSleepCommandOutput)?
    var onWait: (() -> Void)?

    subscript(flag: LidSleepFlag) -> Bool? {
        get { lock.withLock { flags[flag] } }
        set { lock.withLock { flags[flag] = newValue } }
    }

    var commands: [String] { lock.withLock { log } }
    var installCount: Int { lock.withLock { installs } }
    func advance(_ seconds: TimeInterval) { lock.withLock { time += seconds } }
    private func record(_ entry: String) { lock.withLock { log.append(entry) } }

    var system: LidSleepSystem {
        LidSleepSystem(
            readFlag: { self[$0] },
            run: { path, arguments, timeout in
                if arguments == ["sleepnow"] {
                    XCTAssertEqual(path, "/usr/bin/pmset")
                    XCTAssertNotNil(timeout)
                    self.record("sleepnow")
                    return try self.onSleepNow?() ?? LidSleepCommandOutput(status: 0)
                }
                XCTAssertEqual(path, "/usr/bin/sudo")
                if arguments.contains("-l") {
                    XCTAssertNotNil(timeout)
                    self.onList?()
                    return LidSleepCommandOutput(status: 0)
                }
                XCTAssertNil(timeout, "A write must be waited on until it exits")
                let value = arguments.last == "1"
                self.record("begin \(value ? 1 : 0)")
                defer { self.record("end \(value ? 1 : 0)") }
                if let onWrite = self.onWrite { return try onWrite(value) }
                self[.sleepDisabled] = value
                return LidSleepCommandOutput(status: 0)
            },
            ruleExists: { true },
            installRule: {
                self.lock.withLock { self.installs += 1 }
                return .installed
            },
            now: { self.lock.withLock { self.time } },
            sleep: {
                self.advance($0)
                self.onWait?()
            }
        )
    }
}

final class LidSleepWorkerTests: XCTestCase {
    private struct LaunchError: Error {}
    private static let refused = LidSleepCommandOutput(status: 1, errorText: "sudo: a password is required")
    private static let enableLog = ["begin 1", "end 1"]
    private static let disableLog = ["begin 0", "end 0"]

    private var directory: URL!
    private var marker: LidSleepMarker!
    private var fake: FakeSystem!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        marker = LidSleepMarker(url: directory.appendingPathComponent("owned"))
        fake = FakeSystem()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeWorker() -> LidSleepWorker {
        LidSleepWorker(system: fake.system, marker: marker)
    }

    private func reconcile(_ worker: LidSleepWorker, desired: Bool) async -> LidSleepWorker.Result {
        worker.setDesired(desired)
        let (attempted, result) = await worker.reconcile()
        XCTAssertEqual(attempted, desired)
        return result
    }

    private func assertFailed(_ result: LidSleepWorker.Result, line: UInt = #line) {
        guard case .failed = result else { return XCTFail("Expected failure, got \(result)", line: line) }
    }

    private func assertSleepFailed(_ result: LidSleepWorker.Result, line: UInt = #line) {
        guard case .sleepFailed = result else { return XCTFail("Expected sleep failure, got \(result)", line: line) }
    }

    func testEnableThenDisable() async {
        let worker = makeWorker()
        let marker = self.marker!
        let fake = self.fake!
        fake.onWrite = { value in
            XCTAssertTrue(marker.exists, "The marker must exist during every write")
            fake[.sleepDisabled] = value
            return LidSleepCommandOutput(status: 0)
        }
        let enabled = await reconcile(worker, desired: true)
        XCTAssertEqual(enabled, .ok)
        XCTAssertTrue(marker.exists)
        let disabled = await reconcile(worker, desired: false)
        XCTAssertEqual(disabled, .ok)
        XCTAssertFalse(marker.exists)
        XCTAssertEqual(fake.commands, Self.enableLog + Self.disableLog) // Lid open: no sleepnow.
    }

    // MARK: Unknown registry reads

    func testUnknownStateBeforePlanningChangesNothing() async throws {
        fake[.sleepDisabled] = nil
        let fresh = makeWorker()
        assertFailed(await reconcile(fresh, desired: true))
        XCTAssertFalse(marker.exists)

        try marker.set()
        let recovering = makeWorker()
        fake.advance(LidSleepWorker.markerHold + 1)
        assertFailed(await reconcile(recovering, desired: false))
        XCTAssertTrue(marker.exists)
        XCTAssertEqual(fake.commands, [])
    }

    func testUnknownStateJustBeforeEnablingChangesNothing() async {
        let worker = makeWorker()
        fake.onList = { [fake] in fake![.sleepDisabled] = nil }
        assertFailed(await reconcile(worker, desired: true))
        XCTAssertFalse(marker.exists)
        XCTAssertEqual(fake.commands, [])
    }

    func testUnknownStateWhileConfirmingIsNotConfirmation() async {
        let worker = makeWorker()
        _ = await reconcile(worker, desired: true)
        fake.onWrite = { [fake] _ in
            fake![.sleepDisabled] = nil
            return LidSleepCommandOutput(status: 0)
        }
        assertFailed(await reconcile(worker, desired: false))
        XCTAssertTrue(marker.exists)
        XCTAssertFalse(fake.commands.contains("sleepnow"))
    }

    // MARK: Ownership

    func testFailedEnableClearsOnlyAFreshMarker() async throws {
        let failures: [() throws -> LidSleepCommandOutput] = [
            { LidSleepCommandOutput(status: 1, errorText: "nope") },
            { throw LaunchError() },
        ]
        for failure in failures {
            fake.onWrite = { _ in try failure() }
            try marker.clear()
            assertFailed(await reconcile(makeWorker(), desired: true))
            XCTAssertFalse(marker.exists)

            try marker.set()
            assertFailed(await reconcile(makeWorker(), desired: true))
            XCTAssertTrue(marker.exists)
        }
    }

    func testFailedEnableKeepsMarkerWhenStateIsNotOff() async throws {
        for state: Bool? in [true, nil] {
            try marker.clear()
            fake[.sleepDisabled] = false
            fake.onWrite = { [fake] _ in
                fake![.sleepDisabled] = state
                return LidSleepCommandOutput(status: 1)
            }
            assertFailed(await reconcile(makeWorker(), desired: true))
            XCTAssertTrue(marker.exists)
        }
    }

    func testUserOverrideDuringPermissionCheckIsNotClaimed() async {
        let worker = makeWorker()
        fake.onList = { [fake] in fake![.sleepDisabled] = true }
        let enabled = await reconcile(worker, desired: true)
        XCTAssertEqual(enabled, .ok)
        XCTAssertFalse(marker.exists)
        let disabled = await reconcile(worker, desired: false)
        XCTAssertEqual(disabled, .ok)
        XCTAssertEqual(fake.commands, [])
        XCTAssertEqual(fake[.sleepDisabled], true)
    }

    // MARK: Ordering

    func testDelayedWriteFinishesBeforeReversedTargetInBothDirections() async throws {
        for first in [true, false] {
            fake = FakeSystem()
            try marker.clear()
            let fake = self.fake!
            let worker = makeWorker()
            if !first { _ = await reconcile(worker, desired: true) }
            let setup = fake.commands.count

            let started = expectation(description: "write started")
            let release = DispatchSemaphore(value: 0)
            fake.onWrite = { value in
                if value == first {
                    started.fulfill()
                    release.wait()
                }
                fake[.sleepDisabled] = value
                return LidSleepCommandOutput(status: 0)
            }
            worker.setDesired(first)
            async let slow = worker.reconcile()
            await fulfillment(of: [started], timeout: 5)
            worker.setDesired(!first)
            async let reversed = worker.reconcile()
            XCTAssertEqual(fake.commands.count, setup + 1)
            release.signal()
            let results = await [slow, reversed]
            XCTAssertEqual(results.map(\.result), [.ok, .ok])

            let logs = first ? Self.enableLog + Self.disableLog : Self.disableLog + Self.enableLog
            XCTAssertEqual(Array(fake.commands.dropFirst(setup)), logs)
            XCTAssertEqual(fake[.sleepDisabled], !first)
            XCTAssertEqual(marker.exists, !first)
        }
    }

    func testEnableIsConfirmedBeforeItIsUndoneWhenRegistryLags() async {
        let fake = self.fake!
        let worker = makeWorker()
        fake.onWrite = { value in
            if value {
                worker.setDesired(false)
                fake.onWait = { fake[.sleepDisabled] = true }
            } else {
                fake.onWait = nil
                fake[.sleepDisabled] = false
            }
            return LidSleepCommandOutput(status: 0)
        }
        _ = await reconcile(worker, desired: true)
        XCTAssertTrue(marker.exists)
        let restored = await worker.reconcile()
        XCTAssertEqual(restored.result, .ok)
        XCTAssertEqual(fake[.sleepDisabled], false)
        XCTAssertFalse(marker.exists)
    }

    func testUnconfirmedEnableHoldsMarkerAndUndoesALateChange() async {
        let worker = makeWorker()
        fake.onWrite = { _ in LidSleepCommandOutput(status: 0) }
        assertFailed(await reconcile(worker, desired: true))
        guard case .recheck = await reconcile(worker, desired: false) else { return XCTFail("Expected a re-check") }
        XCTAssertTrue(marker.exists)

        fake[.sleepDisabled] = true
        fake.onWrite = nil
        fake.advance(LidSleepWorker.markerHold)
        let restored = await reconcile(worker, desired: false)
        XCTAssertEqual(restored, .ok)
        XCTAssertEqual(fake[.sleepDisabled], false)
        XCTAssertFalse(marker.exists)
    }

    func testCloseWithWriteInFlightKeepsMarkerThenRestores() async {
        let fake = self.fake!
        let worker = makeWorker()
        let started = expectation(description: "write started")
        let release = DispatchSemaphore(value: 0)
        fake.onWrite = { value in
            if value {
                started.fulfill()
                release.wait()
            }
            fake[.sleepDisabled] = value
            return LidSleepCommandOutput(status: 0)
        }
        worker.setDesired(true)
        async let enable = worker.reconcile()
        await fulfillment(of: [started], timeout: 5)
        XCTAssertFalse(worker.closeAndRestore(timeout: 0.05))
        XCTAssertTrue(marker.exists)
        worker.setDesired(true) // Ignored after closing.

        release.signal()
        _ = await enable
        _ = await worker.reconcile() // Runs after the queued restore.
        XCTAssertEqual(fake.commands, Self.enableLog + Self.disableLog)
        XCTAssertEqual(fake[.sleepDisabled], false)
        XCTAssertFalse(marker.exists)
    }

    func testCloseRestoresWithoutSleepingAClosedMac() async {
        let worker = makeWorker()
        fake[.lidClosed] = true
        _ = await reconcile(worker, desired: true)
        XCTAssertTrue(worker.closeAndRestore(timeout: 5))
        XCTAssertEqual(fake.commands, Self.enableLog + Self.disableLog)
        XCTAssertFalse(marker.exists)
    }

    // MARK: Recovery after relaunch

    func testRecoveredMarkerIsHeldThenCleared() async throws {
        try marker.set()
        let worker = makeWorker()
        let first = await reconcile(worker, desired: false)
        XCTAssertEqual(first, .recheck(after: LidSleepWorker.markerHold))
        XCTAssertTrue(marker.exists)
        fake.advance(LidSleepWorker.markerHold)
        let second = await reconcile(worker, desired: false)
        XCTAssertEqual(second, .ok)
        XCTAssertFalse(marker.exists)
        XCTAssertEqual(fake.commands, [])
    }

    func testRecoveredMarkerUndoesALateFlip() async throws {
        try marker.set()
        let worker = makeWorker()
        _ = await reconcile(worker, desired: false)
        fake[.sleepDisabled] = true // An enable from the previous launch lands.
        fake.advance(LidSleepWorker.markerHold)
        let result = await reconcile(worker, desired: false)
        XCTAssertEqual(result, .ok)
        XCTAssertEqual(fake.commands, Self.disableLog)
        XCTAssertFalse(marker.exists)
    }

    // MARK: sleepnow

    func testFailedSleepIsRetriedUntilItSucceeds() async {
        let worker = makeWorker()
        fake[.lidClosed] = true
        _ = await reconcile(worker, desired: true)
        fake.onSleepNow = { LidSleepCommandOutput(status: 1, errorText: "busy") }
        let nonzero = await reconcile(worker, desired: false)
        XCTAssertEqual(nonzero, .sleepFailed("busy"))
        XCTAssertFalse(marker.exists)
        fake.onSleepNow = { LidSleepCommandOutput(status: nil) }
        assertSleepFailed(await reconcile(worker, desired: false))
        fake.onSleepNow = nil
        for _ in 0..<2 {
            let result = await reconcile(worker, desired: false)
            XCTAssertEqual(result, .ok)
        }
        XCTAssertEqual(fake.commands.filter { $0 == "sleepnow" }.count, 3)
    }

    func testPendingSleepIsDroppedOnceNotEligible() async {
        let changes: [(FakeSystem) -> Void] = [
            { $0[.lidClosed] = false },
            { $0[.lidClosed] = nil },
            { $0[.lidCausesSleep] = false },
            { $0[.lidCausesSleep] = nil },
            { $0[.sleepDisabled] = true },
        ]
        for change in changes {
            fake = FakeSystem()
            fake[.lidClosed] = true
            let worker = makeWorker()
            _ = await reconcile(worker, desired: true)
            fake.onSleepNow = { LidSleepCommandOutput(status: nil) }
            assertSleepFailed(await reconcile(worker, desired: false))

            change(fake)
            let dropped = await reconcile(worker, desired: false)
            XCTAssertEqual(dropped, .ok)
            fake[.lidClosed] = true
            fake[.lidCausesSleep] = true
            fake[.sleepDisabled] = false
            _ = await reconcile(worker, desired: false)
            XCTAssertEqual(fake.commands.filter { $0 == "sleepnow" }.count, 1)
        }
    }

    func testLateConfirmedRestoreStillSleepsAClosedMac() async {
        for lidClosed in [true, false] {
            fake = FakeSystem()
            fake[.lidClosed] = true
            let worker = makeWorker()
            _ = await reconcile(worker, desired: true)
            fake.onWrite = { _ in LidSleepCommandOutput(status: 0) } // The registry lags behind.
            assertFailed(await reconcile(worker, desired: false))
            XCTAssertFalse(fake.commands.contains("sleepnow"))

            fake[.sleepDisabled] = false
            fake[.lidClosed] = lidClosed
            fake.advance(LidSleepWorker.markerHold)
            let result = await reconcile(worker, desired: false)
            XCTAssertEqual(result, .ok)
            XCTAssertFalse(marker.exists)
            XCTAssertEqual(fake.commands.contains("sleepnow"), lidClosed)
        }
    }

    func testReactivationAfterUnconfirmedRestoreIsRechecked() async {
        let worker = makeWorker()
        _ = await reconcile(worker, desired: true)
        fake.onWrite = { _ in LidSleepCommandOutput(status: 0) }
        assertFailed(await reconcile(worker, desired: false))

        let reactivated = await reconcile(worker, desired: true)
        XCTAssertEqual(reactivated, .recheck(after: LidSleepWorker.markerHold))

        fake[.sleepDisabled] = false // The old restore lands.
        fake.onWrite = nil
        fake.advance(LidSleepWorker.markerHold)
        let result = await reconcile(worker, desired: true)
        XCTAssertEqual(result, .ok)
        XCTAssertEqual(fake[.sleepDisabled], true)
    }

    // MARK: Permission

    func testRefusedWriteForcesReinstall() async {
        let worker = makeWorker()
        XCTAssertEqual(worker.requestPermission(), .installed)
        XCTAssertEqual(fake.installCount, 0) // Already granted: no prompt.

        fake.onWrite = { _ in Self.refused }
        let result = await reconcile(worker, desired: true)
        XCTAssertEqual(result, .needsPermission)
        XCTAssertFalse(marker.exists)
        XCTAssertFalse(worker.permissionGranted()) // Although `sudo -l` still says yes.
        XCTAssertEqual(worker.requestPermission(), .installed)
        XCTAssertEqual(fake.installCount, 1)
        XCTAssertTrue(worker.permissionGranted())
    }

    func testSuccessfulWriteResetsRefusal() async {
        let worker = makeWorker()
        _ = await reconcile(worker, desired: true)
        fake.onWrite = { _ in Self.refused }
        let refused = await reconcile(worker, desired: false)
        XCTAssertEqual(refused, .needsPermission)
        XCTAssertTrue(marker.exists)
        fake.onWrite = nil
        _ = await reconcile(worker, desired: false)
        XCTAssertTrue(worker.permissionGranted())
        XCTAssertFalse(marker.exists)
    }
}
