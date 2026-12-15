import AppKit
import FinderSync
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    private static let cutPasteDefaultsKey = "cutPasteEnabled"
    private static let showMenuBarIconDefaultsKey = "showMenuBarIcon"

    enum SettingsTab: String, CaseIterable, Hashable {
        case general = "General"
        case menu = "Menu"
        case openIn = "Open in"
        case newFile = "New File"
        case convert = "Convert"
        case awake = "Awake"
    }

    @Published var selectedTab: SettingsTab = .general
    @Published var finderEnabled = false
    @Published var accessibilityGranted = false
    @Published var cutPasteEnabled: Bool
    @Published var showMenuBarIcon: Bool
    @Published var ffmpegInstalled = false
    @Published var loginStatus = SMAppService.mainApp.status
    @Published var openTargets: [OpenTarget]
    @Published var newFileConfig: NewFileConfiguration
    @Published var contextMenuConfig: ContextMenuConfiguration
    @Published var conversionPreferences: ConversionPreferences
    @Published var errorMessage: String?

    var launchAtLogin: Bool { loginStatus == .enabled || loginStatus == .requiresApproval }

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.cutPasteDefaultsKey) == nil {
            defaults.set(true, forKey: Self.cutPasteDefaultsKey)
        }
        if defaults.object(forKey: Self.showMenuBarIconDefaultsKey) == nil {
            defaults.set(true, forKey: Self.showMenuBarIconDefaultsKey)
        }
        self.cutPasteEnabled = defaults.bool(forKey: Self.cutPasteDefaultsKey)
        self.showMenuBarIcon = defaults.bool(forKey: Self.showMenuBarIconDefaultsKey)
        self.openTargets = OpenTargetStore.load()
        self.newFileConfig = (try? NewFileConfiguration.load()) ?? NewFileConfiguration()
        self.contextMenuConfig = ContextMenuConfiguration.load()
        self.conversionPreferences = ConversionPreferences.load()
    }

    func refresh() {
        finderEnabled = FIFinderSyncController.isExtensionEnabled
        accessibilityGranted = FinderCutPasteController.isAccessibilityTrusted
        ffmpegInstalled = ToolLocator.ffmpegURL != nil
        loginStatus = SMAppService.mainApp.status
        openTargets = OpenTargetStore.load()
        newFileConfig = (try? NewFileConfiguration.load()) ?? NewFileConfiguration()
        contextMenuConfig = ContextMenuConfiguration.load()
        conversionPreferences = ConversionPreferences.load()
        KeepAwakeController.shared.reloadConfiguration()
        syncCutPasteController()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        errorMessage = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            errorMessage = error.localizedDescription
        }
        refresh()
    }

    func enableFinderExtension() {
        FIFinderSyncController.showExtensionManagementInterface()
    }

    func setShowMenuBarIcon(_ enabled: Bool) {
        showMenuBarIcon = enabled
        UserDefaults.standard.set(enabled, forKey: Self.showMenuBarIconDefaultsKey)
        MenuBarController.shared.refresh()
    }

    func setCutPasteEnabled(_ enabled: Bool) {
        cutPasteEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.cutPasteDefaultsKey)
        if enabled && !FinderCutPasteController.isAccessibilityTrusted {
            FinderCutPasteController.promptAccessibilityPermission()
        }
        syncCutPasteController()
    }

    func requestAccessibility() {
        FinderCutPasteController.promptAccessibilityPermission()
        FinderCutPasteController.openAccessibilitySettings()
    }

    func syncCutPasteController() {
        accessibilityGranted = FinderCutPasteController.isAccessibilityTrusted
        if cutPasteEnabled && accessibilityGranted {
            _ = FinderCutPasteController.shared.start()
        } else {
            FinderCutPasteController.shared.stop()
        }
    }

    // MARK: - Open in Targets

    func availableInstalledPresets() -> [(preset: OpenTarget.Preset, appURL: URL)] {
        let existingBundleIDs = Set(openTargets.compactMap(\.bundleIdentifier))
        let existingPaths = Set(openTargets.map(\.appPath))
        return OpenTarget.popularPresets.compactMap { preset in
            guard !existingBundleIDs.contains(preset.bundleIdentifier),
                  let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: preset.bundleIdentifier),
                  !existingPaths.contains(appURL.path)
            else { return nil }
            return (preset, appURL)
        }
    }

    func addPreset(_ preset: OpenTarget.Preset, appURL: URL) {
        let target = OpenTarget(
            name: preset.name,
            appPath: appURL.path,
            bundleIdentifier: preset.bundleIdentifier,
            mode: preset.mode,
            isEnabled: true
        )
        openTargets.append(target)
        saveOpenTargets()
    }

    func addTargetFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Choose Application"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, let appURL = panel.url else { return }
        let bundle = Bundle(url: appURL)
        let bundleID = bundle?.bundleIdentifier
        let displayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        let mode = OpenTarget.recommendedMode(bundleIdentifier: bundleID, name: displayName)

        let target = OpenTarget(
            name: displayName,
            appPath: appURL.path,
            bundleIdentifier: bundleID,
            mode: mode,
            isEnabled: true
        )
        openTargets.append(target)
        saveOpenTargets()
    }

    func setTargetEnabled(id: UUID, enabled: Bool) {
        guard let idx = openTargets.firstIndex(where: { $0.id == id }) else { return }
        openTargets[idx].isEnabled = enabled
        saveOpenTargets()
    }

    func setTargetMode(id: UUID, mode: OpenTarget.TargetMode) {
        guard let idx = openTargets.firstIndex(where: { $0.id == id }) else { return }
        openTargets[idx].mode = mode
        saveOpenTargets()
    }

    func moveTarget(id: UUID, offset: Int) {
        guard let idx = openTargets.firstIndex(where: { $0.id == id }) else { return }
        let newIndex = idx + offset
        guard openTargets.indices.contains(newIndex) else { return }
        let item = openTargets.remove(at: idx)
        openTargets.insert(item, at: newIndex)
        saveOpenTargets()
    }

    func removeTarget(id: UUID) {
        openTargets.removeAll { $0.id == id }
        saveOpenTargets()
    }

    func icon(for target: OpenTarget) -> NSImage {
        if FileManager.default.fileExists(atPath: target.appPath) {
            return NSWorkspace.shared.icon(forFile: target.appPath)
        }
        if let id = target.bundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .application)
    }

    private func saveOpenTargets() {
        errorMessage = nil
        do {
            try OpenTargetStore.save(openTargets)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - New File Configuration

    @discardableResult
    func updateNewFileConfig(_ change: (inout NewFileConfiguration) -> Void) -> Bool {
        let previous = newFileConfig
        change(&newFileConfig)
        do {
            try newFileConfig.save()
            errorMessage = nil
            return true
        } catch {
            newFileConfig = previous
            errorMessage = error.localizedDescription
            return false
        }
    }

    func moveNewFileType(_ index: Int, by offset: Int) {
        let destination = index + offset
        guard newFileConfig.types.indices.contains(index),
              newFileConfig.types.indices.contains(destination)
        else { return }
        updateNewFileConfig { $0.types.swapAt(index, destination) }
    }

    func saveNewFileType(_ updated: NewFileType) -> Bool {
        updateNewFileConfig { config in
            if let idx = config.types.firstIndex(where: { $0.id == updated.id }) {
                config.types[idx] = updated
            } else {
                config.types.append(updated)
            }
        }
    }

    // MARK: - Context Menu & Custom Actions

    @discardableResult
    func updateContextMenuConfig(_ change: (inout ContextMenuConfiguration) -> Void) -> Bool {
        let previous = contextMenuConfig
        change(&contextMenuConfig)
        contextMenuConfig = contextMenuConfig.normalized()
        do {
            try contextMenuConfig.save()
            errorMessage = nil
            return true
        } catch {
            contextMenuConfig = previous
            errorMessage = error.localizedDescription
            return false
        }
    }

    func setContextMenuEntryEnabled(kind: ContextMenuActionEntry.Kind, enabled: Bool) {
        updateContextMenuConfig { config in
            if let idx = config.entries.firstIndex(where: { $0.kind == kind }) {
                config.entries[idx].isEnabled = enabled
            }
        }
    }

    func moveContextMenuEntry(_ index: Int, by offset: Int) {
        let destination = index + offset
        guard contextMenuConfig.entries.indices.contains(index),
              contextMenuConfig.entries.indices.contains(destination)
        else { return }
        updateContextMenuConfig { $0.entries.swapAt(index, destination) }
    }

    func saveCustomAction(_ updated: CustomAction) -> Bool {
        updateContextMenuConfig { config in
            if let idx = config.customActions.firstIndex(where: { $0.id == updated.id }) {
                config.customActions[idx] = updated
            } else {
                config.customActions.append(updated)
                config.entries.append(ContextMenuActionEntry(kind: .custom(updated.id), isEnabled: true))
            }
        }
    }

    func removeCustomAction(id: UUID) {
        updateContextMenuConfig { config in
            config.customActions.removeAll { $0.id == id }
            config.entries.removeAll { $0.kind == .custom(id) }
        }
    }

    // MARK: - Conversion Preferences

    @discardableResult
    func updateConversionPreferences(_ change: (inout ConversionPreferences) -> Void) -> Bool {
        let previous = conversionPreferences
        change(&conversionPreferences)
        conversionPreferences = conversionPreferences.normalized()
        do {
            try conversionPreferences.save()
            errorMessage = nil
            return true
        } catch {
            conversionPreferences = previous
            errorMessage = error.localizedDescription
            return false
        }
    }

    func resetConversionPreferences() {
        updateConversionPreferences { $0 = ConversionPreferences() }
    }

    /// A renamed/moved app needs its login item to point at the new bundle path.
    /// Preserve an explicitly disabled login item rather than enabling it again.
    func updateLoginRegistrationForCurrentLocation() {
        let defaults = UserDefaults.standard
        let path = Bundle.main.bundleURL.path
        guard defaults.string(forKey: "loginItemAppPath") != path else { return }
        do {
            if launchAtLogin {
                try SMAppService.mainApp.unregister()
                try SMAppService.mainApp.register()
            }
            defaults.set(path, forKey: "loginItemAppPath")
        } catch {
            errorMessage = error.localizedDescription
        }
        refresh()
    }
}
