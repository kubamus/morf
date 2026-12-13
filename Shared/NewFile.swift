import Foundation

public struct NewFileType: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var fileExtension: String
    public var baseName: String
    public var menuTitle: String
    public var template: String
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString,
        fileExtension: String,
        baseName: String,
        menuTitle: String,
        template: String = "",
        enabled: Bool = false
    ) {
        self.id = id
        self.fileExtension = fileExtension
        self.baseName = baseName
        self.menuTitle = menuTitle
        self.template = template
        self.enabled = enabled
    }

    public var title: String {
        menuTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "New .\(fileExtension)" : menuTitle
    }

    public func validated() throws -> NewFileType {
        var copy = self
        copy.fileExtension = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-")
        guard !copy.fileExtension.isEmpty, copy.fileExtension.count <= 32,
              copy.fileExtension.unicodeScalars.allSatisfy({ allowed.contains($0) })
        else {
            throw NewFileError.invalidExtension
        }
        guard !baseName.contains("/"), !baseName.contains(":"), !baseName.contains("\0"),
              !baseName.contains("\n"), !baseName.contains("\r")
        else {
            throw NewFileError.invalidName
        }
        return copy
    }

    public func filename(number: Int = 1) -> String {
        var base = baseName
        let suffix = "." + fileExtension
        if base.lowercased().hasSuffix(suffix.lowercased()) { base.removeLast(suffix.count) }
        if base.isEmpty { return suffix + (number == 1 ? "" : " \(number)") }
        return base + (number == 1 ? "" : " \(number)") + suffix
    }
}

public struct NewFileConfiguration: Codable, Equatable, Sendable {
    public var types: [NewFileType]
    public var useSubmenu: Bool

    public init(types: [NewFileType] = Self.presets, useSubmenu: Bool = true) {
        self.types = types
        self.useSubmenu = useSubmenu
    }

    public var enabledTypes: [NewFileType] { types.filter(\.enabled) }

    public static let presets: [NewFileType] = [
        .init(id: "txt", fileExtension: "txt", baseName: "New Text File", menuTitle: "New Text File", enabled: true),
        .init(id: "md", fileExtension: "md", baseName: "Untitled", menuTitle: "New Markdown"),
        .init(id: "json", fileExtension: "json", baseName: "data", menuTitle: "New JSON"),
        .init(id: "sh", fileExtension: "sh", baseName: "script", menuTitle: "New Shell Script"),
        .init(id: "env", fileExtension: "env", baseName: "", menuTitle: "New .env"),
        .init(id: "yml", fileExtension: "yml", baseName: "config", menuTitle: "New YAML"),
        .init(id: "gitignore", fileExtension: "gitignore", baseName: "", menuTitle: "New .gitignore"),
        .init(id: "html", fileExtension: "html", baseName: "index", menuTitle: "New HTML"),
        .init(id: "rtf", fileExtension: "rtf", baseName: "Untitled", menuTitle: "New Rich Text", template: "{\\rtf1}"),
    ]

    /// Standard Application Support path for the current process:
    /// - In the unsandboxed host app: ~/Library/Application Support/morf/new-file.json
    /// - In the sandboxed Finder extension: ~/Library/Containers/<ext>/Data/Library/Application Support/morf/new-file.json
    public static var currentProcessStorageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("morf", isDirectory: true).appendingPathComponent("new-file.json")
    }

    /// Extension container storage URL, written by the unsandboxed host app so the
    /// sandboxed Finder extension can read user-configured file types without App Groups.
    public static var extensionContainerStorageURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Containers/\(OpenTargetStore.extensionBundleIdentifier)/Data/Library/Application Support/morf", isDirectory: true)
            .appendingPathComponent("new-file.json")
    }

    public static func load(from url: URL? = nil) throws -> Self {
        let targetURL = url ?? currentProcessStorageURL
        let data: Data
        do { data = try Data(contentsOf: targetURL) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Self() }
        var config = try JSONDecoder().decode(Self.self, from: data)
        config.types = try config.types.map { try $0.validated() }
        guard Set(config.types.map(\.id)).count == config.types.count else { throw NewFileError.invalidConfiguration }
        return config
    }

    public func save(to urls: [URL]? = nil) throws {
        var config = self
        config.types = try types.map { try $0.validated() }
        guard Set(config.types.map(\.id)).count == config.types.count else { throw NewFileError.invalidConfiguration }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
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

    public static func syncToExtensionContainer() {
        let config = (try? load(from: currentProcessStorageURL)) ?? Self()
        try? config.save()
    }
}

public enum NewFileError: LocalizedError, Sendable {
    case invalidExtension, invalidName, invalidConfiguration, notDirectory, tooManyFiles

    public var errorDescription: String? {
        switch self {
        case .invalidExtension:
            return "Enter a file extension using letters, numbers, dots, hyphens, or underscores (up to 32 characters)."
        case .invalidName:
            return "The filename cannot contain slashes, colons, or line breaks."
        case .invalidConfiguration:
            return "The New File configuration contains duplicate identifiers."
        case .notDirectory:
            return "Choose an existing folder for the new file."
        case .tooManyFiles:
            return "Could not find an unused filename."
        }
    }
}

public enum NewFileCreator {
    /// Exclusive creation handles races with Finder or concurrent requests.
    public static func create(type: NewFileType, in directory: URL) throws -> URL {
        let type = try type.validated()
        guard directory.isFileURL else { throw NewFileError.notDirectory }
        let scoped = directory.startAccessingSecurityScopedResource()
        defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
        guard try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw NewFileError.notDirectory
        }
        for number in 1...100_000 {
            let url = directory.appendingPathComponent(type.filename(number: number), isDirectory: false)
            do {
                try Data(type.template.utf8).write(to: url, options: .withoutOverwriting)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw NewFileError.tooManyFiles
    }
}

enum NewFileRequest {
    static let scheme = OpenRequest.scheme
    static let host = "new-file"
    static let settingsHost = "new-file-settings"

    struct Payload: Sendable, Equatable {
        let typeID: String
        let targetURL: URL
    }

    static func url(for targetURL: URL, typeID: String) -> URL? {
        guard targetURL.isFileURL, !typeID.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [
            URLQueryItem(name: "type", value: typeID),
            URLQueryItem(name: "path", value: targetURL.path),
        ]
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

        var typeID: String?
        var targetURL: URL?

        for item in items {
            switch item.name {
            case "type":
                guard typeID == nil, let value = item.value, !value.isEmpty else { return nil }
                typeID = value
            case "path":
                guard targetURL == nil, let value = item.value, value.hasPrefix("/") else { return nil }
                targetURL = URL(fileURLWithPath: value)
            default:
                return nil
            }
        }

        guard let resolvedTypeID = typeID, let resolvedURL = targetURL else { return nil }
        return Payload(typeID: resolvedTypeID, targetURL: resolvedURL)
    }

    static func isSettingsRequest(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, OpenRequest.acceptedSchemes.contains(scheme)
        else { return false }
        return components.host == settingsHost
    }
}
