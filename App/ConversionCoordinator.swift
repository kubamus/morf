import AppKit
import SwiftUI

@MainActor
final class ConversionCoordinator: ObservableObject {
    static let shared = ConversionCoordinator()

    struct JobState: Identifiable {
        let id: UUID
        let title: String
        let totalCount: Int
        var completedCount: Int
        var currentFileName: String
    }

    @Published private(set) var activeJobs: [JobState] = []

    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var progressPanel: NSPanel?
    private var panelShowTask: Task<Void, Never>?
    private var customConvertWindow: NSWindow?

    func convert(
        _ urls: [URL],
        to format: ConversionFormat,
        options: ConversionOptions? = nil
    ) {
        let jobID = UUID()
        let converter = FileConverter()
        let effectiveOptions = options ?? ConversionOptions(preferences: ConversionPreferences.load())
        let skipIfAlreadyInFormat = urls.count > 1

        let initialState = JobState(
            id: jobID,
            title: "Converting to \(format.displayName)",
            totalCount: urls.count,
            completedCount: 0,
            currentFileName: urls.first?.lastPathComponent ?? ""
        )
        insertJob(initialState)
        scheduleProgressPanelIfNeeded()

        tasks[jobID] = Task { [weak self] in
            var failures: [String] = []
            var createdURLs: [URL] = []

            for (index, inputURL) in urls.enumerated() {
                if Task.isCancelled { break }
                self?.updateJob(id: jobID, completedCount: index, currentFileName: inputURL.lastPathComponent)
                do {
                    let outputs = try await Task.detached(priority: .userInitiated) {
                        try await converter.convertAll(
                            inputURL: inputURL,
                            to: format,
                            skipIfAlreadyInFormat: skipIfAlreadyInFormat,
                            options: effectiveOptions
                        )
                    }.value
                    if !outputs.isEmpty {
                        createdURLs.append(contentsOf: outputs)
                        if effectiveOptions.effectiveMoveOriginalsToTrash,
                           !outputs.contains(where: { $0.standardizedFileURL == inputURL.standardizedFileURL })
                        {
                            try? FileManager.default.trashItem(at: inputURL, resultingItemURL: nil)
                        }
                    }
                } catch ConversionError.cancelled {
                    break
                } catch is CancellationError {
                    break
                } catch {
                    failures.append("\(inputURL.lastPathComponent): \(error.localizedDescription)")
                }
            }

            self?.finishJob(id: jobID)

            if effectiveOptions.effectiveRevealConvertedFiles, !createdURLs.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(createdURLs)
            }

            if !failures.isEmpty {
                self?.presentErrorAlert(actionDescription: "convert to \(format.displayName)", failures: failures)
            }
        }
    }

    func performImageAction(
        _ action: ImageAction,
        on urls: [URL],
        preferences: ConversionPreferences? = nil
    ) {
        let jobID = UUID()
        let converter = FileConverter()
        let effectivePrefs = (preferences ?? ConversionPreferences.load()).normalized()

        let initialState = JobState(
            id: jobID,
            title: action.progressTitle,
            totalCount: urls.count,
            completedCount: 0,
            currentFileName: urls.first?.lastPathComponent ?? ""
        )
        insertJob(initialState)
        scheduleProgressPanelIfNeeded()

        tasks[jobID] = Task { [weak self] in
            var failures: [String] = []
            var createdURLs: [URL] = []

            for (index, inputURL) in urls.enumerated() {
                if Task.isCancelled { break }
                self?.updateJob(id: jobID, completedCount: index, currentFileName: inputURL.lastPathComponent)
                do {
                    let output = try await Task.detached(priority: .userInitiated) {
                        try await converter.performImageAction(action, on: inputURL, preferences: effectivePrefs)
                    }.value
                    createdURLs.append(output)
                    if effectivePrefs.moveOriginalsToTrash,
                       output.standardizedFileURL != inputURL.standardizedFileURL
                    {
                        try? FileManager.default.trashItem(at: inputURL, resultingItemURL: nil)
                    }
                } catch ConversionError.cancelled {
                    break
                } catch is CancellationError {
                    break
                } catch {
                    failures.append("\(inputURL.lastPathComponent): \(error.localizedDescription)")
                }
            }

            self?.finishJob(id: jobID)

            if effectivePrefs.revealConvertedFiles, !createdURLs.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(createdURLs)
            }

            if !failures.isEmpty {
                self?.presentErrorAlert(actionDescription: action.displayTitle.lowercased(), failures: failures)
            }
        }
    }

    func presentCustomConvertDialog(for urls: [URL], preferredFormat: ConversionFormat? = nil) {
        guard let category = Self.sharedCategory(for: urls) else { return }
        let preferences = ConversionPreferences.load()

        let view = CustomConvertView(
            urls: urls,
            category: category,
            preferredFormat: preferredFormat,
            initialPreferences: preferences,
            onCancel: { [weak self] in
                self?.customConvertWindow?.close()
                self?.customConvertWindow = nil
            },
            onConvert: { [weak self] format, options in
                self?.customConvertWindow?.close()
                self?.customConvertWindow = nil
                self?.convert(urls, to: format, options: options)
            }
        )

        presentDialogWindow(title: "Convert with Options", rootView: view)
    }

    func presentImageDialog(_ kind: ImageDialogKind, for urls: [URL]) {
        guard !urls.isEmpty else { return }
        let preferences = ConversionPreferences.load()

        switch kind {
        case .resize:
            let view = ImageResizeDialogView(
                urls: urls,
                initialPreferences: preferences,
                onCancel: { [weak self] in
                    self?.customConvertWindow?.close()
                    self?.customConvertWindow = nil
                },
                onResize: { [weak self] resizeMode, prefs in
                    self?.customConvertWindow?.close()
                    self?.customConvertWindow = nil
                    self?.performImageAction(.resize(resizeMode), on: urls, preferences: prefs)
                }
            )
            presentDialogWindow(title: "Resize Image", rootView: view)

        case .compress:
            let view = ImageCompressDialogView(
                urls: urls,
                initialPreferences: preferences,
                onCancel: { [weak self] in
                    self?.customConvertWindow?.close()
                    self?.customConvertWindow = nil
                },
                onCompress: { [weak self] quality, format, prefs in
                    self?.customConvertWindow?.close()
                    self?.customConvertWindow = nil
                    self?.performImageAction(.compress(quality: quality, format: format), on: urls, preferences: prefs)
                }
            )
            presentDialogWindow(title: "Compress Image", rootView: view)
        }
    }

    private func presentDialogWindow<Content: View>(title: String, rootView: Content) {
        let window = NSWindow(contentViewController: NSHostingController(rootView: rootView))
        window.title = title
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        customConvertWindow?.close()
        customConvertWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    private static func sharedCategory(for urls: [URL]) -> FileCategory? {
        guard !urls.isEmpty else { return nil }
        let categories = urls.map(FileCategory.category(for:))
        guard let first = categories.first, let category = first,
              categories.allSatisfy({ $0 == category })
        else { return nil }
        return category
    }

    func cancelJob(id: UUID) {
        tasks[id]?.cancel()
    }

    private func insertJob(_ job: JobState) {
        activeJobs.append(job)
    }

    private func updateJob(id: UUID, completedCount: Int, currentFileName: String) {
        guard let idx = activeJobs.firstIndex(where: { $0.id == id }) else { return }
        activeJobs[idx].completedCount = completedCount
        activeJobs[idx].currentFileName = currentFileName
    }

    private func finishJob(id: UUID) {
        tasks[id] = nil
        activeJobs.removeAll { $0.id == id }
        if activeJobs.isEmpty {
            panelShowTask?.cancel()
            panelShowTask = nil
            progressPanel?.orderOut(nil)
        }
    }

    private func scheduleProgressPanelIfNeeded() {
        guard progressPanel?.isVisible != true, panelShowTask == nil else { return }
        panelShowTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self, !self.activeJobs.isEmpty else { return }
            self.showProgressPanel()
        }
    }

    private func showProgressPanel() {
        if progressPanel == nil {
            let hosting = NSHostingController(rootView: ConversionProgressView(coordinator: self))
            let panel = NSPanel(contentViewController: hosting)
            panel.title = "Working…"
            panel.styleMask = [.titled, .utilityWindow, .nonactivatingPanel]
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .transient]
            panel.center()
            progressPanel = panel
        }
        progressPanel?.orderFront(nil)
    }

    private func presentErrorAlert(actionDescription: String, failures: [String]) {
        let alert = NSAlert()
        alert.messageText = "Couldn’t \(actionDescription)"
        alert.informativeText = failures.prefix(5).joined(separator: "\n")
            + (failures.count > 5 ? "\n…and \(failures.count - 5) more." : "")
        alert.addButton(withTitle: "OK")
        NSApplication.shared.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

private struct ConversionProgressView: View {
    @ObservedObject var coordinator: ConversionCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(coordinator.activeJobs) { job in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(job.title)
                            .font(.headline)
                        Spacer()
                        if job.totalCount > 1 {
                            Text("\(min(job.completedCount + 1, job.totalCount)) of \(job.totalCount)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(job.currentFileName)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 10) {
                        if job.totalCount > 1 {
                            ProgressView(value: Double(job.completedCount), total: Double(job.totalCount))
                        } else {
                            ProgressView()
                                .progressViewStyle(.linear)
                        }
                        Button("Cancel") { coordinator.cancelJob(id: job.id) }
                            .controlSize(.small)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}
