import AppKit
import SwiftUI

@MainActor
final class ConversionCoordinator: ObservableObject {
    static let shared = ConversionCoordinator()

    struct JobState: Identifiable {
        let id: UUID
        let format: ConversionFormat
        let totalCount: Int
        var completedCount: Int
        var currentFileName: String
    }

    @Published private(set) var activeJobs: [JobState] = []

    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var progressPanel: NSPanel?
    private var panelShowTask: Task<Void, Never>?

    func convert(_ urls: [URL], to format: ConversionFormat) {
        let jobID = UUID()
        let converter = FileConverter()
        let skipIfAlreadyInFormat = urls.count > 1

        let initialState = JobState(
            id: jobID,
            format: format,
            totalCount: urls.count,
            completedCount: 0,
            currentFileName: urls.first?.lastPathComponent ?? ""
        )
        insertJob(initialState)
        scheduleProgressPanelIfNeeded()

        tasks[jobID] = Task { [weak self] in
            var failures: [String] = []
            for (index, inputURL) in urls.enumerated() {
                if Task.isCancelled { break }
                self?.updateJob(id: jobID, completedCount: index, currentFileName: inputURL.lastPathComponent)
                do {
                    _ = try await Task.detached(priority: .userInitiated) {
                        try await converter.convert(
                            inputURL: inputURL,
                            to: format,
                            skipIfAlreadyInFormat: skipIfAlreadyInFormat
                        )
                    }.value
                } catch ConversionError.cancelled {
                    break
                } catch is CancellationError {
                    break
                } catch {
                    failures.append("\(inputURL.lastPathComponent): \(error.localizedDescription)")
                }
            }

            self?.finishJob(id: jobID)

            if !failures.isEmpty {
                self?.presentErrorAlert(format: format, failures: failures)
            }
        }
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
            panel.title = "Converting…"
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

    private func presentErrorAlert(format: ConversionFormat, failures: [String]) {
        let alert = NSAlert()
        alert.messageText = "Couldn’t convert to \(format.displayName)"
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
                        Text("Converting to \(job.format.displayName)")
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
