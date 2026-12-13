import AppKit
import FinderSync
import ServiceManagement
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    @Published var finderEnabled = false
    @Published var ghosttyInstalled = false
    @Published var ffmpegInstalled = false
    @Published var loginStatus = SMAppService.mainApp.status
    @Published var errorMessage: String?

    var launchAtLogin: Bool { loginStatus == .enabled || loginStatus == .requiresApproval }

    func refresh() {
        finderEnabled = FIFinderSyncController.isExtensionEnabled
        ghosttyInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.mitchellh.ghostty") != nil
        ffmpegInstalled = ToolLocator.ffmpegURL != nil
        loginStatus = SMAppService.mainApp.status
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
