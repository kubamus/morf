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
    static let optionsHost = "convert-options"
    static let settingsHost = "convert-settings"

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

    static func optionsURL(for urls: [URL], format: ConversionFormat? = nil) -> URL? {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = optionsHost
        var items: [URLQueryItem] = []
        if let format {
            items.append(URLQueryItem(name: "format", value: format.rawValue))
        }
        items.append(contentsOf: urls.map { URLQueryItem(name: "path", value: $0.path) })
        components.queryItems = items
        return components.url
    }

    static var settingsURL: URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = settingsHost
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

    struct OptionsPayload: Sendable, Equatable {
        let format: ConversionFormat?
        let urls: [URL]
    }

    static func parseOptions(from url: URL) -> OptionsPayload? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, OpenRequest.acceptedSchemes.contains(scheme),
              components.host == optionsHost,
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
        return paths.isEmpty ? nil : OptionsPayload(format: format, urls: paths)
    }

    static func isSettingsRequest(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, OpenRequest.acceptedSchemes.contains(scheme)
        else { return false }
        return components.host == settingsHost
    }
}

struct ConversionPreferences: Codable, Equatable, Sendable {
    var jpegQuality: Double
    var webpQuality: Double
    var heicQuality: Double
    var compressQuality: Double
    var customResizeMaxDimension: Int
    var pdfDPI: Int
    var stripMetadataOnConvert: Bool
    var moveOriginalsToTrash: Bool
    var revealConvertedFiles: Bool
    var alwaysPromptConvertOptions: Bool

    static let pdfDPIPresets: [Int] = [72, 144, 216, 300]

    init(
        jpegQuality: Double = 0.90,
        webpQuality: Double = 0.85,
        heicQuality: Double = 0.88,
        compressQuality: Double = 0.75,
        customResizeMaxDimension: Int = 1920,
        pdfDPI: Int = 144,
        stripMetadataOnConvert: Bool = false,
        moveOriginalsToTrash: Bool = false,
        revealConvertedFiles: Bool = false,
        alwaysPromptConvertOptions: Bool = false
    ) {
        self.jpegQuality = jpegQuality
        self.webpQuality = webpQuality
        self.heicQuality = heicQuality
        self.compressQuality = compressQuality
        self.customResizeMaxDimension = customResizeMaxDimension
        self.pdfDPI = pdfDPI
        self.stripMetadataOnConvert = stripMetadataOnConvert
        self.moveOriginalsToTrash = moveOriginalsToTrash
        self.revealConvertedFiles = revealConvertedFiles
        self.alwaysPromptConvertOptions = alwaysPromptConvertOptions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ConversionPreferences()
        self.jpegQuality = try c.decodeIfPresent(Double.self, forKey: .jpegQuality) ?? defaults.jpegQuality
        self.webpQuality = try c.decodeIfPresent(Double.self, forKey: .webpQuality) ?? defaults.webpQuality
        self.heicQuality = try c.decodeIfPresent(Double.self, forKey: .heicQuality) ?? defaults.heicQuality
        self.compressQuality = try c.decodeIfPresent(Double.self, forKey: .compressQuality) ?? defaults.compressQuality
        self.customResizeMaxDimension = try c.decodeIfPresent(Int.self, forKey: .customResizeMaxDimension) ?? defaults.customResizeMaxDimension
        self.pdfDPI = try c.decodeIfPresent(Int.self, forKey: .pdfDPI) ?? defaults.pdfDPI
        self.stripMetadataOnConvert = try c.decodeIfPresent(Bool.self, forKey: .stripMetadataOnConvert) ?? defaults.stripMetadataOnConvert
        self.moveOriginalsToTrash = try c.decodeIfPresent(Bool.self, forKey: .moveOriginalsToTrash) ?? defaults.moveOriginalsToTrash
        self.revealConvertedFiles = try c.decodeIfPresent(Bool.self, forKey: .revealConvertedFiles) ?? defaults.revealConvertedFiles
        self.alwaysPromptConvertOptions = try c.decodeIfPresent(Bool.self, forKey: .alwaysPromptConvertOptions) ?? defaults.alwaysPromptConvertOptions
    }

    func normalized() -> ConversionPreferences {
        var copy = self
        copy.jpegQuality = min(max(jpegQuality, 0.1), 1.0)
        copy.webpQuality = min(max(webpQuality, 0.1), 1.0)
        copy.heicQuality = min(max(heicQuality, 0.1), 1.0)
        copy.compressQuality = min(max(compressQuality, 0.1), 0.95)
        copy.customResizeMaxDimension = min(max(customResizeMaxDimension, 16), 16_384)
        copy.pdfDPI = min(max(pdfDPI, 72), 600)
        return copy
    }

    func quality(for format: ConversionFormat) -> Double? {
        let prefs = normalized()
        switch format {
        case .jpeg: return prefs.jpegQuality
        case .webp: return prefs.webpQuality
        case .heic: return prefs.heicQuality
        default: return nil
        }
    }

    var pdfScale: CGFloat {
        CGFloat(normalized().pdfDPI) / 72.0
    }

    static var currentProcessStorageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("morf", isDirectory: true).appendingPathComponent("conversion-preferences.json")
    }

    static var extensionContainerStorageURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Containers/\(OpenTargetStore.extensionBundleIdentifier)/Data/Library/Application Support/morf", isDirectory: true)
            .appendingPathComponent("conversion-preferences.json")
    }

    static func load(from url: URL = currentProcessStorageURL) -> ConversionPreferences {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(ConversionPreferences.self, from: data)
        else {
            return ConversionPreferences()
        }
        return decoded.normalized()
    }

    func save(to urls: [URL]? = nil) throws {
        let normalizedPrefs = normalized()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalizedPrefs)
        let destinations = urls ?? [Self.currentProcessStorageURL, Self.extensionContainerStorageURL]
        var seen = Set<String>()
        for destination in destinations {
            guard seen.insert(destination.path).inserted else { continue }
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: destination, options: .atomic)
        }
    }

    static func syncToExtensionContainer() {
        let prefs = load(from: currentProcessStorageURL)
        try? prefs.save()
    }
}

enum ImageResizeMode: Codable, Equatable, Hashable, Sendable {
    case scalePercent(Int)
    case maxDimension(Int)
    case exact(width: Int, height: Int)

    var normalized: ImageResizeMode {
        switch self {
        case .scalePercent(let pct):
            return .scalePercent(min(max(pct, 1), 100))
        case .maxDimension(let px):
            return .maxDimension(min(max(px, 16), 16_384))
        case .exact(let width, let height):
            return .exact(width: min(max(width, 16), 16_384), height: min(max(height, 16), 16_384))
        }
    }

    var filenameSuffix: String {
        switch normalized {
        case .scalePercent(let pct): return " (\(pct)%)"
        case .maxDimension(let px): return " (\(px)px)"
        case .exact(let w, let h): return " (\(w)x\(h))"
        }
    }

    var menuTitle: String {
        switch normalized {
        case .scalePercent(let pct): return "Resize to \(pct)%"
        case .maxDimension(let px): return "Resize to \(px) px"
        case .exact(let w, let h): return "Resize to \(w)×\(h)"
        }
    }

    func targetSize(forWidth width: Int, height: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (max(1, width), max(1, height)) }
        switch normalized {
        case .scalePercent(let pct):
            let factor = Double(pct) / 100.0
            return (max(1, Int((Double(width) * factor).rounded())), max(1, Int((Double(height) * factor).rounded())))
        case .maxDimension(let maxPx):
            let longest = max(width, height)
            guard longest > maxPx else { return (width, height) }
            let factor = Double(maxPx) / Double(longest)
            return (max(1, Int((Double(width) * factor).rounded())), max(1, Int((Double(height) * factor).rounded())))
        case .exact(let w, let h):
            return (w, h)
        }
    }
}

enum ImageAction: Equatable, Hashable, Sendable {
    case compress(quality: Double? = nil, format: ConversionFormat? = nil)
    case stripMetadata
    case resize(ImageResizeMode)

    var displayTitle: String {
        switch self {
        case .compress(let quality, _):
            if let quality {
                return "Compress (\(Int((quality * 100).rounded()))%)"
            }
            return "Compress"
        case .stripMetadata:
            return "Strip Metadata"
        case .resize(let mode):
            return mode.menuTitle
        }
    }

    var progressTitle: String {
        switch self {
        case .compress: return "Compressing images"
        case .stripMetadata: return "Stripping metadata"
        case .resize(let mode):
            switch mode.normalized {
            case .scalePercent(let pct): return "Resizing to \(pct)%"
            case .maxDimension(let px): return "Resizing to \(px) px"
            case .exact(let w, let h): return "Resizing to \(w)×\(h)"
            }
        }
    }

    var queryValue: String {
        switch self {
        case .compress(let quality, _):
            if let quality {
                let pct = Int((min(max(quality, 0.1), 0.95) * 100).rounded())
                return "compress:\(pct)"
            }
            return "compress"
        case .stripMetadata:
            return "strip-metadata"
        case .resize(let mode):
            switch mode.normalized {
            case .scalePercent(let pct): return "resize-percent:\(pct)"
            case .maxDimension(let px): return "resize-max:\(px)"
            case .exact(let w, let h): return "resize-exact:\(w)x\(h)"
            }
        }
    }

    init?(queryValue: String) {
        if queryValue == "compress" {
            self = .compress(quality: nil, format: nil)
        } else if queryValue.hasPrefix("compress:"),
                  let pct = Int(queryValue.dropFirst("compress:".count)),
                  (10...95).contains(pct)
        {
            self = .compress(quality: Double(pct) / 100.0, format: nil)
        } else if queryValue == "strip-metadata" {
            self = .stripMetadata
        } else if queryValue.hasPrefix("resize-percent:"),
                  let pct = Int(queryValue.dropFirst("resize-percent:".count)),
                  (1...100).contains(pct)
        {
            self = .resize(.scalePercent(pct))
        } else if queryValue.hasPrefix("resize-max:"),
                  let px = Int(queryValue.dropFirst("resize-max:".count)),
                  (16...16_384).contains(px)
        {
            self = .resize(.maxDimension(px))
        } else if queryValue.hasPrefix("resize-exact:") {
            let dims = queryValue.dropFirst("resize-exact:".count).split(separator: "x")
            guard dims.count == 2,
                  let w = Int(dims[0]), let h = Int(dims[1]),
                  (16...16_384).contains(w), (16...16_384).contains(h)
            else { return nil }
            self = .resize(.exact(width: w, height: h))
        } else {
            return nil
        }
    }
}

enum ImageDialogKind: String, Sendable, Equatable {
    case resize
    case compress
}

enum ImageDialogRequest {
    static let scheme = OpenRequest.scheme
    static let host = "image-dialog"

    struct Payload: Sendable, Equatable {
        let kind: ImageDialogKind
        let urls: [URL]
    }

    static func url(for urls: [URL], kind: ImageDialogKind) -> URL? {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [URLQueryItem(name: "kind", value: kind.rawValue)]
            + urls.map { URLQueryItem(name: "path", value: $0.path) }
        return components.url
    }

    static func parse(from url: URL) -> Payload? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, OpenRequest.acceptedSchemes.contains(scheme),
              components.host == host,
              let items = components.queryItems, !items.isEmpty
        else { return nil }

        var kind: ImageDialogKind?
        var paths: [URL] = []

        for item in items {
            switch item.name {
            case "kind":
                guard kind == nil, let raw = item.value, let parsed = ImageDialogKind(rawValue: raw) else {
                    return nil
                }
                kind = parsed
            case "path":
                guard let value = item.value, value.hasPrefix("/") else { return nil }
                paths.append(URL(fileURLWithPath: value))
            default:
                return nil
            }
        }

        guard let resolvedKind = kind, !paths.isEmpty else { return nil }
        return Payload(kind: resolvedKind, urls: paths)
    }
}

enum ImageActionMenuPlan {
    struct Option: Sendable, Equatable {
        let action: ImageAction
        let title: String
    }

    static func menuGroups(
        for urls: [URL],
        preferences: ConversionPreferences = .load()
    ) -> [[Option]]? {
        guard !urls.isEmpty,
              urls.allSatisfy({ FileCategory.category(for: $0) == .image })
        else { return nil }

        let prefs = preferences.normalized()
        let compressPct = Int((prefs.compressQuality * 100).rounded())

        let transformGroup: [Option] = [
            Option(action: .compress(quality: nil), title: "Compress (\(compressPct)%)"),
            Option(action: .stripMetadata, title: "Strip Metadata"),
        ]

        var maxDimensions: [Int] = []
        for candidate in [prefs.customResizeMaxDimension, 1920, 1280, 800] {
            if !maxDimensions.contains(candidate) {
                maxDimensions.append(candidate)
            }
        }

        let resizeGroup: [Option] = [
            Option(action: .resize(.scalePercent(50)), title: "Resize to 50%"),
            Option(action: .resize(.scalePercent(25)), title: "Resize to 25%"),
        ] + maxDimensions.map { px in
            Option(action: .resize(.maxDimension(px)), title: "Resize to \(px) px")
        }

        return [transformGroup, resizeGroup]
    }
}

enum ImageActionRequest {
    static let scheme = OpenRequest.scheme
    static let host = "image-action"

    struct Payload: Sendable, Equatable {
        let action: ImageAction
        let urls: [URL]
    }

    static func url(for urls: [URL], action: ImageAction) -> URL? {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [URLQueryItem(name: "action", value: action.queryValue)]
            + urls.map { URLQueryItem(name: "path", value: $0.path) }
        return components.url
    }

    static func parse(from url: URL) -> Payload? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, OpenRequest.acceptedSchemes.contains(scheme),
              components.host == host,
              let items = components.queryItems, !items.isEmpty
        else { return nil }

        var action: ImageAction?
        var paths: [URL] = []

        for item in items {
            switch item.name {
            case "action":
                guard action == nil, let raw = item.value, let parsed = ImageAction(queryValue: raw) else {
                    return nil
                }
                action = parsed
            case "path":
                guard let value = item.value, value.hasPrefix("/") else { return nil }
                paths.append(URL(fileURLWithPath: value))
            default:
                return nil
            }
        }

        guard let resolvedAction = action, !paths.isEmpty else { return nil }
        return Payload(action: resolvedAction, urls: paths)
    }
}

struct ConversionOptions: Sendable, Equatable {
    var preferences: ConversionPreferences
    var qualityOverride: Double?
    var resize: ImageResizeMode?
    var stripMetadataOverride: Bool?
    var moveOriginalsToTrashOverride: Bool?
    var revealConvertedFilesOverride: Bool?

    init(
        preferences: ConversionPreferences = ConversionPreferences(),
        qualityOverride: Double? = nil,
        resize: ImageResizeMode? = nil,
        stripMetadataOverride: Bool? = nil,
        moveOriginalsToTrashOverride: Bool? = nil,
        revealConvertedFilesOverride: Bool? = nil
    ) {
        self.preferences = preferences.normalized()
        self.qualityOverride = qualityOverride.map { min(max($0, 0.1), 1.0) }
        self.resize = resize?.normalized
        self.stripMetadataOverride = stripMetadataOverride
        self.moveOriginalsToTrashOverride = moveOriginalsToTrashOverride
        self.revealConvertedFilesOverride = revealConvertedFilesOverride
    }

    func effectiveQuality(for format: ConversionFormat) -> Double? {
        guard preferences.quality(for: format) != nil else { return nil }
        return qualityOverride ?? preferences.quality(for: format)
    }

    var effectiveStripMetadata: Bool {
        stripMetadataOverride ?? preferences.stripMetadataOnConvert
    }

    var effectiveMoveOriginalsToTrash: Bool {
        moveOriginalsToTrashOverride ?? preferences.moveOriginalsToTrash
    }

    var effectiveRevealConvertedFiles: Bool {
        revealConvertedFilesOverride ?? preferences.revealConvertedFiles
    }
}

enum OutputPathResolver {
    static func uniqueOutputURL(
        for inputURL: URL,
        format: ConversionFormat,
        fileManager: FileManager = .default
    ) -> URL {
        uniqueSuffixedOutputURL(
            for: inputURL,
            suffix: "",
            fileExtension: format.fileExtension,
            fileManager: fileManager
        )
    }

    static func uniqueSuffixedOutputURL(
        for inputURL: URL,
        suffix: String,
        fileExtension: String,
        fileManager: FileManager = .default
    ) -> URL {
        let directory = inputURL.deletingLastPathComponent()
        let baseName = inputURL.deletingPathExtension().lastPathComponent
        let ext = fileExtension.lowercased()
        let primary = directory.appendingPathComponent("\(baseName)\(suffix).\(ext)")
        if !fileManager.fileExists(atPath: primary.path) {
            return primary
        }
        var counter = 2
        while true {
            let candidate = directory.appendingPathComponent("\(baseName)\(suffix) (\(counter)).\(ext)")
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
