import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ConversionError: LocalizedError, Sendable {
    case unsupportedInput(String)
    case directoryNotSupported(String)
    case toolRequired(tool: String, format: ConversionFormat)
    case conversionFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unsupportedInput(let name):
            return "“\(name)” is not a supported file type for this conversion."
        case .directoryNotSupported(let name):
            return "“\(name)” is a folder and cannot be converted."
        case .toolRequired(let tool, let format):
            return "Install \(tool) (for example: brew install \(tool)) to convert to \(format.displayName)."
        case .conversionFailed(let detail):
            return detail
        case .cancelled:
            return "Conversion was cancelled."
        }
    }
}

enum ToolLocator {
    private static let standardSearchDirs = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/opt/local/bin",
    ]

    static func locate(_ name: String) -> URL? {
        let fm = FileManager.default
        let envDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        var seen = Set<String>()
        for dir in standardSearchDirs + envDirs {
            guard seen.insert(dir).inserted else { continue }
            let path = URL(fileURLWithPath: dir).appendingPathComponent(name).path
            if fm.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    static var ffmpegURL: URL? { locate("ffmpeg") }
    static var cwebpURL: URL? { locate("cwebp") }
    static var afconvertURL: URL? { locate("afconvert") }
    static var textutilURL: URL? { locate("textutil") }
}

struct FileConverter: Sendable {
    let ffmpegURL: URL?
    let cwebpURL: URL?
    let afconvertURL: URL?
    let textutilURL: URL?

    init(
        ffmpegURL: URL? = ToolLocator.ffmpegURL,
        cwebpURL: URL? = ToolLocator.cwebpURL,
        afconvertURL: URL? = ToolLocator.afconvertURL,
        textutilURL: URL? = ToolLocator.textutilURL
    ) {
        self.ffmpegURL = ffmpegURL
        self.cwebpURL = cwebpURL
        self.afconvertURL = afconvertURL
        self.textutilURL = textutilURL
    }

    /// Converts a single file into `format`, saving alongside the input file with a unique name.
    /// Returns the created output URL, or `nil` if skipped because the input is already in the target format
    /// when `skipIfAlreadyInFormat` is true.
    func convert(
        inputURL: URL,
        to format: ConversionFormat,
        skipIfAlreadyInFormat: Bool = false
    ) async throws -> URL? {
        try Task.checkCancellation()

        let values = try inputURL.resourceValues(forKeys: [.isDirectoryKey])
        if values.isDirectory == true {
            throw ConversionError.directoryNotSupported(inputURL.lastPathComponent)
        }

        if skipIfAlreadyInFormat, format.sourceAliases.contains(inputURL.pathExtension.lowercased()) {
            return nil
        }

        guard let category = FileCategory.category(for: inputURL) else {
            throw ConversionError.unsupportedInput(inputURL.lastPathComponent)
        }

        let outputURL = OutputPathResolver.uniqueOutputURL(for: inputURL, format: format)

        do {
            switch category {
            case .image:
                try await convertImage(from: inputURL, to: outputURL, format: format)
            case .video:
                try await convertVideo(from: inputURL, to: outputURL, format: format)
            case .audio:
                try await convertAudio(from: inputURL, to: outputURL, format: format)
            case .document:
                try await convertDocument(from: inputURL, to: outputURL, format: format)
            }
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            if error is CancellationError {
                throw ConversionError.cancelled
            }
            throw error
        }

        try Task.checkCancellation()
        return outputURL
    }

    // MARK: - Images

    private func convertImage(from input: URL, to output: URL, format: ConversionFormat) async throws {
        if format == .pdf {
            try convertImageToPDF(from: input, to: output)
            return
        }

        if format == .webp {
            if Self.imageIOSupportsWriting("org.webmproject.webp") {
                if (try? convertImageWithImageIO(from: input, to: output, uti: "org.webmproject.webp", quality: 0.85, flattenAlpha: false)) != nil {
                    return
                }
            }
            if let cwebp = cwebpURL, ["png", "jpg", "jpeg", "tiff", "tif", "webp"].contains(input.pathExtension.lowercased()) {
                try await runProcess(cwebp, arguments: ["-quiet", "-q", "85", input.path, "-o", output.path])
                return
            }
            if let ffmpeg = ffmpegURL {
                try await runProcess(ffmpeg, arguments: ["-v", "error", "-y", "-i", input.path, "-quality", "85", output.path])
                return
            }
            throw ConversionError.toolRequired(tool: "ffmpeg", format: format)
        }

        let uti: String
        let quality: Double?
        let flattenAlpha: Bool
        switch format {
        case .png:
            uti = UTType.png.identifier
            quality = nil
            flattenAlpha = false
        case .jpeg:
            uti = UTType.jpeg.identifier
            quality = 0.90
            flattenAlpha = true
        case .heic:
            uti = UTType.heic.identifier
            quality = 0.88
            flattenAlpha = false
        case .tiff:
            uti = UTType.tiff.identifier
            quality = nil
            flattenAlpha = false
        case .gif:
            uti = UTType.gif.identifier
            quality = nil
            flattenAlpha = false
        default:
            throw ConversionError.unsupportedInput(input.lastPathComponent)
        }

        do {
            try convertImageWithImageIO(from: input, to: output, uti: uti, quality: quality, flattenAlpha: flattenAlpha)
        } catch {
            if let ffmpeg = ffmpegURL {
                try await runProcess(ffmpeg, arguments: ["-v", "error", "-y", "-i", input.path, output.path])
            } else {
                throw error
            }
        }
    }

    private static func imageIOSupportsWriting(_ uti: String) -> Bool {
        guard let types = CGImageDestinationCopyTypeIdentifiers() as? [String] else { return false }
        return types.contains(uti)
    }

    private func convertImageWithImageIO(
        from input: URL,
        to output: URL,
        uti: String,
        quality: Double?,
        flattenAlpha: Bool
    ) throws {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw ConversionError.conversionFailed("Could not read image “\(input.lastPathComponent)”.")
        }

        let sourceProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let finalImage = flattenAlpha ? flattenImageOnWhiteIfNeeded(cgImage) : cgImage

        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, uti as CFString, 1, nil) else {
            throw ConversionError.conversionFailed("Could not create \(uti) file for “\(input.lastPathComponent)”.")
        }

        var options: [CFString: Any] = [:]
        if let quality {
            options[kCGImageDestinationLossyCompressionQuality] = quality
        }
        if let orientation = sourceProperties?[kCGImagePropertyOrientation] {
            options[kCGImagePropertyOrientation] = orientation
        }

        CGImageDestinationAddImage(destination, finalImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ConversionError.conversionFailed("Failed to write converted image “\(output.lastPathComponent)”.")
        }
    }

    private func convertImageToPDF(from input: URL, to output: URL) throws {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw ConversionError.conversionFailed("Could not read image “\(input.lastPathComponent)”.")
        }

        var mediaBox = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        guard let pdfContext = CGContext(output as CFURL, mediaBox: &mediaBox, nil) else {
            throw ConversionError.conversionFailed("Could not create PDF for “\(input.lastPathComponent)”.")
        }
        pdfContext.beginPDFPage(nil)
        pdfContext.draw(cgImage, in: mediaBox)
        pdfContext.endPDFPage()
        pdfContext.closePDF()
    }

    private func flattenImageOnWhiteIfNeeded(_ image: CGImage) -> CGImage {
        let alpha = image.alphaInfo
        let hasAlpha = alpha == .first || alpha == .last || alpha == .premultipliedFirst || alpha == .premultipliedLast
        guard hasAlpha else { return image }

        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return image
        }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    // MARK: - Video

    private func convertVideo(from input: URL, to output: URL, format: ConversionFormat) async throws {
        if let ffmpeg = ffmpegURL {
            switch format {
            case .mp4, .mov:
                try await runProcess(ffmpeg, arguments: [
                    "-v", "error", "-y", "-i", input.path,
                    "-c:v", "libx264", "-preset", "fast", "-crf", "22", "-pix_fmt", "yuv420p",
                    "-c:a", "aac", "-b:a", "192k",
                    "-movflags", "+faststart",
                    output.path,
                ])
            case .webm:
                try await runProcess(ffmpeg, arguments: [
                    "-v", "error", "-y", "-i", input.path,
                    "-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0", "-deadline", "realtime", "-cpu-used", "4", "-row-mt", "1",
                    "-c:a", "libopus", "-b:a", "128k",
                    output.path,
                ])
            case .mkv:
                do {
                    try await runProcess(ffmpeg, arguments: ["-v", "error", "-y", "-i", input.path, "-c", "copy", output.path])
                } catch {
                    try await runProcess(ffmpeg, arguments: [
                        "-v", "error", "-y", "-i", input.path,
                        "-c:v", "libx264", "-preset", "fast", "-crf", "22",
                        "-c:a", "aac", "-b:a", "192k",
                        output.path,
                    ])
                }
            case .gif:
                try await runProcess(ffmpeg, arguments: [
                    "-v", "error", "-y", "-i", input.path,
                    "-vf", "fps=15,scale='min(720,iw)':-1:flags=lanczos,split[s0][s1];[s0]palettegen[p];[s1][p]paletteuse",
                    "-loop", "0",
                    output.path,
                ])
            case .mp3:
                try await runProcess(ffmpeg, arguments: ["-v", "error", "-y", "-i", input.path, "-vn", "-c:a", "libmp3lame", "-q:a", "2", output.path])
            case .m4a:
                try await runProcess(ffmpeg, arguments: ["-v", "error", "-y", "-i", input.path, "-vn", "-c:a", "aac", "-b:a", "192k", output.path])
            case .wav:
                try await runProcess(ffmpeg, arguments: ["-v", "error", "-y", "-i", input.path, "-vn", "-c:a", "pcm_s16le", output.path])
            default:
                throw ConversionError.unsupportedInput(input.lastPathComponent)
            }
            return
        }

        // Native AVFoundation fallback when ffmpeg is not installed.
        switch format {
        case .mp4:
            try await exportWithAVFoundation(from: input, to: output, preset: AVAssetExportPresetHighestQuality, fileType: .mp4)
        case .mov:
            try await exportWithAVFoundation(from: input, to: output, preset: AVAssetExportPresetHighestQuality, fileType: .mov)
        case .m4a:
            try await exportWithAVFoundation(from: input, to: output, preset: AVAssetExportPresetAppleM4A, fileType: .m4a)
        default:
            throw ConversionError.toolRequired(tool: "ffmpeg", format: format)
        }
    }

    private func exportWithAVFoundation(
        from input: URL,
        to output: URL,
        preset: String,
        fileType: AVFileType
    ) async throws {
        let asset = AVURLAsset(url: input)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ConversionError.conversionFailed("Could not initialize export session for “\(input.lastPathComponent)”.")
        }
        guard session.supportedFileTypes.contains(fileType) else {
            throw ConversionError.conversionFailed("macOS cannot natively export “\(input.lastPathComponent)” to \(fileType.rawValue). Install ffmpeg for full format support.")
        }
        session.outputURL = output
        session.outputFileType = fileType
        session.shouldOptimizeForNetworkUse = true

        await withTaskCancellationHandler {
            await session.export()
        } onCancel: {
            session.cancelExport()
        }

        switch session.status {
        case .completed:
            return
        case .cancelled:
            throw ConversionError.cancelled
        default:
            throw ConversionError.conversionFailed(
                session.error?.localizedDescription ?? "Failed to export “\(input.lastPathComponent)”."
            )
        }
    }

    // MARK: - Audio

    private func convertAudio(from input: URL, to output: URL, format: ConversionFormat) async throws {
        if let ffmpeg = ffmpegURL {
            let args: [String]
            switch format {
            case .mp3:
                args = ["-v", "error", "-y", "-i", input.path, "-vn", "-c:a", "libmp3lame", "-q:a", "2", output.path]
            case .m4a:
                args = ["-v", "error", "-y", "-i", input.path, "-vn", "-c:a", "aac", "-b:a", "192k", output.path]
            case .wav:
                args = ["-v", "error", "-y", "-i", input.path, "-vn", "-c:a", "pcm_s16le", output.path]
            case .flac:
                args = ["-v", "error", "-y", "-i", input.path, "-vn", "-c:a", "flac", output.path]
            case .ogg:
                args = ["-v", "error", "-y", "-i", input.path, "-vn", "-c:a", "libopus", "-b:a", "128k", output.path]
            case .aiff:
                args = ["-v", "error", "-y", "-i", input.path, "-vn", "-c:a", "pcm_s16be", output.path]
            default:
                throw ConversionError.unsupportedInput(input.lastPathComponent)
            }
            try await runProcess(ffmpeg, arguments: args)
            return
        }

        // Native macOS afconvert fallback when ffmpeg is not installed.
        guard let afconvert = afconvertURL else {
            throw ConversionError.toolRequired(tool: "ffmpeg", format: format)
        }

        let args: [String]
        switch format {
        case .m4a:
            args = ["-f", "m4af", "-d", "aac", input.path, output.path]
        case .wav:
            args = ["-f", "WAVE", "-d", "LEI16", input.path, output.path]
        case .flac:
            args = ["-f", "flac", "-d", "flac", input.path, output.path]
        case .aiff:
            args = ["-f", "AIFF", "-d", "BEI16", input.path, output.path]
        default:
            throw ConversionError.toolRequired(tool: "ffmpeg", format: format)
        }
        try await runProcess(afconvert, arguments: args)
    }

    // MARK: - Documents

    private func convertDocument(from input: URL, to output: URL, format: ConversionFormat) async throws {
        guard let textutil = textutilURL else {
            throw ConversionError.conversionFailed("macOS textutil is not available.")
        }
        let targetName: String
        switch format {
        case .docx: targetName = "docx"
        case .rtf: targetName = "rtf"
        case .html: targetName = "html"
        case .txt: targetName = "txt"
        case .odt: targetName = "odt"
        default:
            throw ConversionError.unsupportedInput(input.lastPathComponent)
        }
        try await runProcess(textutil, arguments: ["-convert", targetName, "-output", output.path, input.path])
    }

    // MARK: - Subprocess Execution

    private func runProcess(_ executable: URL, arguments: [String]) async throws {
        try Task.checkCancellation()

        final class ProcessBox: @unchecked Sendable {
            let process = Process()
            let stderrPipe = Pipe()
            let lock = NSLock()
            var stderrData = Data()

            func appendStderr(_ chunk: Data) {
                guard !chunk.isEmpty else { return }
                lock.lock()
                stderrData.append(chunk)
                lock.unlock()
            }

            func readStderrString() -> String {
                lock.lock()
                let data = stderrData
                lock.unlock()
                return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
        }

        let box = ProcessBox()
        box.process.executableURL = executable
        box.process.arguments = arguments
        box.process.standardOutput = FileHandle.nullDevice
        box.process.standardError = box.stderrPipe

        box.stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                box.appendStderr(chunk)
            }
        }

        let (exitCode, stderrText): (Int32, String) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                box.process.terminationHandler = { proc in
                    box.stderrPipe.fileHandleForReading.readabilityHandler = nil
                    let remaining = box.stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    box.appendStderr(remaining)
                    continuation.resume(returning: (proc.terminationStatus, box.readStderrString()))
                }
                do {
                    try box.process.run()
                } catch {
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

        try Task.checkCancellation()

        guard exitCode == 0 else {
            let lastLine = stderrText.split(separator: "\n").last.map(String.init)
            let detail = lastLine?.isEmpty == false ? lastLine! : "\(executable.lastPathComponent) exited with status \(exitCode)."
            throw ConversionError.conversionFailed(detail)
        }
    }
}
