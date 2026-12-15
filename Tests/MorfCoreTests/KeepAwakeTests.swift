import Foundation
import XCTest
@testable import MorfCore

final class KeepAwakeTests: XCTestCase {
    func testConfigurationPersistenceAndNormalization() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let trigger = KeepAwakeTrigger(
            name: "  ",
            kind: .processRunning(processName: " ffmpeg "),
            sleepMode: .systemOnly
        )
        let config = KeepAwakeConfiguration(
            defaultSleepMode: .displayAndSystem,
            deactivateOnLowBattery: true,
            lowBatteryThreshold: 99,
            deactivateOnBattery: false,
            showMenuBarIconWhenActive: true,
            triggers: [trigger]
        )

        let url = dir.appendingPathComponent("keep-awake.json")
        try config.save(to: url)

        let loaded = KeepAwakeConfiguration.load(from: url)
        XCTAssertEqual(loaded.lowBatteryThreshold, 80)
        XCTAssertEqual(loaded.triggers.count, 1)
        XCTAssertEqual(loaded.triggers[0].name, "ffmpeg")
        XCTAssertEqual(loaded.triggers[0].kind, .processRunning(processName: "ffmpeg"))
        XCTAssertEqual(loaded.triggers[0].sleepMode, .systemOnly)
    }

    func testEvaluatorMatchesAllTriggerKindsAndMergesSleepMode() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        // Monday 2026-12-14 at 10:30 UTC (weekday = 2).
        let mondayMorning = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 10, minute: 30))!

        let appTrigger = KeepAwakeTrigger(
            name: "Xcode",
            kind: .appRunning(appName: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", appPath: "/Applications/Xcode.app"),
            sleepMode: .systemOnly
        )
        let procTrigger = KeepAwakeTrigger(
            name: "FFmpeg",
            kind: .processRunning(processName: "ffmpeg"),
            sleepMode: .systemOnly
        )
        let scheduleTrigger = KeepAwakeTrigger(
            name: "Work Hours",
            kind: .schedule(startMinutes: 9 * 60, endMinutes: 17 * 60, weekdays: [2, 3, 4, 5, 6]),
            sleepMode: .displayAndSystem
        )
        let acTrigger = KeepAwakeTrigger(name: "AC", kind: .onACPower, sleepMode: .systemOnly)
        let displayTrigger = KeepAwakeTrigger(name: "Monitor", kind: .externalDisplayConnected, sleepMode: .systemOnly)
        let fileTrigger = KeepAwakeTrigger(name: "Lockfile", kind: .fileExists(path: "/tmp/morf-awake"), sleepMode: .systemOnly)

        let config = KeepAwakeConfiguration(
            triggers: [appTrigger, procTrigger, scheduleTrigger, acTrigger, displayTrigger, fileTrigger]
        )

        let env = KeepAwakeEnvironment(
            now: mondayMorning,
            calendar: calendar,
            runningBundleIDs: ["com.apple.dt.Xcode"],
            runningAppNames: ["xcode"],
            runningProcessNames: ["ffmpeg"],
            isOnACPower: true,
            batteryPercent: 85,
            hasExternalDisplay: true,
            existingFilePaths: ["/tmp/morf-awake"]
        )

        let decision = KeepAwakeEvaluator.evaluate(config: config, manualSession: nil, environment: env)
        XCTAssertTrue(decision.isActive)
        XCTAssertEqual(decision.sleepMode, .displayAndSystem)
        XCTAssertEqual(decision.activeReasons.count, 6)
        XCTAssertNil(decision.pausedReason)
    }

    func testOvernightScheduleWrapsAcrossMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        // Trigger: Friday (6) 22:00 -> 06:00.
        let trigger = KeepAwakeTrigger(
            name: "Night Build",
            kind: .schedule(startMinutes: 22 * 60, endMinutes: 6 * 60, weekdays: [6])
        )
        let config = KeepAwakeConfiguration(triggers: [trigger])

        // Friday 2026-12-18 23:00 (weekday = 6) -> active
        let fridayNight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 23, minute: 0))!
        XCTAssertTrue(KeepAwakeEvaluator.evaluate(
            config: config,
            manualSession: nil,
            environment: KeepAwakeEnvironment(now: fridayNight, calendar: calendar)
        ).isActive)

        // Saturday 2026-12-19 03:00 (weekday = 7, previous day Friday = 6) -> active
        let saturdayEarly = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 3, minute: 0))!
        XCTAssertTrue(KeepAwakeEvaluator.evaluate(
            config: config,
            manualSession: nil,
            environment: KeepAwakeEnvironment(now: saturdayEarly, calendar: calendar)
        ).isActive)

        // Saturday 2026-12-19 07:00 -> inactive
        let saturdayMorning = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 7, minute: 0))!
        XCTAssertFalse(KeepAwakeEvaluator.evaluate(
            config: config,
            manualSession: nil,
            environment: KeepAwakeEnvironment(now: saturdayMorning, calendar: calendar)
        ).isActive)
    }

    func testBatteryGuardrailsAndManualSessionExpiry() {
        let now = Date()
        let session = KeepAwakeManualSession(sleepMode: .displayAndSystem, expiresAt: now.addingTimeInterval(1800))
        let config = KeepAwakeConfiguration(deactivateOnLowBattery: true, lowBatteryThreshold: 20)

        // Low battery on battery power pauses Keep Awake.
        let lowBatteryDecision = KeepAwakeEvaluator.evaluate(
            config: config,
            manualSession: session,
            environment: KeepAwakeEnvironment(now: now, isOnACPower: false, batteryPercent: 15)
        )
        XCTAssertFalse(lowBatteryDecision.isActive)
        XCTAssertNotNil(lowBatteryDecision.pausedReason)

        // Same low battery percentage while plugged into AC power stays active.
        let chargingDecision = KeepAwakeEvaluator.evaluate(
            config: config,
            manualSession: session,
            environment: KeepAwakeEnvironment(now: now, isOnACPower: true, batteryPercent: 15)
        )
        XCTAssertTrue(chargingDecision.isActive)

        // Expired manual session deactivates.
        let expiredDecision = KeepAwakeEvaluator.evaluate(
            config: config,
            manualSession: session,
            environment: KeepAwakeEnvironment(now: now.addingTimeInterval(1801), isOnACPower: true, batteryPercent: 100)
        )
        XCTAssertFalse(expiredDecision.isActive)
    }

    func testKeepAwakeRequestRoundTripAndValidation() throws {
        for action: KeepAwakeRequest.Action in [.on(minutes: nil), .on(minutes: 45), .off, .toggle] {
            let url = try XCTUnwrap(KeepAwakeRequest.url(action: action))
            XCTAssertEqual(KeepAwakeRequest.parse(from: url), action)
        }

        for malformed in [
            "morf://keep-awake",
            "morf://keep-awake?action=unknown",
            "morf://keep-awake?action=on&minutes=0",
            "morf://keep-awake?action=off&minutes=10",
            "https://keep-awake?action=on",
        ] {
            XCTAssertNil(KeepAwakeRequest.parse(from: URL(string: malformed)!), "Expected nil for \(malformed)")
        }
    }
}
