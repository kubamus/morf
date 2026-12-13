import Foundation

enum FileCategory: String, CaseIterable, Sendable, Equatable {
    case image
    case pdf
    case video
    case audio
    case document

    private static let extensionMap: [String: FileCategory] = {
        var map: [String: FileCategory] = [:]
        for ext in ["png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "bmp", "gif", "ico", "avif", "jp2"] {
            map[ext] = .image
        }
        map["pdf"] = .pdf
        for ext in ["mp4", "mov", "mkv", "webm", "avi", "m4v", "flv", "wmv", "ts", "mts", "m2ts", "mpg", "mpeg", "3gp", "ogv"] {
            map[ext] = .video
        }
        for ext in ["mp3", "m4a", "wav", "flac", "aac", "ogg", "opus", "aiff", "aif", "wma", "caf", "alac"] {
            map[ext] = .audio
        }
        for ext in ["docx", "doc", "rtf", "odt", "html", "htm", "txt", "webarchive"] {
            map[ext] = .document
        }
        return map
    }()

    static func category(for url: URL) -> FileCategory? {
        guard url.isFileURL, !url.hasDirectoryPath else { return nil }
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }
        return extensionMap[ext]
    }
}

enum ConversionFormat: String, CaseIterable, Sendable, Equatable, Hashable {
    // Images
    case png
    case jpeg
    case webp
    case heic
    case tiff
    case gif
    case pdf

    // Video
    case mp4
    case mov
    case webm
    case mkv

    // Audio
    case mp3
    case m4a
    case wav
    case flac
    case ogg
    case aiff

    // Documents
    case docx
    case rtf
    case html
    case txt
    case odt

    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        default: return rawValue
        }
    }

    var displayName: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .webp: return "WebP"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        case .gif: return "GIF"
        case .pdf: return "PDF"
        case .mp4: return "MP4 (H.264)"
        case .mov: return "MOV"
        case .webm: return "WebM"
        case .mkv: return "MKV"
        case .mp3: return "MP3"
        case .m4a: return "M4A (AAC)"
        case .wav: return "WAV"
        case .flac: return "FLAC"
        case .ogg: return "OGG"
        case .aiff: return "AIFF"
        case .docx: return "DOCX"
        case .rtf: return "RTF"
        case .html: return "HTML"
        case .txt: return "Plain Text (TXT)"
        case .odt: return "ODT"
        }
    }

    /// Extensions considered already in this target format.
    var sourceAliases: Set<String> {
        switch self {
        case .jpeg: return ["jpg", "jpeg"]
        case .heic: return ["heic", "heif"]
        case .tiff: return ["tiff", "tif"]
        case .aiff: return ["aiff", "aif"]
        case .html: return ["html", "htm"]
        default: return [fileExtension]
        }
    }

    var menuTag: Int {
        (Self.allCases.firstIndex(of: self) ?? 0) + 1
    }

    static func from(menuTag: Int) -> ConversionFormat? {
        let index = menuTag - 1
        guard allCases.indices.contains(index) else { return nil }
        return allCases[index]
    }

    static func from(menuTitle: String) -> ConversionFormat? {
        allCases.first { $0.displayName == menuTitle || "\($0.displayName) (Audio)" == menuTitle }
    }
}

enum ConversionMenuPlan {
    struct Option: Sendable, Equatable {
        let format: ConversionFormat
        let title: String
    }

    /// Returns grouped conversion options (separated by dividers in the menu) when all
    /// selected URLs share a single convertible file category.
    static func menuGroups(for urls: [URL]) -> [[Option]]? {
        guard !urls.isEmpty else { return nil }
        let categories = urls.map(FileCategory.category(for:))
        guard let first = categories.first, let category = first,
              categories.allSatisfy({ $0 == category })
        else { return nil }

        let inputExtensions = urls.map { $0.pathExtension.lowercased() }
        let rawGroups: [[Option]]
        switch category {
        case .image:
            rawGroups = [[.png, .jpeg, .webp, .heic, .tiff, .gif, .pdf].map {
                Option(format: $0, title: $0.displayName)
            }]
        case .pdf:
            rawGroups = [[.png, .jpeg, .webp, .heic, .tiff].map {
                Option(format: $0, title: $0.displayName)
            }]
        case .video:
            rawGroups = [
                [.mp4, .mov, .webm, .mkv, .gif].map { Option(format: $0, title: $0.displayName) },
                [.mp3, .m4a, .wav].map { Option(format: $0, title: "\($0.displayName) (Audio)") },
            ]
        case .audio:
            rawGroups = [[.mp3, .m4a, .wav, .flac, .ogg, .aiff].map {
                Option(format: $0, title: $0.displayName)
            }]
        case .document:
            rawGroups = [[.docx, .rtf, .html, .txt, .odt].map {
                Option(format: $0, title: $0.displayName)
            }]
        }

        let filtered = rawGroups.map { group in
            group.filter { option in
                !inputExtensions.allSatisfy { option.format.sourceAliases.contains($0) }
            }
        }.filter { !$0.isEmpty }

        return filtered.isEmpty ? nil : filtered
    }
}

enum ConvertRequest {
    static let scheme = OpenRequest.scheme
    static let host = "convert"

    struct Payload: Sendable, Equatable {
        let format: ConversionFormat
        let urls: [URL]
    }

    static func url(for urls: [URL], format: ConversionFormat) -> URL? {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [URLQueryItem(name: "format", value: format.rawValue)]
            + urls.map { URLQueryItem(name: "path", value: $0.path) }
        return components.url
    }

    static func parse(from url: URL) -> Payload? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, OpenRequest.acceptedSchemes.contains(scheme),
              components.host == host,
              let items = components.queryItems, !items.isEmpty
        else { return nil }

        var format: ConversionFormat?
        var paths: [URL] = []

        for item in items {
            switch item.name {
            case "format":
                guard format == nil, let raw = item.value, let parsed = ConversionFormat(rawValue: raw) else {
                    return nil
                }
                format = parsed
            case "path":
                guard let value = item.value, value.hasPrefix("/") else { return nil }
                paths.append(URL(fileURLWithPath: value))
            default:
                return nil
            }
        }

        guard let resolvedFormat = format, !paths.isEmpty else { return nil }
        return Payload(format: resolvedFormat, urls: paths)
    }
}

enum OutputPathResolver {
    static func uniqueOutputURL(
        for inputURL: URL,
        format: ConversionFormat,
        fileManager: FileManager = .default
    ) -> URL {
        let directory = inputURL.deletingLastPathComponent()
        let baseName = inputURL.deletingPathExtension().lastPathComponent
        let ext = format.fileExtension
        let primary = directory.appendingPathComponent("\(baseName).\(ext)")
        if !fileManager.fileExists(atPath: primary.path) {
            return primary
        }
        var counter = 2
        while true {
            let candidate = directory.appendingPathComponent("\(baseName) (\(counter)).\(ext)")
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
    }

    static func uniquePageOutputURLs(
        for inputURL: URL,
        pageCount: Int,
        format: ConversionFormat,
        fileManager: FileManager = .default
    ) -> [URL] {
        guard pageCount > 1 else {
            return [uniqueOutputURL(for: inputURL, format: format, fileManager: fileManager)]
        }

        let directory = inputURL.deletingLastPathComponent()
        let baseName = inputURL.deletingPathExtension().lastPathComponent
        let ext = format.fileExtension
        let digits = String(pageCount).count

        func candidates(suffix: String) -> [URL] {
            (1...pageCount).map { page in
                let number = String(format: "%0*d", digits, page)
                return directory.appendingPathComponent("\(baseName)\(suffix) - Page \(number).\(ext)")
            }
        }

        let primary = candidates(suffix: "")
        if primary.allSatisfy({ !fileManager.fileExists(atPath: $0.path) }) {
            return primary
        }

        var counter = 2
        while true {
            let batch = candidates(suffix: " (\(counter))")
            if batch.allSatisfy({ !fileManager.fileExists(atPath: $0.path) }) {
                return batch
            }
            counter += 1
        }
    }
}
