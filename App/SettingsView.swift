import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject private var model = AppModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 34)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Open in Ghostty").font(.title2.bold())
                    Text("Your Finder folder, one click away.").foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 14) {
                status("Ghostty installed", enabled: model.ghosttyInstalled)
                status("Finder extension enabled", enabled: model.finderEnabled)
                if !model.finderEnabled {
                    Text("Enable Open in Ghostty under General → Login Items & Extensions → File Providers. Some macOS versions list it under Finder Extensions.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Enable Finder Extension…", action: model.enableFinderExtension)
                }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))

            Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            if model.loginStatus == .requiresApproval {
                Button("Approve in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
            }
            if let message = model.errorMessage {
                Text(message).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }

            Divider()
            Text("Right-click a folder or empty space in Finder and choose “Open in Ghostty”. For files, the containing folder opens. Multiple selections open once per folder.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Runs quietly in the menu bar. Closing this window keeps the app running.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Refresh Status", action: model.refresh)
            }
        }
        .padding(26).frame(width: 430)
        .onAppear(perform: model.refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }

    private func status(_ title: String, enabled: Bool) -> some View {
        Label(title, systemImage: enabled ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(enabled ? Color.green : Color.secondary)
    }
}
