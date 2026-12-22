import Foundation

/// The one-time sudoers rule that lets morf run exactly two `pmset` commands as root.
enum LidSleepPermission {
    static let sudoersPath = "/private/etc/sudoers.d/morf-lid-sleep"

    static func pmsetArguments(disableSleep: Bool) -> [String] {
        ["/usr/bin/pmset", "-a", "disablesleep", disableSleep ? "1" : "0"]
    }

    static func sudoersRule(uid: uid_t) -> String {
        let commands = [false, true].map { pmsetArguments(disableSleep: $0).joined(separator: " ") }
        return "#\(uid) ALL=(root) NOPASSWD: \(commands.joined(separator: ", "))"
    }

    /// Runs as root. The only interpolated value that varies is the integer uid.
    /// The temporary name contains a dot, so sudo ignores it until the final rename.
    static func installScript(uid: uid_t) -> String {
        """
        set -e
        umask 077
        tmp=$(/usr/bin/mktemp \(sudoersPath).XXXXXX)
        trap '/bin/rm -f "$tmp"' EXIT
        trap 'exit 1' HUP INT TERM
        /usr/bin/printf '%s\\n' '\(sudoersRule(uid: uid))' > "$tmp"
        /usr/sbin/chown root:wheel "$tmp"
        /bin/chmod 0440 "$tmp"
        /usr/sbin/visudo -cf "$tmp" >/dev/null
        /bin/mv -f "$tmp" \(sudoersPath)
        """
    }
}

enum LidSleepPlan: Equatable, Sendable {
    case none
    /// Persist the ownership marker, then disable system sleep.
    case enable
    /// Allow system sleep again, then clear the marker once that is confirmed.
    case disable
    /// Sleep is already allowed; only the marker is left over.
    case clearMarker
    /// The current state could not be read, so change nothing.
    case unknown

    /// `sleepDisabled` without `ownsOverride` means someone else set it, so morf leaves it alone.
    static func make(desired: Bool, sleepDisabled: Bool?, ownsOverride: Bool) -> LidSleepPlan {
        guard desired || ownsOverride else { return .none }
        guard let sleepDisabled else { return .unknown }
        if desired {
            return sleepDisabled ? .none : .enable
        }
        return sleepDisabled ? .disable : .clearMarker
    }
}

/// Records on disk that morf, not the user, disabled system sleep. Survives crashes and restarts.
struct LidSleepMarker: Sendable {
    var url = KeepAwakeConfiguration.storageURL
        .deletingLastPathComponent()
        .appendingPathComponent("lid-sleep-owned")

    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    func set() throws {
        guard !exists else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        // The pmset setting outlives a power loss, so the marker has to as well.
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    func clear() throws {
        guard exists else { return }
        try FileManager.default.removeItem(at: url)
    }
}
