import AppKit
import CoreGraphics
import Darwin
import IOKit.ps
import IOKit.pwr_mgt
import OSLog

@MainActor
final class KeepAwakeController: ObservableObject {
    static let shared = KeepAwakeController()

    private static let log = Logger(subsystem: "com.musfixes.OpenInGhostty", category: "KeepAwake")

    @Published private(set) var config: KeepAwakeConfiguration
    @Published private(set) var manualSession: KeepAwakeManualSession?
    @Published private(set) var decision = KeepAwakeDecision(isActive: false, sleepMode: nil, activeReasons: [], pausedReason: nil)

    private var assertionID: IOPMAssertionID = 0
    private var activeAssertionMode: KeepAwakeSleepMode?
    private var powerRunLoopSource: CFRunLoopSource?
    private var refreshTimer: Timer?
    private var isStarted = false

    private init() {
        self.config = KeepAwakeConfiguration.load()
    }

    func start() {
        guard !isStarted else {
            evaluate()
            return
        }
        isStarted = true

        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(
            self,
            selector: #selector(handleEnvironmentNotification),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        wsCenter.addObserver(
            self,
            selector: #selector(handleEnvironmentNotification),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleEnvironmentNotification),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let controller = Unmanaged<KeepAwakeController>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                controller.evaluate()
            }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            powerRunLoopSource = source
        }

        evaluate()
    }

    func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        releaseAssertion()
        LidSleepController.shared.stop()

        if let source = powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerRunLoopSource = nil
        }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        isStarted = false
    }

    func reloadConfiguration() {
        config = KeepAwakeConfiguration.load()
        evaluate()
    }

    @discardableResult
    func updateConfiguration(_ change: (inout KeepAwakeConfiguration) -> Void) -> Error? {
        let previous = config
        change(&config)
        config = config.normalized()
        do {
            try config.save()
            evaluate()
            return nil
        } catch {
            config = previous
            return error
        }
    }

    func startManual(minutes: Int?, sleepMode: KeepAwakeSleepMode? = nil) {
        let mode = sleepMode ?? config.defaultSleepMode
        let expiry: Date? = minutes.map { Date().addingTimeInterval(TimeInterval($0 * 60)) }
        manualSession = KeepAwakeManualSession(sleepMode: mode, expiresAt: expiry)
        evaluate()
    }

    func extendManual(byMinutes minutes: Int) {
        let mode = manualSession?.sleepMode ?? config.defaultSleepMode
        let baseDate = max(Date(), manualSession?.expiresAt ?? Date())
        manualSession = KeepAwakeManualSession(
            sleepMode: mode,
            expiresAt: baseDate.addingTimeInterval(TimeInterval(minutes * 60))
        )
        evaluate()
    }

    func setTriggerEnabled(id: UUID, enabled: Bool) {
        _ = updateConfiguration { cfg in
            if let idx = cfg.triggers.firstIndex(where: { $0.id == id }) {
                cfg.triggers[idx].isEnabled = enabled
            }
        }
    }

    func stopManual() {
        manualSession = nil
        evaluate()
    }

    func handleRequest(_ action: KeepAwakeRequest.Action) {
        switch action {
        case .on(let minutes):
            startManual(minutes: minutes)
        case .off:
            stopManual()
        case .toggle:
            if manualSession != nil {
                stopManual()
            } else {
                startManual(minutes: nil)
            }
        }
    }

    func evaluate() {
        let now = Date()
        if let session = manualSession, session.isExpired(at: now) {
            manualSession = nil
        }

        let env = captureEnvironment(now: now)
        let nextDecision = KeepAwakeEvaluator.evaluate(
            config: config,
            manualSession: manualSession,
            environment: env
        )
        decision = nextDecision
        applyAssertion(for: nextDecision)
        LidSleepController.shared.update(desired: config.keepRunningWithLidClosed && nextDecision.isActive)
        syncTimer()
        MenuBarController.shared.refresh()
    }

    @objc private func handleEnvironmentNotification() {
        evaluate()
    }

    // MARK: - IOKit Assertion

    private func applyAssertion(for decision: KeepAwakeDecision) {
        guard decision.isActive, let mode = decision.sleepMode else {
            releaseAssertion()
            return
        }

        if assertionID != 0 && activeAssertionMode == mode {
            return
        }

        releaseAssertion()

        let assertionType: CFString = switch mode {
        case .displayAndSystem:
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString
        case .systemOnly:
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString
        }
        let reason = "morf Keep Awake: \(decision.activeReasons.joined(separator: ", "))" as CFString
        var newID: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            assertionType,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &newID
        )
        if status == kIOReturnSuccess {
            assertionID = newID
            activeAssertionMode = mode
            Self.log.info("Keep Awake assertion acquired (\(mode.rawValue, privacy: .public))")
        } else {
            Self.log.error("Failed to create IOPMAssertion: \(status)")
        }
    }

    private func releaseAssertion() {
        guard assertionID != 0 else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        activeAssertionMode = nil
        Self.log.info("Keep Awake assertion released")
    }

    // MARK: - Periodic Timer (only when needed)

    private func syncTimer() {
        let needsPolling = manualSession?.expiresAt != nil || config.triggers.contains { trigger in
            guard trigger.isEnabled else { return false }
            switch trigger.kind {
            case .schedule, .processRunning, .fileExists:
                return true
            case .appRunning, .onACPower, .externalDisplayConnected:
                return false
            }
        }

        if needsPolling {
            if refreshTimer == nil {
                refreshTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        self?.evaluate()
                    }
                }
            }
        } else {
            refreshTimer?.invalidate()
            refreshTimer = nil
        }
    }

    // MARK: - Environment Capture

    private func captureEnvironment(now: Date) -> KeepAwakeEnvironment {
        let runningApps = NSWorkspace.shared.runningApplications
        let bundleIDs = Set(runningApps.compactMap(\.bundleIdentifier))
        let appNames = Set(runningApps.compactMap { $0.localizedName?.lowercased() })

        let needsProcesses = config.triggers.contains {
            if case .processRunning = $0.kind, $0.isEnabled { return true }
            return false
        }
        let processNames = needsProcesses ? Self.currentProcessNames() : []

        let power = Self.readPowerState()
        let externalDisplay = Self.hasExternalDisplay()

        var existingPaths = Set<String>()
        for trigger in config.triggers where trigger.isEnabled {
            if case .fileExists(let path) = trigger.kind, !path.isEmpty {
                let expanded = (path as NSString).expandingTildeInPath
                if FileManager.default.fileExists(atPath: expanded) {
                    existingPaths.insert(path)
                    existingPaths.insert(expanded)
                }
            }
        }

        return KeepAwakeEnvironment(
            now: now,
            calendar: .current,
            runningBundleIDs: bundleIDs,
            runningAppNames: appNames,
            runningProcessNames: processNames,
            isOnACPower: power.isOnAC,
            batteryPercent: power.batteryPercent,
            hasExternalDisplay: externalDisplay,
            existingFilePaths: existingPaths
        )
    }

    private static func hasExternalDisplay() -> Bool {
        for screen in NSScreen.screens {
            if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                let displayID = CGDirectDisplayID(number.uint32Value)
                if CGDisplayIsBuiltin(displayID) == 0 {
                    return true
                }
            }
        }
        return false
    }

    private static func readPowerState() -> (isOnAC: Bool, batteryPercent: Int?) {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              !list.isEmpty
        else {
            return (true, nil)
        }

        var isOnAC = true
        var batteryPercent: Int?

        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            if let state = desc[kIOPSPowerSourceStateKey] as? String {
                isOnAC = (state == kIOPSACPowerValue)
            }
            if let current = desc[kIOPSCurrentCapacityKey] as? Int,
               let maxCap = desc[kIOPSMaxCapacityKey] as? Int,
               maxCap > 0
            {
                batteryPercent = Int((Double(current) / Double(maxCap) * 100.0).rounded())
            }
        }

        return (isOnAC, batteryPercent)
    }

    private static func currentProcessNames() -> Set<String> {
        // proc_listallpids takes a buffer size in bytes but returns a number of PIDs.
        let expectedCount = proc_listallpids(nil, 0)
        guard expectedCount > 0 else { return [] }
        // Headroom for processes started between the two calls.
        let capacity = Int(expectedCount) + 256
        var pids = [pid_t](repeating: 0, count: capacity)
        let filledCount = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size))
        guard filledCount > 0 else { return [] }
        let count = min(Int(filledCount), capacity)

        var names = Set<String>()
        var buffer = [CChar](repeating: 0, count: 256)
        for index in 0..<count {
            let pid = pids[index]
            guard pid > 0 else { continue }
            let len = proc_name(pid, &buffer, UInt32(buffer.count))
            if len > 0 {
                let name = String(cString: buffer).lowercased()
                if !name.isEmpty {
                    names.insert(name)
                }
            }
        }
        return names
    }
}
