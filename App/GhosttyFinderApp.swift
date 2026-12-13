import AppKit
import SwiftUI

@main
struct MusfixesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Settings {
            SettingsView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "hasLaunched") {
            defaults.set(true, forKey: "hasLaunched")
            AppModel.shared.setLaunchAtLogin(true)
            showSettings()
        }
        AppModel.shared.updateLoginRegistrationForCurrentLocation()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let paths = OpenRequest.paths(from: url) {
                open(paths)
            } else if let conversion = ConvertRequest.parse(from: url) {
                ConversionCoordinator.shared.convert(conversion.urls, to: conversion.format)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = "musfixes"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func open(_ urls: [URL]) {
        Task {
            do {
                let directories = try DirectoryResolver.directories(for: urls)
                guard let ghostty = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.mitchellh.ghostty") else {
                    throw LaunchError.ghosttyMissing
                }
                // Use Ghostty's native folder-open handler. Never send a file to Ghostty:
                // its file-open handler can execute scripts instead of opening a shell.
                for directory in directories {
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = true
                    try await NSWorkspace.shared.open([directory], withApplicationAt: ghostty, configuration: configuration)
                }
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t open Ghostty"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "OK")
                NSApplication.shared.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    enum LaunchError: LocalizedError {
        case ghosttyMissing
        var errorDescription: String? { "Install Ghostty in Applications, then try again." }
    }
}
