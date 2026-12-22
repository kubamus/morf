import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct KeepAwakeSettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var controller = KeepAwakeController.shared
    @ObservedObject private var lidSleep = LidSleepController.shared
    @State private var editingTrigger: KeepAwakeTrigger?
    @State private var customMinutes: Int = 45
    @State private var showCustomTimer = false

    private var config: KeepAwakeConfiguration { controller.config }
    private var decision: KeepAwakeDecision { controller.decision }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            statusCard

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Automatic Triggers").font(.headline)
                    Spacer()
                    Button("Add Trigger…") {
                        editingTrigger = KeepAwakeTrigger(
                            name: "",
                            kind: .appRunning(appName: "", bundleIdentifier: nil, appPath: ""),
                            sleepMode: config.defaultSleepMode
                        )
                    }
                }

                Text("Automatically keep your Mac awake when specific apps or CLI processes run, on a schedule, on AC power, with an external display, or while a file exists.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if config.triggers.isEmpty {
                    Text("No triggers configured yet. Click “Add Trigger…” to create one.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 6) {
                        ForEach(config.triggers) { trigger in
                            triggerRow(trigger)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("Battery & Behavior").font(.subheadline.weight(.semibold))

                HStack {
                    Text("Default sleep mode")
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { config.defaultSleepMode },
                            set: { mode in updateConfig { $0.defaultSleepMode = mode } }
                        )
                    ) {
                        ForEach(KeepAwakeSleepMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 225)
                }

                HStack(spacing: 8) {
                    Toggle(
                        "Pause when battery drops to",
                        isOn: Binding(
                            get: { config.deactivateOnLowBattery },
                            set: { value in updateConfig { $0.deactivateOnLowBattery = value } }
                        )
                    )
                    Spacer()
                    TextField(
                        "20",
                        value: Binding(
                            get: { config.lowBatteryThreshold },
                            set: { value in updateConfig { $0.lowBatteryThreshold = value } }
                        ),
                        format: .number.grouping(.never)
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 48)
                    .multilineTextAlignment(.trailing)
                    .disabled(!config.deactivateOnLowBattery)
                    Text("%")
                        .foregroundStyle(.secondary)
                }

                Toggle(
                    "Pause whenever running on battery power",
                    isOn: Binding(
                        get: { config.deactivateOnBattery },
                        set: { value in updateConfig { $0.deactivateOnBattery = value } }
                    )
                )

                lidSleepSetting
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
        }
        .sheet(item: $editingTrigger) { trigger in
            KeepAwakeTriggerEditorSheet(
                trigger: trigger,
                isNew: !config.triggers.contains(where: { $0.id == trigger.id })
            ) { saved in
                updateConfig { cfg in
                    if let idx = cfg.triggers.firstIndex(where: { $0.id == saved.id }) {
                        cfg.triggers[idx] = saved
                    } else {
                        cfg.triggers.append(saved)
                    }
                }
            }
        }
    }

    private var lidSleepSetting: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(
                "Keep running with lid closed",
                isOn: Binding(
                    get: { config.keepRunningWithLidClosed },
                    set: { setKeepRunningWithLidClosed($0) }
                )
            )
            .disabled(lidSleep.isAuthorizing)

            Text("Applies whenever Keep Awake is active. The Mac can get hot, so don’t put it in a bag. Needs one-time administrator approval.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if lidSleep.hasPermission == false, config.keepRunningWithLidClosed || lidSleep.commandError != nil {
                HStack {
                    Text("Administrator permission is missing.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Authorize…") {
                        Task { _ = await lidSleep.authorize() }
                    }
                    .controlSize(.small)
                    .disabled(lidSleep.isAuthorizing)
                }
            }

            ForEach([lidSleep.authorizationError, lidSleep.commandError].compactMap { $0 }, id: \.self) { message in
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .task {
            if config.keepRunningWithLidClosed {
                await lidSleep.refreshPermission()
            }
        }
    }

    private func setKeepRunningWithLidClosed(_ enabled: Bool) {
        guard enabled else {
            lidSleep.clearAuthorizationError()
            updateConfig { $0.keepRunningWithLidClosed = false }
            return
        }
        Task {
            if await lidSleep.authorize() {
                updateConfig { $0.keepRunningWithLidClosed = true }
            }
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: statusSymbol)
                    .font(.system(size: 24))
                    .foregroundStyle(statusColor)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(statusHeadline)
                        .font(.headline)
                    Text(statusDetail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer()

                if controller.manualSession != nil {
                    Button("Stop") {
                        controller.stopManual()
                    }
                }
            }

            HStack(spacing: 6) {
                Button("Indefinitely") { controller.startManual(minutes: nil) }
                    .controlSize(.small)
                Button("30m") { controller.startManual(minutes: 30) }
                    .controlSize(.small)
                Button("1h") { controller.startManual(minutes: 60) }
                    .controlSize(.small)
                Button("2h") { controller.startManual(minutes: 120) }
                    .controlSize(.small)
                Button("Custom…") { showCustomTimer.toggle() }
                    .controlSize(.small)
                    .popover(isPresented: $showCustomTimer, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Custom Duration").font(.headline)
                            HStack(spacing: 8) {
                                TextField("45", value: $customMinutes, format: .number.grouping(.never))
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 64)
                                    .multilineTextAlignment(.trailing)
                                Text("minutes")
                                    .foregroundStyle(.secondary)
                            }
                            HStack {
                                Spacer()
                                Button("Start") {
                                    controller.startManual(minutes: max(1, customMinutes))
                                    showCustomTimer = false
                                }
                                .keyboardShortcut(.defaultAction)
                            }
                        }
                        .padding(14)
                        .frame(width: 210)
                    }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }

    private func triggerRow(_ trigger: KeepAwakeTrigger) -> some View {
        HStack(spacing: 10) {
            Toggle(
                "",
                isOn: Binding(
                    get: { trigger.isEnabled },
                    set: { enabled in
                        updateConfig { cfg in
                            if let idx = cfg.triggers.firstIndex(where: { $0.id == trigger.id }) {
                                cfg.triggers[idx].isEnabled = enabled
                            }
                        }
                    }
                )
            )
            .labelsHidden()

            Image(systemName: trigger.symbolName)
                .frame(width: 18)
                .foregroundStyle(trigger.isEnabled ? Color.accentColor : Color.secondary)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(trigger.name)
                        .lineLimit(1)
                    if trigger.sleepMode == .systemOnly {
                        Text("System Only")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                }
                Text(trigger.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Button("Edit…") {
                editingTrigger = trigger
            }
            .controlSize(.small)

            Button {
                updateConfig { cfg in
                    cfg.triggers.removeAll { $0.id == trigger.id }
                }
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    private var statusSymbol: String {
        if decision.isActive {
            return decision.sleepMode == .systemOnly ? "bolt.circle.fill" : "cup.and.saucer.fill"
        }
        if decision.pausedReason != nil {
            return "pause.circle.fill"
        }
        return "moon.zzz"
    }

    private var statusColor: Color {
        if decision.isActive { return .green }
        if decision.pausedReason != nil { return .orange }
        return .secondary
    }

    private var statusHeadline: String {
        if decision.isActive {
            let mode = decision.sleepMode?.shortLabel ?? "Awake"
            return "Keeping Mac Awake · \(mode)"
        }
        if let paused = decision.pausedReason {
            return paused
        }
        return "Keep Awake is Off"
    }

    private var statusDetail: String {
        if !decision.activeReasons.isEmpty {
            return "Active: \(decision.activeReasons.joined(separator: ", "))"
        }
        return "Start a manual session below or add automatic triggers."
    }

    private func updateConfig(_ change: (inout KeepAwakeConfiguration) -> Void) {
        if let error = controller.updateConfiguration(change) {
            model.errorMessage = error.localizedDescription
        } else {
            model.errorMessage = nil
        }
    }
}

// MARK: - Trigger Editor Sheet

private struct KeepAwakeTriggerEditorSheet: View {
    enum KindSelection: String, CaseIterable, Identifiable {
        case appRunning = "App Running"
        case processRunning = "CLI Process"
        case schedule = "Schedule"
        case onACPower = "AC Power"
        case externalDisplay = "External Display"
        case fileExists = "File Exists"

        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss

    let triggerID: UUID
    let isNew: Bool
    let isEnabled: Bool
    let onSave: (KeepAwakeTrigger) -> Void

    @State private var name: String
    @State private var kindSelection: KindSelection
    @State private var sleepMode: KeepAwakeSleepMode

    // App Running
    @State private var appName: String = ""
    @State private var appBundleID: String?
    @State private var appPath: String = ""

    // CLI Process
    @State private var processName: String = ""

    // Schedule
    @State private var startTime: Date
    @State private var endTime: Date
    @State private var weekdays: Set<Int> = [2, 3, 4, 5, 6]

    // File Exists
    @State private var filePath: String = "/tmp/morf-awake"

    private static let suggestedProcesses = ["ffmpeg", "xcodebuild", "cargo", "docker", "ollama", "rsync"]
    private static let weekdayOrder: [(day: Int, label: String)] = [
        (2, "M"), (3, "T"), (4, "W"), (5, "T"), (6, "F"), (7, "S"), (1, "S"),
    ]

    init(trigger: KeepAwakeTrigger, isNew: Bool, onSave: @escaping (KeepAwakeTrigger) -> Void) {
        self.triggerID = trigger.id
        self.isNew = isNew
        self.isEnabled = trigger.isEnabled
        self.onSave = onSave

        _name = State(initialValue: trigger.name)
        _sleepMode = State(initialValue: trigger.sleepMode)

        let defaultStart = Self.dateForMinutes(9 * 60)
        let defaultEnd = Self.dateForMinutes(17 * 60)

        switch trigger.kind {
        case .appRunning(let appName, let bundleID, let path):
            _kindSelection = State(initialValue: .appRunning)
            _appName = State(initialValue: appName)
            _appBundleID = State(initialValue: bundleID)
            _appPath = State(initialValue: path)
            _startTime = State(initialValue: defaultStart)
            _endTime = State(initialValue: defaultEnd)
        case .processRunning(let proc):
            _kindSelection = State(initialValue: .processRunning)
            _processName = State(initialValue: proc)
            _startTime = State(initialValue: defaultStart)
            _endTime = State(initialValue: defaultEnd)
        case .schedule(let start, let end, let days):
            _kindSelection = State(initialValue: .schedule)
            _startTime = State(initialValue: Self.dateForMinutes(start))
            _endTime = State(initialValue: Self.dateForMinutes(end))
            _weekdays = State(initialValue: days)
        case .onACPower:
            _kindSelection = State(initialValue: .onACPower)
            _startTime = State(initialValue: defaultStart)
            _endTime = State(initialValue: defaultEnd)
        case .externalDisplayConnected:
            _kindSelection = State(initialValue: .externalDisplay)
            _startTime = State(initialValue: defaultStart)
            _endTime = State(initialValue: defaultEnd)
        case .fileExists(let path):
            _kindSelection = State(initialValue: .fileExists)
            _filePath = State(initialValue: path)
            _startTime = State(initialValue: defaultStart)
            _endTime = State(initialValue: defaultEnd)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "Add Keep Awake Trigger" : "Edit Trigger")
                .font(.headline)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Trigger Type")
                    Spacer()
                    Picker("", selection: $kindSelection) {
                        ForEach(KindSelection.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }

                switch kindSelection {
                case .appRunning:
                    appRunningSection
                case .processRunning:
                    processRunningSection
                case .schedule:
                    scheduleSection
                case .onACPower:
                    Text("Keeps your Mac awake whenever it is plugged into AC power.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .externalDisplay:
                    Text("Keeps your Mac awake whenever an external monitor is connected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .fileExists:
                    fileExistsSection
                }

                Divider()

                HStack {
                    Text("Sleep Mode")
                    Spacer()
                    Picker("", selection: $sleepMode) {
                        ForEach(KeepAwakeSleepMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }

                HStack {
                    Text("Label")
                    Spacer()
                    TextField("Optional name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 210)
                }
            }
            .padding(14)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    let trigger = KeepAwakeTrigger(
                        id: triggerID,
                        name: name,
                        kind: buildKind(),
                        sleepMode: sleepMode,
                        isEnabled: isEnabled
                    ).normalized()
                    onSave(trigger)
                    dismiss()
                }
                .disabled(!canSave)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 430)
    }

    private var appRunningSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Application name (e.g. Xcode)", text: $appName)
                    .textFieldStyle(.roundedBorder)
                Button("Choose App…", action: chooseApp)
            }

            let running = runningRegularApps()
            if !running.isEmpty {
                Text("Currently running:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(running.prefix(8), id: \.bundleID) { app in
                            Button(app.name) {
                                appName = app.name
                                appBundleID = app.bundleID
                                appPath = app.path
                                if name.isEmpty { name = app.name }
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private var processRunningSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Process name (e.g. ffmpeg, cargo)", text: $processName)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 6) {
                ForEach(Self.suggestedProcesses, id: \.self) { proc in
                    Button(proc) {
                        processName = proc
                        if name.isEmpty { name = proc }
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private var scheduleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                DatePicker("From", selection: $startTime, displayedComponents: .hourAndMinute)
                DatePicker("To", selection: $endTime, displayedComponents: .hourAndMinute)
            }
            HStack(spacing: 6) {
                ForEach(Self.weekdayOrder, id: \.day) { item in
                    let selected = weekdays.contains(item.day)
                    Button {
                        if selected && weekdays.count > 1 {
                            weekdays.remove(item.day)
                        } else {
                            weekdays.insert(item.day)
                        }
                    } label: {
                        Text(item.label)
                            .font(.caption.weight(.semibold))
                            .frame(width: 26, height: 24)
                            .background(
                                selected ? Color.accentColor : Color.secondary.opacity(0.2),
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                            .foregroundStyle(selected ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            Text("Supports overnight windows (for example, 22:00 to 06:00).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var fileExistsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("/tmp/morf-awake", text: $filePath)
                .textFieldStyle(.roundedBorder)
            Text("Great for scripts: touch /tmp/morf-awake to keep awake, rm it when done.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var canSave: Bool {
        switch kindSelection {
        case .appRunning:
            return !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .processRunning:
            return !processName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .fileExists:
            return !filePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .schedule, .onACPower, .externalDisplay:
            return true
        }
    }

    private func buildKind() -> KeepAwakeTrigger.Kind {
        switch kindSelection {
        case .appRunning:
            return .appRunning(appName: appName, bundleIdentifier: appBundleID, appPath: appPath)
        case .processRunning:
            return .processRunning(processName: processName)
        case .schedule:
            return .schedule(
                startMinutes: Self.minutesFromDate(startTime),
                endMinutes: Self.minutesFromDate(endTime),
                weekdays: weekdays
            )
        case .onACPower:
            return .onACPower
        case .externalDisplay:
            return .externalDisplayConnected
        case .fileExists:
            return .fileExists(path: filePath)
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.title = "Choose Application"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, let appURL = panel.url else { return }
        let bundle = Bundle(url: appURL)
        appBundleID = bundle?.bundleIdentifier
        appPath = appURL.path
        appName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        if name.isEmpty { name = appName }
    }

    private struct RunningAppChoice {
        let name: String
        let bundleID: String
        let path: String
    }

    private func runningRegularApps() -> [RunningAppChoice] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular,
                  let bundleID = app.bundleIdentifier,
                  bundleID != Bundle.main.bundleIdentifier,
                  let localizedName = app.localizedName,
                  seen.insert(bundleID).inserted
            else { return nil }
            return RunningAppChoice(
                name: localizedName,
                bundleID: bundleID,
                path: app.bundleURL?.path ?? ""
            )
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func dateForMinutes(_ minutes: Int) -> Date {
        let comps = DateComponents(hour: minutes / 60, minute: minutes % 60)
        return Calendar.current.date(from: comps) ?? Date()
    }

    private static func minutesFromDate(_ date: Date) -> Int {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
    }
}
