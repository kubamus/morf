import AppKit
import SwiftUI

struct NewFileSettingsView: View {
    @ObservedObject var model: AppModel
    @State private var editing: NewFileType?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(
                    "Group right-click actions under “New File”",
                    isOn: Binding(
                        get: { model.newFileConfig.useSubmenu },
                        set: { enabled in model.updateNewFileConfig { $0.useSubmenu = enabled } }
                    )
                )
                Text("In Finder, choose View → Customize Toolbar to add the New File toolbar button. The toolbar also works in iCloud Drive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Text("File Types").font(.headline)
                Spacer()
                Button("Add File Type…") {
                    editing = NewFileType(fileExtension: "", baseName: "Untitled", menuTitle: "", enabled: true)
                }
            }

            Text("Enable types, edit starter templates, and reorder them. Leave the filename empty for dotfiles like .env or .gitignore.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 6) {
                ForEach(Array(model.newFileConfig.types.enumerated()), id: \.element.id) { index, type in
                    HStack(spacing: 8) {
                        Toggle(type.title, isOn: Binding(
                            get: { model.newFileConfig.types.first(where: { $0.id == type.id })?.enabled ?? false },
                            set: { enabled in
                                model.updateNewFileConfig { config in
                                    if let i = config.types.firstIndex(where: { $0.id == type.id }) {
                                        config.types[i].enabled = enabled
                                    }
                                }
                            }
                        ))

                        Spacer()

                        Text(".\(type.fileExtension)")
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)

                        Button {
                            model.moveNewFileType(index, by: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                        }
                        .buttonStyle(.borderless)
                        .disabled(index == 0)

                        Button {
                            model.moveNewFileType(index, by: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                        }
                        .buttonStyle(.borderless)
                        .disabled(index == model.newFileConfig.types.count - 1)

                        Button("Edit…") { editing = type }
                            .controlSize(.small)

                        Button {
                            model.updateNewFileConfig { $0.types.removeAll { $0.id == type.id } }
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
        .sheet(item: $editing) { type in
            NewFileTypeEditorSheet(type: type) { updated in
                model.saveNewFileType(updated)
            }
        }
    }
}

private struct NewFileTypeEditorSheet: View {
    @State var type: NewFileType
    var onSave: (NewFileType) -> Bool
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("File Type").font(.headline)
            TextField("Extension (e.g. txt or tsx)", text: $type.fileExtension)
            TextField("Menu label", text: $type.menuTitle)
            TextField("Default filename (empty for dotfiles)", text: $type.baseName)
            Text("Starter template")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            TextEditor(text: $type.template)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 160)
                .border(.secondary.opacity(0.3))
            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        let validated = try type.validated()
                        if onSave(validated) {
                            dismiss()
                        } else {
                            error = "Could not save the file type. Check that morf’s settings folder is writable."
                        }
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
