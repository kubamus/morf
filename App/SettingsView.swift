import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject private var model = AppModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 30)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("morf").font(.title2.bold())
                    Text("Finder shortcuts, new files, ⌘X/⌘V cut & paste, and fast conversion.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Picker("", selection: $model.selectedTab) {
                ForEach(AppModel.SettingsTab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch model.selectedTab {
                    case .general:
                        generalTab
                    case .menu:
                        ContextMenuSettingsView(model: model)
                    case .openIn:
                        openInTab
                    case .newFile:
                        NewFileSettingsView(model: model)
                    case .convert:
                        ConversionSettingsView(model: model)
                    case .awake:
                        KeepAwakeSettingsView(model: model)
                    }

                    if let message = model.errorMessage {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 4)
            }

            Divider()

            HStack {
                Button("Quit morf") { NSApplication.shared.terminate(nil) }
                Spacer()
                Button("Refresh Status", action: model.refresh)
            }
        }
        .padding(22)
        .frame(width: 560, height: 600)
        .onAppear(perform: model.refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                status("Finder extension enabled", enabled: model.finderEnabled)
                if !model.finderEnabled {
                    Text("Enable morf under General → Login Items & Extensions → File Providers. Some macOS versions list it under Finder Extensions.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Enable Finder Extension…", action: model.enableFinderExtension)
                }

                status("Accessibility enabled (for ⌘X / ⌘V in Finder)", enabled: model.accessibilityGranted)
                if !model.accessibilityGranted {
                    Text("Grant Accessibility permission so morf can turn ⌘X / ⌘V into Finder’s native Move while keeping normal text editing intact.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Grant Accessibility…", action: model.requestAccessibility)
                }

                status("ffmpeg installed (full video & audio formats)", enabled: model.ffmpegInstalled)
                if !model.ffmpegInstalled {
                    Text("Images, documents, and native macOS media work out of the box. Install ffmpeg (brew install ffmpeg) for WebP, WebM, MKV, GIF, MP3, and OGG.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 6) {
                Toggle(
                    "Cut and paste files in Finder (⌘X / ⌘V)",
                    isOn: Binding(get: { model.cutPasteEnabled }, set: { model.setCutPasteEnabled($0) })
                )
                Text("Uses Finder’s native Move (⌘⌥V) under the hood, preserving Undo (⌘Z) and conflict dialogs. Disabled automatically while renaming files or typing in search fields.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            Toggle(
                "Show morf in menu bar",
                isOn: Binding(get: { model.showMenuBarIcon }, set: { model.setShowMenuBarIcon($0) })
            )

            Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            if model.loginStatus == .requiresApproval {
                Button("Approve in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
            }

            Text("Closing this window keeps morf running in the background. Use the menu bar icon or open morf from Applications to return to settings.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var openInTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Open in Shortcuts").font(.headline)
                Spacer()
                Button("Add App…", action: model.addTargetFromPanel)
            }
            Text("Apps shown in Finder’s right-click menu. Choose Folder for terminals (opens parent folder for files) or Files & Folders for editors.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            if model.openTargets.isEmpty {
                Text("No apps configured. Add an app below to show “Open in” in Finder.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(model.openTargets.enumerated()), id: \.element.id) { index, target in
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: { target.isEnabled },
                                set: { model.setTargetEnabled(id: target.id, enabled: $0) }
                            ))
                            .labelsHidden()

                            Image(nsImage: model.icon(for: target))
                                .resizable()
                                .frame(width: 22, height: 22)

                            Text(target.name)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer()

                            Picker("", selection: Binding(
                                get: { target.mode },
                                set: { model.setTargetMode(id: target.id, mode: $0) }
                            )) {
                                ForEach(OpenTarget.TargetMode.allCases, id: \.self) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 122)

                            Button {
                                model.moveTarget(id: target.id, offset: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == 0)

                            Button {
                                model.moveTarget(id: target.id, offset: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == model.openTargets.count - 1)

                            Button {
                                model.removeTarget(id: target.id)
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
                }
            }

            let presets = model.availableInstalledPresets()
            if !presets.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Quick add installed apps:")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach(presets.prefix(5), id: \.preset.bundleIdentifier) { item in
                            Button("+ \(item.preset.name)") {
                                model.addPreset(item.preset, appURL: item.appURL)
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func status(_ title: String, enabled: Bool) -> some View {
        Label(title, systemImage: enabled ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(enabled ? Color.green : Color.secondary)
    }
}
