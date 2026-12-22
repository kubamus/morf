import Foundation

enum LidSleepFlag: String, Sendable {
    case sleepDisabled = "SleepDisabled"
    case lidClosed = "AppleClamshellState"
    case lidCausesSleep = "AppleClamshellCausesSleep"
}

struct LidSleepCommandOutput: Sendable {
    /// `nil` when the command timed out or was killed, so its effect is unknown.
    var status: Int32?
    var errorText = ""
}

enum LidSleepInstallResult: Equatable, Sendable {
    case installed
    case cancelled
    case failed(String)
}

/// Everything the worker needs from macOS, so tests can replace it.
struct LidSleepSystem: Sendable {
    /// `nil` means the value could not be read.
    var readFlag: @Sendable (LidSleepFlag) -> Bool?
    /// Path, arguments, and timeout. Without a timeout it returns only once the command has exited.
    var run: @Sendable (String, [String], TimeInterval?) throws -> LidSleepCommandOutput
    var ruleExists: @Sendable () -> Bool
    var installRule: @Sendable () -> LidSleepInstallResult
    /// Monotonic seconds.
    var now: @Sendable () -> TimeInterval
    var sleep: @Sendable (TimeInterval) -> Void
}

/// Applies the desired state. State changes run on one serial queue, and each `disablesleep` write
/// has exited before the next one starts, so writes can never overtake each other.
final class LidSleepWorker: @unchecked Sendable {
    enum Result: Equatable, Sendable {
        case ok
        /// Fine for now, but reconcile again after this many seconds.
        case recheck(after: TimeInterval)
        case needsPermission
        case failed(String)
        /// Normal sleep was restored, but the closed Mac did not go to sleep.
        case sleepFailed(String)
    }

    /// How long a write whose outcome this process did not see may still take effect.
    static let markerHold: TimeInterval = 60

    private static let readTimeout: TimeInterval = 3
    private static let confirmTimeout: TimeInterval = 2

    private let queue = DispatchQueue(label: "com.musfixes.OpenInGhostty.lid-sleep", qos: .userInitiated)
    private let system: LidSleepSystem
    private let marker: LidSleepMarker

    // Guarded by `lock`.
    private let lock = NSLock()
    private var desired = false
    private var isClosed = false
    private var restoredOnClose = false
    /// sudo refused a write even though `sudo -l` may list it.
    private var executionRefused = false

    // Used only on `queue`.
    /// The marker is not cleared before this time, because an earlier enable may still land.
    private var holdMarkerUntil: TimeInterval?
    /// A closed Mac still has to be put to sleep after morf's override ended.
    private var sleepPending = false

    init(system: LidSleepSystem, marker: LidSleepMarker = LidSleepMarker()) {
        self.system = system
        self.marker = marker
        // A marker from an earlier launch: a command it started may still be running.
        holdMarkerUntil = marker.exists ? system.now() + Self.markerHold : nil
    }

    func setDesired(_ value: Bool) {
        lock.withLock {
            if !isClosed { desired = value }
        }
    }

    func reconcile() async -> (attempted: Bool, result: Result) {
        await withCheckedContinuation { continuation in
            queue.async {
                let target = self.isDesired
                continuation.resume(returning: (target, self.reconcile(to: target)))
            }
        }
    }

    /// Blocks for at most `timeout` and returns whether normal sleep is confirmed. The restore is
    /// queued behind any command in flight; if that takes too long, the marker stays for next launch.
    func closeAndRestore(timeout: TimeInterval) -> Bool {
        lock.withLock {
            desired = false
            isClosed = true
        }
        let done = DispatchSemaphore(value: 0)
        queue.async {
            let result = self.reconcile(to: false)
            self.lock.withLock {
                switch result {
                case .ok, .recheck: self.restoredOnClose = true
                case .needsPermission, .failed, .sleepFailed: break
                }
            }
            done.signal()
        }
        return done.wait(timeout: .now() + timeout) == .success && lock.withLock { restoredOnClose }
    }

    // MARK: - Permission (blocking; safe on any background thread)

    /// `sudo -l` alone also succeeds for commands that would ask for a password when the user has
    /// any other NOPASSWD rule or recently used sudo. So morf's own rule has to exist too, and
    /// sudo must not have refused the last write.
    func permissionGranted() -> Bool {
        guard !lock.withLock({ executionRefused }), system.ruleExists() else { return false }
        return [true, false].allSatisfy { value in
            let arguments = ["-n", "-l"] + LidSleepPermission.pmsetArguments(disableSleep: value)
            return (try? system.run("/usr/bin/sudo", arguments, Self.readTimeout))?.status == 0
        }
    }

    /// Shows the administrator prompt unless permission is already in place.
    func requestPermission() -> LidSleepInstallResult {
        if permissionGranted() { return .installed }
        let result = system.installRule()
        if result == .installed {
            lock.withLock { executionRefused = false }
        }
        return result
    }

    // MARK: - Queue only

    private var isDesired: Bool { lock.withLock { desired } }

    private var holdRemaining: TimeInterval {
        holdMarkerUntil.map { max(0, $0 - system.now()) } ?? 0
    }

    private func reconcile(to target: Bool) -> Result {
        var result: Result
        do {
            result = try apply(target)
        } catch {
            result = .failed(error.localizedDescription)
        }
        let sleepResult = sleepIfPending()
        if result == .ok { result = sleepResult }
        if result == .ok, marker.exists, holdRemaining > 0 {
            result = .recheck(after: holdRemaining)
        }
        return result
    }

    private func apply(_ target: Bool) throws -> Result {
        let plan = LidSleepPlan.make(
            desired: target,
            sleepDisabled: system.readFlag(.sleepDisabled),
            ownsOverride: marker.exists
        )
        switch plan {
        case .none:
            return .ok
        case .unknown:
            return Self.unreadable
        case .enable:
            return try enable()
        case .disable:
            return try disable()
        case .clearMarker:
            try clearMarkerUnlessHeld()
            return .ok
        }
    }

    private func enable() throws -> Result {
        guard permissionGranted() else { return .needsPermission }
        guard isDesired else { return .ok }

        // The user may have disabled sleep during the permission check; then it is not morf's.
        guard let alreadyDisabled = system.readFlag(.sleepDisabled) else { return Self.unreadable }
        if alreadyDisabled { return .ok }

        let isFreshMarker = !marker.exists
        do {
            try marker.set()
        } catch {
            if isFreshMarker { try? marker.clear() }
            throw error
        }
        if let failure = write(disableSleep: true) {
            if isFreshMarker, system.readFlag(.sleepDisabled) == false { try? marker.clear() }
            return failure
        }
        guard confirm(disableSleep: true) else {
            // It may still take effect, so keep the marker even if this is no longer desired.
            holdMarkerUntil = system.now() + Self.markerHold
            return .failed("macOS didn’t confirm the change.")
        }
        return .ok
    }

    private func disable() throws -> Result {
        if let failure = write(disableSleep: false) { return failure }
        sleepPending = true
        guard confirm(disableSleep: false) else {
            // It may still take effect after morf wants the override back, so check again later.
            holdMarkerUntil = system.now() + Self.markerHold
            return .failed("macOS didn’t confirm the change.")
        }
        try clearMarkerUnlessHeld()
        return .ok
    }

    private func clearMarkerUnlessHeld() throws {
        guard holdRemaining == 0 else { return }
        try marker.clear()
    }

    /// Returns once the command has exited. Non-nil means it definitely failed.
    private func write(disableSleep: Bool) -> Result? {
        do {
            let arguments = ["-n"] + LidSleepPermission.pmsetArguments(disableSleep: disableSleep)
            let output = try system.run("/usr/bin/sudo", arguments, nil)
            guard let status = output.status else { return nil }
            if status == 0 {
                lock.withLock { executionRefused = false }
                return nil
            }
            if output.errorText.contains("password is required") {
                lock.withLock { executionRefused = true }
                return .needsPermission
            }
            return .failed(output.errorText.isEmpty ? "pmset exited with status \(status)." : output.errorText)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// powerd applies pmset changes asynchronously, so give the registry a moment to catch up.
    private func confirm(disableSleep: Bool) -> Bool {
        let deadline = system.now() + Self.confirmTimeout
        while system.readFlag(.sleepDisabled) != disableSleep {
            if system.now() >= deadline { return false }
            system.sleep(0.05)
        }
        return true
    }

    /// A closed Mac should sleep once the override ends, even if another process holds an idle
    /// assertion. The request is dropped as soon as it no longer applies, such as when the lid opens.
    private func sleepIfPending() -> Result {
        guard sleepPending else { return .ok }
        guard lock.withLock({ !desired && !isClosed }),
              system.readFlag(.lidClosed) == true,
              system.readFlag(.lidCausesSleep) == true
        else {
            sleepPending = false
            return .ok
        }
        guard system.readFlag(.sleepDisabled) == false else {
            // Wait for morf's own restore to be confirmed; without the marker, the user disabled sleep.
            if !marker.exists { sleepPending = false }
            return .ok
        }
        do {
            let output = try system.run("/usr/bin/pmset", ["sleepnow"], Self.readTimeout)
            guard output.status == 0 else {
                return .sleepFailed(output.errorText.isEmpty ? "pmset sleepnow didn’t finish." : output.errorText)
            }
            sleepPending = false
            return .ok
        } catch {
            return .sleepFailed(error.localizedDescription)
        }
    }

    private static let unreadable = Result.failed("the current sleep setting couldn’t be read.")
}
