import Foundation

enum CustomActionRunner {
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func expandedCommand(_ command: String, urls: [URL], workingDirectory: URL) -> String {
        let firstPath = urls.first?.path ?? workingDirectory.path
        let firstName = urls.first?.lastPathComponent ?? workingDirectory.lastPathComponent
        let joinedPaths = urls.map { shellQuote($0.path) }.joined(separator: " ")

        return command
            .replacingOccurrences(of: "{paths}", with: joinedPaths)
            .replacingOccurrences(of: "{path}", with: shellQuote(firstPath))
            .replacingOccurrences(of: "{dir}", with: shellQuote(workingDirectory.path))
            .replacingOccurrences(of: "{name}", with: shellQuote(firstName))
    }

    @discardableResult
    static func run(_ action: CustomAction, urls: [URL]) async throws -> String {
        let validated = try action.validated()
        guard let firstURL = urls.first, urls.allSatisfy(\.isFileURL) else {
            throw DirectoryResolver.ResolutionError.notLocal
        }

        let workingDirectory: URL
        if let resolved = try? DirectoryResolver.directories(for: [firstURL]).first {
            workingDirectory = resolved
        } else {
            workingDirectory = firstURL.deletingLastPathComponent()
        }

        let script = expandedCommand(validated.command, urls: urls, workingDirectory: workingDirectory)

        final class ProcessBox: @unchecked Sendable {
            let process = Process()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            let lock = NSLock()
            var stdoutData = Data()
            var stderrData = Data()

            func appendStdout(_ chunk: Data) {
                guard !chunk.isEmpty else { return }
                lock.lock()
                stdoutData.append(chunk)
                lock.unlock()
            }

            func appendStderr(_ chunk: Data) {
                guard !chunk.isEmpty else { return }
                lock.lock()
                stderrData.append(chunk)
                lock.unlock()
            }

            func readOutputs() -> (stdout: String, stderr: String) {
                lock.lock()
                let out = stdoutData
                let err = stderrData
                lock.unlock()
                let outStr = String(data: out, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let errStr = String(data: err, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return (outStr, errStr)
            }
        }

        let box = ProcessBox()
        box.process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // Pass selected paths as positional arguments ("$@") after "--".
        box.process.arguments = ["-c", script, "--"] + urls.map(\.path)
        box.process.currentDirectoryURL = workingDirectory

        var env = ProcessInfo.processInfo.environment
        let extraPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let currentPath = env["PATH"] ?? ""
        let existingComponents = Set(currentPath.split(separator: ":").map(String.init))
        let missingPaths = extraPaths.filter { !existingComponents.contains($0) }
        if !missingPaths.isEmpty {
            env["PATH"] = (missingPaths + (currentPath.isEmpty ? [] : [currentPath])).joined(separator: ":")
        }
        env["MORF_PATH"] = firstURL.path
        env["MORF_PATHS"] = urls.map(\.path).joined(separator: "\n")
        env["MORF_DIR"] = workingDirectory.path
        env["MORF_NAME"] = firstURL.lastPathComponent
        box.process.environment = env

        box.process.standardOutput = box.stdoutPipe
        box.process.standardError = box.stderrPipe

        box.stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                box.appendStdout(chunk)
            }
        }
        box.stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                box.appendStderr(chunk)
            }
        }

        let (exitCode, stdoutText, stderrText): (Int32, String, String) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                box.process.terminationHandler = { proc in
                    box.stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    box.stderrPipe.fileHandleForReading.readabilityHandler = nil
                    box.appendStdout(box.stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                    box.appendStderr(box.stderrPipe.fileHandleForReading.readDataToEndOfFile())
                    let outputs = box.readOutputs()
                    continuation.resume(returning: (proc.terminationStatus, outputs.stdout, outputs.stderr))
                }
                do {
                    try box.process.run()
                } catch {
                    box.stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    box.stderrPipe.fileHandleForReading.readabilityHandler = nil
                    box.process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if box.process.isRunning {
                box.process.terminate()
            }
        }

        guard exitCode == 0 else {
            let detail = !stderrText.isEmpty
                ? stderrText
                : (!stdoutText.isEmpty ? stdoutText : "Command exited with status \(exitCode).")
            throw CustomActionError.executionFailed(detail)
        }

        return stdoutText
    }
}
