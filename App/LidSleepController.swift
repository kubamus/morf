import Foundation
import IOKit
import OSLog

/// Keeps the Mac running with its lid closed by toggling `pmset disablesleep`,
/// which IOPM assertions cannot do.
@MainActor
final class LidSleepController: ObservableObject {
    static let shared = LidSleepController()

    private static let log = Logger(subsystem: "com.musfixes.OpenInGhostty", category: "LidSleep")
    private static let retryDelay: TimeInterval = 60

    /// `nil` until checked.
    @Published private(set) var hasPermission: Bool?
    @Published private(set) var isAuthorizing = false
    @Published private(set) var authorizationError: String?
    @Published private(set) var commandError: String?

    private let worker = LidSleepWorker(system: .live)
    private var desired = false
    private var isReconciling = false
    private var isStopped = false
    /// The desired state that last failed. It is not attempted again until it changes,
    /// the retry delay passes, or the user authorizes morf.
    private var failedDesired: Bool?
    private var retryTask: Task<Void, Never>?

    private init() {}

    func update(desired: Bool) {
        guard !isStopped else { return }
        self.desired = desired
        worker.setDesired(desired)
        reconcile()
    }

    /// Restores normal sleep before the app exits. Final: the controller cannot be reused.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        retryTask?.cancel()
        if !worker.closeAndRestore(timeout: 5) {
            Self.log.error("Could not confirm normal sleep on quit; it will be restored at next launch")
        }
    }

    func refreshPermission() async {
        let granted = await Self.inBackground { [worker] in worker.permissionGranted() }
        let changed = granted != hasPermission
        hasPermission = granted
        if granted, changed {
            retryNow()
        }
    }

    /// Shows the administrator prompt when permission is missing. Call only from an explicit click.
    func authorize() async -> Bool {
        guard !isAuthorizing else { return false }
        isAuthorizing = true
        authorizationError = nil
        defer { isAuthorizing = false }

        switch await Self.inBackground({ [worker] in worker.requestPermission() }) {
        case .cancelled:
            return false
        case .failed(let message):
            authorizationError = "Couldn’t get permission: \(message)"
            return false
        case .installed:
            await refreshPermission()
            if hasPermission != true {
                authorizationError = "The permission was installed, but macOS doesn’t accept it. Check that /etc/sudoers includes /private/etc/sudoers.d."
            }
            return hasPermission == true
        }
    }

    func clearAuthorizationError() {
        authorizationError = nil
    }

    /// Not on the worker's queue: a prompt or a slow write must not hold up the other.
    private static func inBackground<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }

    private func retryNow() {
        retryTask?.cancel()
        failedDesired = nil
        reconcile()
    }

    private func reconcile() {
        guard !isStopped, !isReconciling, failedDesired != desired else { return }
        isReconciling = true
        Task {
            let (attempted, result) = await worker.reconcile()
            isReconciling = false
            finish(attempted: attempted, result: result)
        }
    }

    private func finish(attempted: Bool, result: LidSleepWorker.Result) {
        guard !isStopped else { return }
        retryTask?.cancel()

        var message: String?
        // Without permission, enabling waits for the user; restoring sleep keeps trying slowly.
        var retryDelay: TimeInterval?
        switch result {
        case .ok:
            failedDesired = nil
        case .recheck(let delay):
            failedDesired = nil
            retryDelay = delay
        case .needsPermission:
            failedDesired = attempted
            hasPermission = false
            if !attempted {
                message = "morf no longer has permission to restore normal sleep. Click Authorize…, or run: sudo pmset -a disablesleep 0"
            }
        case .failed(let reason):
            failedDesired = attempted
            message = attempted
                ? "Couldn’t keep the Mac running with the lid closed: \(reason)"
                : "Couldn’t restore normal sleep: \(reason)"
        case .sleepFailed(let reason):
            failedDesired = attempted
            message = "Couldn’t put the Mac to sleep with its lid closed: \(reason)"
        }
        if commandError != message { commandError = message }
        if let message { Self.log.error("\(message, privacy: .public)") }

        if message != nil { retryDelay = Self.retryDelay }
        if let retryDelay {
            retryTask = Task {
                try? await Task.sleep(nanoseconds: UInt64(retryDelay * Double(NSEC_PER_SEC)))
                guard !Task.isCancelled else { return }
                retryNow()
            }
        }
        if attempted != desired { reconcile() }
    }
}

private extension LidSleepSystem {
    static let live = LidSleepSystem(
        readFlag: readRootDomainFlag,
        run: runCommand,
        ruleExists: { FileManager.default.fileExists(atPath: LidSleepPermission.sudoersPath) },
        installRule: runInstaller,
        now: { ProcessInfo.processInfo.systemUptime },
        sleep: { Thread.sleep(forTimeInterval: $0) }
    )

    @Sendable static func readRootDomainFlag(_ flag: LidSleepFlag) -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, flag.rawValue as CFString, kCFAllocatorDefault, 0)
        return value?.takeRetainedValue() as? Bool
    }

    @Sendable static func runCommand(
        _ path: String,
        _ arguments: [String],
        timeout: TimeInterval?
    ) throws -> LidSleepCommandOutput {
        let exited = DispatchSemaphore(value: 0)
        let (process, errorPipe) = makeProcess(path, arguments)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        if let timeout {
            guard exited.wait(timeout: .now() + timeout) == .success else {
                process.terminate() // So a late `sleepnow` can't run after the lid is opened.
                return LidSleepCommandOutput(status: nil)
            }
        } else {
            exited.wait()
        }
        return LidSleepCommandOutput(
            status: process.terminationReason == .exit ? process.terminationStatus : nil,
            errorText: text(from: errorPipe)
        )
    }

    @Sendable static func runInstaller() -> LidSleepInstallResult {
        // Passing the script as an argument avoids AppleScript string escaping.
        let (process, errorPipe) = makeProcess("/usr/bin/osascript", [
            "-e", "on run argv",
            "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
            "-e", "end run",
            LidSleepPermission.installScript(uid: getuid()),
            "morf needs one-time approval to keep this Mac running with its lid closed.",
        ])
        do {
            try process.run()
        } catch {
            return .failed(error.localizedDescription)
        }
        let errorText = text(from: errorPipe)
        process.waitUntilExit()
        if process.terminationStatus == 0 { return .installed }
        if errorText.contains("(-128)") { return .cancelled }
        return .failed(errorText.isEmpty ? "osascript exited with status \(process.terminationStatus)." : errorText)
    }

    static func makeProcess(_ path: String, _ arguments: [String]) -> (Process, Pipe) {
        let process = Process()
        let errorPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "C"]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorPipe
        return (process, errorPipe)
    }

    static func text(from pipe: Pipe) -> String {
        String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
