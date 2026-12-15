import AppKit
import Combine

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    static let shared = MenuBarController()

    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var cancellables: Set<AnyCancellable> = []
    private var activeTriggerIDs: [UUID] = []
    private var isStarted = false

    private override init() {
        super.init()
    }

    func start() {
        guard !isStarted else {
            refresh()
            return
        }
        isStarted = true

        let appModel = AppModel.shared
        let keepAwake = KeepAwakeController.shared

        appModel.$showMenuBarIcon
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        keepAwake.$decision
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        keepAwake.$manualSession
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        refresh()
    }

    func stop() {
        cancellables.removeAll()
        removeStatusItem()
        isStarted = false
    }

    func refresh() {
        let showIcon = AppModel.shared.showMenuBarIcon
        let decision = KeepAwakeController.shared.decision

        guard showIcon else {
            removeStatusItem()
            return
        }

        let item: NSStatusItem
        if let existing = statusItem {
            item = existing
        } else {
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            statusMenu = menu
            statusItem = item
        }

        updateButtonAppearance(item: item, decision: decision)
        if let menu = statusMenu {
            populateMenu(menu, decision: decision)
        }
    }

    // MARK: - NSMenuDelegate

    nonisolated func menuWillOpen(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            KeepAwakeController.shared.evaluate()
            populateMenu(menu, decision: KeepAwakeController.shared.decision)
        }
    }

    // MARK: - Status Button & Menu

    private func updateButtonAppearance(item: NSStatusItem, decision: KeepAwakeDecision) {
        guard let button = item.button else { return }

        let symbolName: String
        if decision.isActive {
            symbolName = decision.sleepMode == .systemOnly ? "bolt.fill" : "cup.and.saucer.fill"
        } else {
            symbolName = "wand.and.stars"
        }
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "morf")
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading

        if decision.isActive,
           let session = KeepAwakeController.shared.manualSession,
           let expiresAt = session.expiresAt
        {
            let shortTime = Self.shortCountdown(until: expiresAt, now: Date())
            button.title = " \(shortTime)"
        } else {
            button.title = ""
        }

        if decision.isActive {
            button.toolTip = "morf · Awake (\(decision.activeReasons.joined(separator: ", ")))"
        } else if let paused = decision.pausedReason {
            button.toolTip = "morf · \(paused)"
        } else {
            button.toolTip = "morf"
        }
    }

    private func populateMenu(_ menu: NSMenu, decision: KeepAwakeDecision) {
        menu.removeAllItems()
        activeTriggerIDs = []

        let keepAwake = KeepAwakeController.shared

        if decision.isActive {
            let modeText = decision.sleepMode?.shortLabel ?? "Awake"
            let header = NSMenuItem(title: "Keeping Mac Awake · \(modeText)", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)

            // Manual / Timer section with quick buttons
            if let manualReason = decision.manualReason {
                let isTimed = keepAwake.manualSession?.expiresAt != nil
                let label = isTimed ? "Timer: \(manualReason)" : "Manual: Indefinitely"
                let timerInfo = NSMenuItem(title: label, action: nil, keyEquivalent: "")
                timerInfo.image = menuSymbol(isTimed ? "timer" : "infinity")
                timerInfo.isEnabled = false
                menu.addItem(timerInfo)

                if isTimed {
                    let add15 = NSMenuItem(title: "Extend +15 Minutes", action: #selector(extendKeepAwake(_:)), keyEquivalent: "")
                    add15.target = self
                    add15.tag = 15
                    add15.indentationLevel = 1
                    menu.addItem(add15)

                    let add30 = NSMenuItem(title: "Extend +30 Minutes", action: #selector(extendKeepAwake(_:)), keyEquivalent: "")
                    add30.target = self
                    add30.tag = 30
                    add30.indentationLevel = 1
                    menu.addItem(add30)
                }

                let stopItem = NSMenuItem(
                    title: isTimed ? "Stop Timer" : "Turn Off Manual Keep Awake",
                    action: #selector(stopKeepAwake),
                    keyEquivalent: ""
                )
                stopItem.target = self
                stopItem.indentationLevel = 1
                menu.addItem(stopItem)
            }

            // Active Trigger(s) section with quick disable button per trigger
            for trigger in decision.activeTriggers {
                activeTriggerIDs.append(trigger.id)
                let triggerInfo = NSMenuItem(
                    title: "Trigger: \(trigger.name)",
                    action: nil,
                    keyEquivalent: ""
                )
                triggerInfo.image = menuSymbol("bolt.fill")
                triggerInfo.isEnabled = false
                menu.addItem(triggerInfo)

                let disableItem = NSMenuItem(
                    title: "Disable “\(trigger.name)” Trigger",
                    action: #selector(disableActiveTrigger(_:)),
                    keyEquivalent: ""
                )
                disableItem.target = self
                disableItem.tag = activeTriggerIDs.count
                disableItem.indentationLevel = 1
                menu.addItem(disableItem)
            }

            menu.addItem(.separator())
        } else if let paused = decision.pausedReason {
            let pausedItem = NSMenuItem(title: paused, action: nil, keyEquivalent: "")
            pausedItem.image = menuSymbol("pause.circle")
            pausedItem.isEnabled = false
            menu.addItem(pausedItem)
            menu.addItem(.separator())
        }

        // Keep Awake quick-start submenu
        let awakeMenuItem = NSMenuItem(
            title: decision.isActive ? "Start New Timer" : "Keep Awake",
            action: nil,
            keyEquivalent: ""
        )
        awakeMenuItem.image = menuSymbol("cup.and.saucer")
        let awakeSubmenu = NSMenu(title: "Keep Awake")
        for (title, minutes) in [
            ("Indefinitely", 0),
            ("30 Minutes", 30),
            ("1 Hour", 60),
            ("2 Hours", 120),
            ("4 Hours", 240),
        ] {
            let item = NSMenuItem(title: title, action: #selector(startKeepAwake(_:)), keyEquivalent: "")
            item.target = self
            item.tag = minutes
            awakeSubmenu.addItem(item)
        }
        awakeSubmenu.addItem(.separator())
        let awakeSettingsItem = NSMenuItem(title: "Triggers & Settings…", action: #selector(openAwakeSettings), keyEquivalent: "")
        awakeSettingsItem.target = self
        awakeSubmenu.addItem(awakeSettingsItem)
        awakeMenuItem.submenu = awakeSubmenu
        menu.addItem(awakeMenuItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "Quit morf", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func menuSymbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }

    private static func shortCountdown(until expiresAt: Date, now: Date) -> String {
        let remaining = max(0, Int(expiresAt.timeIntervalSince(now).rounded(.up)))
        let hours = remaining / 3600
        let minutes = (remaining % 3600) / 60
        if hours > 0 {
            return minutes > 0 ? "\(hours)h\(minutes)m" : "\(hours)h"
        }
        return "\(max(1, minutes))m"
    }

    private func removeStatusItem() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            statusMenu = nil
        }
    }

    @objc private func startKeepAwake(_ sender: NSMenuItem) {
        KeepAwakeController.shared.startManual(minutes: sender.tag > 0 ? sender.tag : nil)
    }

    @objc private func extendKeepAwake(_ sender: NSMenuItem) {
        guard sender.tag > 0 else { return }
        KeepAwakeController.shared.extendManual(byMinutes: sender.tag)
    }

    @objc private func stopKeepAwake() {
        KeepAwakeController.shared.stopManual()
    }

    @objc private func disableActiveTrigger(_ sender: NSMenuItem) {
        let index = sender.tag - 1
        guard activeTriggerIDs.indices.contains(index) else { return }
        KeepAwakeController.shared.setTriggerEnabled(id: activeTriggerIDs[index], enabled: false)
    }

    @objc private func openAwakeSettings() {
        AppDelegate.shared?.showSettings(tab: .awake)
    }

    @objc private func openSettings() {
        AppDelegate.shared?.showSettings()
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
