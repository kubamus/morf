import Foundation
import XCTest
@testable import MorfCore

final class LidSleepTests: XCTestCase {
    func testLegacyConfigurationKeepsTriggersAndDefaultsLidSettingOff() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let legacy = """
        {
          "deactivateOnBattery": true,
          "deactivateOnLowBattery": false,
          "defaultSleepMode": "systemOnly",
          "lowBatteryThreshold": 35,
          "showMenuBarIconWhenActive": false,
          "triggers": [{
            "id": "6F1B2C7E-1C55-4B0C-9C0B-0D9E7C1A2B3C",
            "isEnabled": true,
            "kind": { "processRunning": { "processName": "ffmpeg" } },
            "name": "Encoding",
            "sleepMode": "systemOnly"
          }]
        }
        """
        try Data(legacy.utf8).write(to: url)

        var config = KeepAwakeConfiguration.load(from: url)
        XCTAssertFalse(config.keepRunningWithLidClosed)
        XCTAssertEqual(config.triggers.map(\.name), ["Encoding"])
        XCTAssertEqual(config.triggers.first?.kind, .processRunning(processName: "ffmpeg"))
        XCTAssertEqual(config.defaultSleepMode, .systemOnly)
        XCTAssertEqual(config.lowBatteryThreshold, 35)
        XCTAssertTrue(config.deactivateOnBattery)
        XCTAssertFalse(config.deactivateOnLowBattery)
        XCTAssertFalse(config.showMenuBarIconWhenActive)

        config.keepRunningWithLidClosed = true
        try config.save(to: url)
        XCTAssertEqual(KeepAwakeConfiguration.load(from: url), config)
    }

    func testSudoersRuleAllowsOnlyTheTwoCommands() {
        XCTAssertEqual(
            LidSleepPermission.sudoersRule(uid: 501),
            "#501 ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
        )
    }

    func testInstallScriptValidatesBeforeRenaming() throws {
        let script = LidSleepPermission.installScript(uid: 501)
        XCTAssertTrue(script.contains("'\(LidSleepPermission.sudoersRule(uid: 501))'"))
        XCTAssertTrue(script.contains("mktemp /private/etc/sudoers.d/morf-lid-sleep.XXXXXX"))
        let validate = try XCTUnwrap(script.range(of: "/usr/sbin/visudo -cf"))
        let rename = try XCTUnwrap(script.range(of: "/bin/mv -f"))
        XCTAssertLessThan(validate.lowerBound, rename.lowerBound)
    }

    /// Runs the real script against a scratch directory, without root.
    func testInstallScriptInstallsValidRuleAndCleansUpAfterFailure() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = LidSleepPermission.installScript(uid: 501)
            .replacingOccurrences(of: "/private/etc/sudoers.d", with: dir.path)
            .replacingOccurrences(of: "/usr/sbin/chown root:wheel", with: "/usr/bin/true")
        XCTAssertFalse(script.contains("/etc/"))

        let invalid = script.replacingOccurrences(of: "NOPASSWD:", with: "NOPASSWD")
        XCTAssertNotEqual(try runShell(invalid), 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])

        XCTAssertEqual(try runShell(script), 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["morf-lid-sleep"])
        let installed = dir.appendingPathComponent("morf-lid-sleep")
        XCTAssertEqual(try String(contentsOf: installed, encoding: .utf8), LidSleepPermission.sudoersRule(uid: 501) + "\n")
        let mode = try FileManager.default.attributesOfItem(atPath: installed.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o440)
    }

    func testPlanCoversEveryState() {
        let cases: [(desired: Bool, disabled: Bool?, owned: Bool, plan: LidSleepPlan)] = [
            (true, false, false, .enable),
            (true, false, true, .enable),
            (true, true, true, .none),
            (true, true, false, .none), // Set by the user: never take ownership.
            (false, true, false, .none), // Set by the user: never turn it off.
            (false, true, true, .disable), // Normal end, or recovery after a crash.
            (false, false, true, .clearMarker),
            (false, false, false, .none),
            (true, nil, false, .unknown),
            (true, nil, true, .unknown),
            (false, nil, true, .unknown),
            (false, nil, false, .none), // Nothing to do either way.
        ]
        for item in cases {
            XCTAssertEqual(
                LidSleepPlan.make(desired: item.desired, sleepDisabled: item.disabled, ownsOverride: item.owned),
                item.plan,
                "\(item)"
            )
        }
    }

    func testMarkerPersistsUntilCleared() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = LidSleepMarker(url: dir.appendingPathComponent("lid-sleep-owned"))
        XCTAssertFalse(marker.exists)
        try marker.set()
        try marker.set()
        XCTAssertTrue(LidSleepMarker(url: marker.url).exists)
        try marker.clear()
        try marker.clear()
        XCTAssertFalse(marker.exists)
    }

    private func runShell(_ script: String) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}
