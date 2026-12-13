import SwiftUI

struct ContextMenuSettingsView: View {
    @ObservedObject var model: AppModel
    @State private var editingAction: CustomAction?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Context Menu Actions").font(.headline)
                Spacer()
                Button("Add Custom Action…") {
                    editingAction = CustomAction(name: "", command: "")
                }
            }

            Text("Reorder and toggle all morf actions shown in Finder’s right-click menu. Add custom actions to run shell commands on selected files or folders.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 6) {
                ForEach(Array(model.contextMenuConfig.entries.enumerated()), id: \.element.id) { index, entry in
                    entryRow(entry: entry, index: index)
                }
            }
        }
        .sheet(item: $editingAction) { action in
            CustomActionEditorSheet(action: action) { updated in
                model.saveCustomAction(updated)
            }
        }
    }

    @ViewBuilder
    private func entryRow(entry: ContextMenuActionEntry, index: Int) -> some View {
        switch entry.kind {
        case .builtIn(let builtIn):
            HStack(spacing: 10) {
                Toggle("", isOn: Binding(
                    get: { entry.isEnabled },
                    set: { model.setContextMenuEntryEnabled(kind: entry.kind, enabled: $0) }
                ))
                .labelsHidden()

                Image(systemName: builtIn.symbolName)
                    .frame(width: 18)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 1) {
                    Text(builtIn.title)
                        .lineLimit(1)
                    Text(builtIn.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                reorderButtons(index: index)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))

        case .custom(let actionID):
            if let action = model.contextMenuConfig.customAction(id: actionID) {
                HStack(spacing: 10) {
                    Toggle("", isOn: Binding(
                        get: { entry.isEnabled },
                        set: { model.setContextMenuEntryEnabled(kind: entry.kind, enabled: $0) }
                    ))
                    .labelsHidden()

                    Image(systemName: action.symbolName)
                        .frame(width: 18)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(action.name)
                                .lineLimit(1)
                            Text("Custom")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                        Text(customSubtitle(for: action))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer()

                    reorderButtons(index: index)

                    Button("Edit…") {
                        editingAction = action
                    }
                    .controlSize(.small)

                    Button {
                        model.removeCustomAction(id: action.id)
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

    private func reorderButtons(index: Int) -> some View {
        HStack(spacing: 4) {
            Button {
                model.moveContextMenuEntry(index, by: -1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(index == 0)

            Button {
                model.moveContextMenuEntry(index, by: 1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .disabled(index == model.contextMenuConfig.entries.count - 1)
        }
    }

    private func customSubtitle(for action: CustomAction) -> String {
        let exts = action.normalizedExtensions.sorted()
        let scopePart: String
        if action.scope != .folders && !exts.isEmpty {
            scopePart = "\(action.scope.label) (\(exts.map { ".\($0)" }.joined(separator: ", ")))"
        } else {
            scopePart = action.scope.label
        }
        return "\(scopePart) · \(action.command)"
    }
}

private struct CustomActionEditorSheet: View {
    @State var action: CustomAction
    var onSave: (CustomAction) -> Bool
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Custom Context Menu Action").font(.headline)

            TextField("Menu label (e.g. Compress to ZIP)", text: $action.name)

            HStack(spacing: 12) {
                Text("Show for")
                    .foregroundStyle(.secondary)
                Picker("", selection: $action.scope) {
                    ForEach(CustomAction.TargetScope.allCases, id: \.self) { scope in
                        Text(scope.label).tag(scope)
                    }
                }
                .labelsHidden()
                .frame(width: 160)
                Spacer()
            }

            if action.scope != .folders {
                TextField("File extensions filter (optional, e.g. png, jpg, pdf)", text: $action.fileExtensions)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Icon")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(CustomAction.suggestedSymbols, id: \.self) { symbol in
                        Button {
                            action.symbolName = symbol
                        } label: {
                            Image(systemName: symbol)
                                .frame(width: 24, height: 24)
                                .background(
                                    action.symbolName == symbol ? Color.accentColor.opacity(0.2) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Shell command (zsh)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextEditor(text: $action.command)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 120)
                    .border(.secondary.opacity(0.3))
                Text("Use {path}, {paths}, {dir}, {name} (auto-quoted), or \"$@\" and $MORF_PATH / $MORF_PATHS / $MORF_DIR. Runs in the target folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        let validated = try action.validated()
                        if onSave(validated) {
                            dismiss()
                        } else {
                            error = "Could not save the custom action. Check that morf’s settings folder is writable."
                        }
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}
