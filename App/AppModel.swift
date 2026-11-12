import AppKit
import FinderSync
import ServiceManagement
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    @Published var finderEnabled = false
    @Published var ghosttyInstalled = false
    @Published var loginStatus = SMAppService.mainApp.status
    @Published var errorMessage: String?

    var launchAtLogin: Bool { loginStatus == .enabled || loginStatus == .requiresApproval }

    func refresh() {
        finderEnabled = FIFinderSyncController.isExtensionEnabled
        ghosttyInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.mitchellh.ghostty") != nil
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
}
