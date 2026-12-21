import AppKit
import SwiftUI

@main
struct MorfApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Settings {
            SettingsView()
        }
        .commands {
            CommandGroup(replacing: .appTermination) {}
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    private var settingsWindow: NSWindow?

    override init() {
        super.init()
        Self.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        OpenTargetStore.syncToExtensionContainer()
        NewFileConfiguration.syncToExtensionContainer()
        ContextMenuConfiguration.syncToExtensionContainer()
        ConversionPreferences.syncToExtensionContainer()

        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "hasLaunched") {
            defaults.set(true, forKey: "hasLaunched")
            AppModel.shared.setLaunchAtLogin(true)
            showSettings()
        }
        AppModel.shared.updateLoginRegistrationForCurrentLocation()
        AppModel.shared.syncCutPasteController()
        KeepAwakeController.shared.start()
        MenuBarController.shared.start()
        disableCommandQ()
    }

    func applicationWillTerminate(_ notification: Notification) {
        MenuBarController.shared.stop()
        KeepAwakeController.shared.stop()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let openRequest = OpenRequest.parse(from: url) {
                open(openRequest.urls, targetID: openRequest.targetID)
            } else if let conversion = ConvertRequest.parse(from: url) {
                ConversionCoordinator.shared.convert(conversion.urls, to: conversion.format)
            } else if let optionsPayload = ConvertRequest.parseOptions(from: url) {
                ConversionCoordinator.shared.presentCustomConvertDialog(
                    for: optionsPayload.urls,
                    preferredFormat: optionsPayload.format
                )
            } else if ConvertRequest.isSettingsRequest(url) {
                AppModel.shared.selectedTab = .convert
                showSettings()
            } else if let imageDialog = ImageDialogRequest.parse(from: url) {
                ConversionCoordinator.shared.presentImageDialog(imageDialog.kind, for: imageDialog.urls)
            } else if let imageAction = ImageActionRequest.parse(from: url) {
                ConversionCoordinator.shared.performImageAction(imageAction.action, on: imageAction.urls)
            } else if let newFile = NewFileRequest.parse(from: url) {
                createNewFile(typeID: newFile.typeID, targetURL: newFile.targetURL)
            } else if NewFileRequest.isSettingsRequest(url) {
                AppModel.shared.selectedTab = .newFile
                showSettings()
            } else if let copyPaths = CopyPathRequest.parse(from: url) {
                copyPathsToPasteboard(copyPaths)
            } else if let customAction = CustomActionRequest.parse(from: url) {
                runCustomAction(id: customAction.actionID, urls: customAction.urls)
            } else if let keepAwake = KeepAwakeRequest.parse(from: url) {
                KeepAwakeController.shared.handleRequest(keepAwake)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func showSettings(tab: AppModel.SettingsTab? = nil) {
        if let tab {
            AppModel.shared.selectedTab = tab
        }
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = "morf"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        settingsWindow?.orderFrontRegardless()
        disableCommandQ()
    }

    private func disableCommandQ() {
        guard let mainMenu = NSApplication.shared.mainMenu else { return }
        stripQuitKeyEquivalent(in: mainMenu)
    }

    private func stripQuitKeyEquivalent(in menu: NSMenu) {
        for item in menu.items {
            if item.action == #selector(NSApplication.terminate(_:))
                || (item.keyEquivalent.lowercased() == "q" && item.keyEquivalentModifierMask.contains(.command))
            {
                item.keyEquivalent = ""
                item.keyEquivalentModifierMask = []
            }
            if let submenu = item.submenu {
                stripQuitKeyEquivalent(in: submenu)
            }
        }
    }

    func open(_ urls: [URL], targetID: UUID?) {
        Task {
            let target = resolveTarget(id: targetID)
            do {
                guard let appURL = resolveApplicationURL(for: target) else {
                    throw LaunchError.appMissing(target.name)
                }

                switch target.mode {
                case .directory:
                    // Send only resolved directories to terminal apps so scripts are never executed.
                    let directories = try DirectoryResolver.directories(for: urls)
                    for directory in directories {
                        let configuration = NSWorkspace.OpenConfiguration()
                        configuration.activates = true
                        try await NSWorkspace.shared.open([directory], withApplicationAt: appURL, configuration: configuration)
                    }
                case .selection:
                    let localURLs = urls.filter { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
                    guard !localURLs.isEmpty else {
                        throw DirectoryResolver.ResolutionError.notLocal
                    }
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = true
                    try await NSWorkspace.shared.open(localURLs, withApplicationAt: appURL, configuration: configuration)
                }
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t open \(target.name)"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "OK")
                NSApplication.shared.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    private func createNewFile(typeID: String, targetURL: URL) {
        do {
            let config = try NewFileConfiguration.load()
            guard let type = config.types.first(where: { $0.id == typeID }) else {
                throw NewFileError.invalidConfiguration
            }
            let directories = try DirectoryResolver.directories(for: [targetURL])
            guard let directory = directories.first else {
                throw NewFileError.notDirectory
            }
            let created = try NewFileCreator.create(type: type, in: directory)
            NSWorkspace.shared.activateFileViewerSelecting([created])
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t create the file"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            NSApplication.shared.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    private func copyPathsToPasteboard(_ urls: [URL]) {
        let text = CopyPathRequest.clipboardText(for: urls)
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func runCustomAction(id: UUID, urls: [URL]) {
        let config = ContextMenuConfiguration.load()
        guard let action = config.customAction(id: id) else {
            let alert = NSAlert()
            alert.messageText = "Couldn’t run custom action"
            alert.informativeText = CustomActionError.actionNotFound.localizedDescription
            alert.addButton(withTitle: "OK")
            NSApplication.shared.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }

        Task {
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try await CustomActionRunner.run(action, urls: urls)
                }.value
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t run “\(action.name)”"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "OK")
                NSApplication.shared.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    private func resolveTarget(id: UUID?) -> OpenTarget {
        let targets = OpenTargetStore.load()
        if let id, let match = targets.first(where: { $0.id == id }) {
            return match
        }
        return targets.first(where: \.isEnabled) ?? .ghosttyDefault
    }

    private func resolveApplicationURL(for target: OpenTarget) -> URL? {
        if !target.appPath.isEmpty, FileManager.default.fileExists(atPath: target.appPath) {
            return URL(fileURLWithPath: target.appPath)
        }
        if let bundleID = target.bundleIdentifier {
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        }
        return nil
    }

    enum LaunchError: LocalizedError {
        case appMissing(String)
        var errorDescription: String? {
            switch self {
            case .appMissing(let name):
                return "Install \(name) in Applications or update its path in morf settings, then try again."
            }
        }
    }
}
