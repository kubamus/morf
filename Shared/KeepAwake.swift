import Foundation

enum KeepAwakeSleepMode: String, Codable, CaseIterable, Sendable, Equatable {
    case displayAndSystem
    case systemOnly

    var title: String {
        switch self {
        case .displayAndSystem: return "Display & System"
        case .systemOnly: return "System Only (Allow Display Sleep)"
        }
    }

    var shortLabel: String {
        switch self {
        case .displayAndSystem: return "Display & System"
        case .systemOnly: return "System Only"
        }
    }
}

struct KeepAwakeTrigger: Codable, Identifiable, Equatable, Sendable {
    enum Kind: Codable, Equatable, Sendable {
        case appRunning(appName: String, bundleIdentifier: String?, appPath: String)
        case processRunning(processName: String)
        case schedule(startMinutes: Int, endMinutes: Int, weekdays: Set<Int>)
        case onACPower
        case externalDisplayConnected
        case fileExists(path: String)
    }

    var id: UUID
    var name: String
    var kind: Kind
    var sleepMode: KeepAwakeSleepMode
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        name: String,
        kind: Kind,
        sleepMode: KeepAwakeSleepMode = .displayAndSystem,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.sleepMode = sleepMode
        self.isEnabled = isEnabled
    }

    var symbolName: String {
        switch kind {
        case .appRunning: return "app.badge.checkmark"
        case .processRunning: return "terminal"
        case .schedule: return "clock"
        case .onACPower: return "powerplug"
        case .externalDisplayConnected: return "display"
        case .fileExists: return "doc.badge.gearshape"
        }
    }

    var summary: String {
        switch kind {
        case .appRunning(let appName, _, _):
            return "When \(appName) is running"
        case .processRunning(let processName):
            return "When process “\(processName)” is running"
        case .schedule(let start, let end, let weekdays):
            return "\(Self.formatWeekdays(weekdays)) · \(Self.formatMinutes(start))–\(Self.formatMinutes(end))"
        case .onACPower:
            return "When plugged into AC power"
        case .externalDisplayConnected:
            return "When an external display is connected"
        case .fileExists(let path):
            return "While \(path) exists"
        }
    }

    func normalized() -> KeepAwakeTrigger {
        var copy = self
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .appRunning(let appName, let bundleID, let path):
            let cleanApp = appName.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.kind = .appRunning(appName: cleanApp, bundleIdentifier: bundleID, appPath: path)
            if copy.name.isEmpty { copy.name = cleanApp.isEmpty ? "App Trigger" : cleanApp }
        case .processRunning(let proc):
            let cleanProc = proc.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.kind = .processRunning(processName: cleanProc)
            if copy.name.isEmpty { copy.name = cleanProc.isEmpty ? "Process Trigger" : cleanProc }
        case .schedule(let start, let end, let weekdays):
            let clampedStart = min(max(start, 0), 1439)
            let clampedEnd = min(max(end, 0), 1439)
            let validDays = Set(weekdays.filter { (1...7).contains($0) })
            copy.kind = .schedule(
                startMinutes: clampedStart,
                endMinutes: clampedEnd,
                weekdays: validDays.isEmpty ? Set(1...7) : validDays
            )
            if copy.name.isEmpty { copy.name = "Scheduled Awake" }
        case .onACPower:
            if copy.name.isEmpty { copy.name = "Plugged Into Power" }
        case .externalDisplayConnected:
            if copy.name.isEmpty { copy.name = "External Display" }
        case .fileExists(let path):
            let cleanPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.kind = .fileExists(path: cleanPath)
            if copy.name.isEmpty { copy.name = "File Trigger" }
        }
        return copy
    }

    static func formatMinutes(_ minutes: Int) -> String {
        let clamped = min(max(minutes, 0), 1439)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }

    /// Calendar weekdays: 1 = Sun, 2 = Mon, ..., 7 = Sat.
    static func formatWeekdays(_ weekdays: Set<Int>) -> String {
        if weekdays.count == 7 || weekdays.isEmpty { return "Every day" }
        if weekdays == [2, 3, 4, 5, 6] { return "Weekdays" }
        if weekdays == [1, 7] { return "Weekends" }
        let ordered = [2, 3, 4, 5, 6, 7, 1]
        let names = [1: "Sun", 2: "Mon", 3: "Tue", 4: "Wed", 5: "Thu", 6: "Fri", 7: "Sat"]
        return ordered.filter { weekdays.contains($0) }.compactMap { names[$0] }.joined(separator: ", ")
    }
}

struct KeepAwakeConfiguration: Codable, Equatable, Sendable {
    var defaultSleepMode: KeepAwakeSleepMode
    var deactivateOnLowBattery: Bool
    var lowBatteryThreshold: Int
    var deactivateOnBattery: Bool
    var showMenuBarIconWhenActive: Bool
    var keepRunningWithLidClosed: Bool
    var triggers: [KeepAwakeTrigger]

    init(
        defaultSleepMode: KeepAwakeSleepMode = .displayAndSystem,
        deactivateOnLowBattery: Bool = true,
        lowBatteryThreshold: Int = 20,
        deactivateOnBattery: Bool = false,
        showMenuBarIconWhenActive: Bool = true,
        keepRunningWithLidClosed: Bool = false,
        triggers: [KeepAwakeTrigger] = []
    ) {
        self.defaultSleepMode = defaultSleepMode
        self.deactivateOnLowBattery = deactivateOnLowBattery
        self.lowBatteryThreshold = lowBatteryThreshold
        self.deactivateOnBattery = deactivateOnBattery
        self.showMenuBarIconWhenActive = showMenuBarIconWhenActive
        self.keepRunningWithLidClosed = keepRunningWithLidClosed
        self.triggers = triggers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            defaultSleepMode: try container.decode(KeepAwakeSleepMode.self, forKey: .defaultSleepMode),
            deactivateOnLowBattery: try container.decode(Bool.self, forKey: .deactivateOnLowBattery),
            lowBatteryThreshold: try container.decode(Int.self, forKey: .lowBatteryThreshold),
            deactivateOnBattery: try container.decode(Bool.self, forKey: .deactivateOnBattery),
            showMenuBarIconWhenActive: try container.decode(Bool.self, forKey: .showMenuBarIconWhenActive),
            // Added later: files saved by older versions lack this key.
            keepRunningWithLidClosed: try container.decodeIfPresent(Bool.self, forKey: .keepRunningWithLidClosed) ?? false,
            triggers: try container.decode([KeepAwakeTrigger].self, forKey: .triggers)
        )
    }

    func normalized() -> KeepAwakeConfiguration {
        var copy = self
        copy.lowBatteryThreshold = min(max(lowBatteryThreshold, 5), 80)
        copy.triggers = triggers.map { $0.normalized() }
        return copy
    }

    static var storageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("morf", isDirectory: true).appendingPathComponent("keep-awake.json")
    }

    static func load(from url: URL = storageURL) -> KeepAwakeConfiguration {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(KeepAwakeConfiguration.self, from: data)
        else {
            return KeepAwakeConfiguration()
        }
        return decoded.normalized()
    }

    func save(to url: URL = storageURL) throws {
        let normalizedConfig = normalized()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalizedConfig)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }
}

struct KeepAwakeManualSession: Equatable, Sendable {
    let sleepMode: KeepAwakeSleepMode
    let expiresAt: Date?

    func isExpired(at now: Date) -> Bool {
        guard let expiresAt else { return false }
        return now >= expiresAt
    }

    func remainingDescription(at now: Date) -> String {
        guard let expiresAt else { return "Indefinitely" }
        let remaining = max(0, Int(expiresAt.timeIntervalSince(now).rounded(.up)))
        let hours = remaining / 3600
        let minutes = (remaining % 3600) / 60
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m left" : "\(hours)h left"
        }
        if minutes > 0 {
            return "\(minutes)m left"
        }
        return "<1m left"
    }
}

struct KeepAwakeEnvironment: Equatable, Sendable {
    var now: Date
    var calendar: Calendar
    var runningBundleIDs: Set<String>
    var runningAppNames: Set<String>
    var runningProcessNames: Set<String>
    var isOnACPower: Bool
    var batteryPercent: Int?
    var hasExternalDisplay: Bool
    var existingFilePaths: Set<String>

    init(
        now: Date = Date(),
        calendar: Calendar = .current,
        runningBundleIDs: Set<String> = [],
        runningAppNames: Set<String> = [],
        runningProcessNames: Set<String> = [],
        isOnACPower: Bool = true,
        batteryPercent: Int? = nil,
        hasExternalDisplay: Bool = false,
        existingFilePaths: Set<String> = []
    ) {
        self.now = now
        self.calendar = calendar
        self.runningBundleIDs = runningBundleIDs
        self.runningAppNames = runningAppNames
        self.runningProcessNames = runningProcessNames
        self.isOnACPower = isOnACPower
        self.batteryPercent = batteryPercent
        self.hasExternalDisplay = hasExternalDisplay
        self.existingFilePaths = existingFilePaths
    }
}

struct KeepAwakeDecision: Equatable, Sendable {
    struct ActiveTrigger: Equatable, Sendable {
        let id: UUID
        let name: String
        let summary: String
    }

    let isActive: Bool
    let sleepMode: KeepAwakeSleepMode?
    let activeReasons: [String]
    let manualReason: String?
    let activeTriggers: [ActiveTrigger]
    let pausedReason: String?

    init(
        isActive: Bool,
        sleepMode: KeepAwakeSleepMode?,
        activeReasons: [String],
        manualReason: String? = nil,
        activeTriggers: [ActiveTrigger] = [],
        pausedReason: String?
    ) {
        self.isActive = isActive
        self.sleepMode = sleepMode
        self.activeReasons = activeReasons
        self.manualReason = manualReason
        self.activeTriggers = activeTriggers
        self.pausedReason = pausedReason
    }
}

enum KeepAwakeEvaluator {
    static func evaluate(
        config: KeepAwakeConfiguration,
        manualSession: KeepAwakeManualSession?,
        environment: KeepAwakeEnvironment
    ) -> KeepAwakeDecision {
        let prefs = config.normalized()
        var reasons: [String] = []
        var manualReason: String?
        var activeTriggers: [KeepAwakeDecision.ActiveTrigger] = []
        var desiredMode: KeepAwakeSleepMode?

        func mergeMode(_ mode: KeepAwakeSleepMode) {
            if desiredMode == nil || mode == .displayAndSystem {
                desiredMode = mode
            }
        }

        if let session = manualSession, !session.isExpired(at: environment.now) {
            let desc = session.remainingDescription(at: environment.now)
            manualReason = desc
            reasons.append("Manual (\(desc))")
            mergeMode(session.sleepMode)
        }

        for trigger in prefs.triggers where trigger.isEnabled {
            if matches(trigger: trigger, in: environment) {
                activeTriggers.append(
                    KeepAwakeDecision.ActiveTrigger(
                        id: trigger.id,
                        name: trigger.name,
                        summary: trigger.summary
                    )
                )
                reasons.append(trigger.name)
                mergeMode(trigger.sleepMode)
            }
        }

        guard !reasons.isEmpty, let resolvedMode = desiredMode else {
            return KeepAwakeDecision(isActive: false, sleepMode: nil, activeReasons: [], pausedReason: nil)
        }

        if !environment.isOnACPower {
            if prefs.deactivateOnBattery {
                return KeepAwakeDecision(
                    isActive: false,
                    sleepMode: nil,
                    activeReasons: reasons,
                    manualReason: manualReason,
                    activeTriggers: activeTriggers,
                    pausedReason: "Paused on battery power"
                )
            }
            if prefs.deactivateOnLowBattery,
               let battery = environment.batteryPercent,
               battery <= prefs.lowBatteryThreshold
            {
                return KeepAwakeDecision(
                    isActive: false,
                    sleepMode: nil,
                    activeReasons: reasons,
                    manualReason: manualReason,
                    activeTriggers: activeTriggers,
                    pausedReason: "Paused: battery at \(battery)% (≤ \(prefs.lowBatteryThreshold)%)"
                )
            }
        }

        return KeepAwakeDecision(
            isActive: true,
            sleepMode: resolvedMode,
            activeReasons: reasons,
            manualReason: manualReason,
            activeTriggers: activeTriggers,
            pausedReason: nil
        )
    }

    static func matches(trigger: KeepAwakeTrigger, in env: KeepAwakeEnvironment) -> Bool {
        switch trigger.kind {
        case .appRunning(let appName, let bundleID, _):
            if let bundleID, !bundleID.isEmpty, env.runningBundleIDs.contains(bundleID) {
                return true
            }
            let lower = appName.lowercased()
            return !lower.isEmpty && env.runningAppNames.contains(lower)

        case .processRunning(let processName):
            let lower = processName.lowercased()
            return !lower.isEmpty && env.runningProcessNames.contains(lower)

        case .schedule(let startMinutes, let endMinutes, let weekdays):
            return matchesSchedule(
                now: env.now,
                calendar: env.calendar,
                startMinutes: startMinutes,
                endMinutes: endMinutes,
                weekdays: weekdays
            )

        case .onACPower:
            return env.isOnACPower

        case .externalDisplayConnected:
            return env.hasExternalDisplay

        case .fileExists(let path):
            guard !path.isEmpty else { return false }
            let expanded = (path as NSString).expandingTildeInPath
            return env.existingFilePaths.contains(path) || env.existingFilePaths.contains(expanded)
        }
    }

    static func matchesSchedule(
        now: Date,
        calendar: Calendar,
        startMinutes: Int,
        endMinutes: Int,
        weekdays: Set<Int>
    ) -> Bool {
        let comps = calendar.dateComponents([.weekday, .hour, .minute], from: now)
        guard let weekday = comps.weekday, let hour = comps.hour, let minute = comps.minute else {
            return false
        }
        let currentMinutes = hour * 60 + minute

        if startMinutes == endMinutes {
            return weekdays.contains(weekday)
        } else if startMinutes < endMinutes {
            return weekdays.contains(weekday) && currentMinutes >= startMinutes && currentMinutes < endMinutes
        } else {
            // Overnight window (e.g., 22:00 -> 06:00).
            if currentMinutes >= startMinutes {
                return weekdays.contains(weekday)
            } else if currentMinutes < endMinutes {
                let previousWeekday = weekday == 1 ? 7 : weekday - 1
                return weekdays.contains(previousWeekday)
            }
            return false
        }
    }
}

enum KeepAwakeRequest {
    static let scheme = OpenRequest.scheme
    static let host = "keep-awake"

    enum Action: Equatable, Sendable {
        case on(minutes: Int?)
        case off
        case toggle
    }

    static func url(action: Action) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        switch action {
        case .on(let minutes):
            var items = [URLQueryItem(name: "action", value: "on")]
            if let minutes, minutes > 0 {
                items.append(URLQueryItem(name: "minutes", value: "\(minutes)"))
            }
            components.queryItems = items
        case .off:
            components.queryItems = [URLQueryItem(name: "action", value: "off")]
        case .toggle:
            components.queryItems = [URLQueryItem(name: "action", value: "toggle")]
        }
        return components.url
    }

    static func parse(from url: URL) -> Action? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, OpenRequest.acceptedSchemes.contains(scheme),
              components.host == host,
              let items = components.queryItems, !items.isEmpty
        else { return nil }

        var actionName: String?
        var minutes: Int?

        for item in items {
            switch item.name {
            case "action":
                guard actionName == nil else { return nil }
                actionName = item.value
            case "minutes":
                guard minutes == nil, let raw = item.value, let parsed = Int(raw), parsed > 0 else {
                    return nil
                }
                minutes = parsed
            default:
                return nil
            }
        }

        switch actionName {
        case "on": return .on(minutes: minutes)
        case "off": return minutes == nil ? .off : nil
        case "toggle": return minutes == nil ? .toggle : nil
        default: return nil
        }
    }
}
