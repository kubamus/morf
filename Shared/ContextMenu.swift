import Foundation

enum CopyPathRequest {
    static let scheme = OpenRequest.scheme
    static let host = "copy-path"

    static func url(for urls: [URL]) -> URL? {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = urls.map { URLQueryItem(name: "path", value: $0.path) }
        return components.url
    }

    static func parse(from url: URL) -> [URL]? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, OpenRequest.acceptedSchemes.contains(scheme),
              components.host == host,
              let items = components.queryItems, !items.isEmpty
        else { return nil }

        var paths: [URL] = []
        for item in items {
            guard item.name == "path", let value = item.value, value.hasPrefix("/") else {
                return nil
            }
            paths.append(URL(fileURLWithPath: value))
        }
        return paths.isEmpty ? nil : paths
    }

    static func formattedPath(_ path: String) -> String {
        guard path.rangeOfCharacter(from: .whitespacesAndNewlines) != nil else {
            return path
        }
        let escaped = path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "`", with: "\\`")
        return "\"\(escaped)\""
    }

    static func clipboardText(for urls: [URL]) -> String {
        urls.map { formattedPath($0.path) }.joined(separator: "\n")
    }
}

struct CustomAction: Codable, Identifiable, Equatable, Sendable {
    enum TargetScope: String, Codable, CaseIterable, Sendable {
        case all
        case files
        case folders

        var label: String {
            switch self {
            case .all: return "Files & Folders"
            case .files: return "Files Only"
            case .folders: return "Folders Only"
            }
        }
    }

    var id: UUID
    var name: String
    var command: String
    var scope: TargetScope
    var fileExtensions: String
    var symbolName: String

    init(
        id: UUID = UUID(),
        name: String,
        command: String,
        scope: TargetScope = .all,
        fileExtensions: String = "",
        symbolName: String = "bolt"
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.scope = scope
        self.fileExtensions = fileExtensions
        self.symbolName = symbolName
    }

    var normalizedExtensions: Set<String> {
        let separators = CharacterSet(charactersIn: ",; \t\n\r")
        let parts = fileExtensions.components(separatedBy: separators)
        let cleaned = parts
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() }
            .filter { !$0.isEmpty }
        return Set(cleaned)
    }

    func validated() throws -> CustomAction {
        var copy = self
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.symbolName = symbolName.trimmingCharacters(in: .whitespacesAndNewlines)
        if copy.symbolName.isEmpty {
            copy.symbolName = "bolt"
        }
        guard !copy.name.isEmpty else {
            throw CustomActionError.emptyName
        }
        guard !copy.command.isEmpty else {
            throw CustomActionError.emptyCommand
        }
        return copy
    }

    func matches(urls: [URL], isContainer: Bool) -> Bool {
        guard !urls.isEmpty else { return false }
        let extensions = normalizedExtensions

        switch scope {
        case .files:
            guard !isContainer else { return false }
            guard urls.allSatisfy({ !Self.isDirectory($0) }) else { return false }
            if !extensions.isEmpty {
                return urls.allSatisfy { extensions.contains($0.pathExtension.lowercased()) }
            }
            return true
        case .folders:
            if isContainer { return true }
            return urls.allSatisfy { Self.isDirectory($0) }
        case .all:
            if !extensions.isEmpty {
                guard !isContainer else { return false }
                return urls.allSatisfy { !Self.isDirectory($0) && extensions.contains($0.pathExtension.lowercased()) }
            }
            return true
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        if url.hasDirectoryPath { return true }
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    static let suggestedSymbols: [String] = [
        "bolt",
        "terminal",
        "hammer",
        "wrench",
        "doc.text",
        "folder",
        "archivebox",
        "paperplane",
        "sparkles",
        "scissors",
        "link",
        "gearshape",
    ]
}

enum CustomActionError: LocalizedError, Sendable {
    case emptyName
    case emptyCommand
    case actionNotFound
    case executionFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyName:
            return "Enter a menu name for the custom action."
        case .emptyCommand:
            return "Enter a shell command to run."
        case .actionNotFound:
            return "The custom action could not be found in morf settings."
        case .executionFailed(let detail):
            return detail
        }
    }
}

enum CustomActionRequest {
    static let scheme = OpenRequest.scheme
    static let host = "custom-action"

    struct Payload: Sendable, Equatable {
        let actionID: UUID
        let urls: [URL]
    }

    static func url(for urls: [URL], actionID: UUID) -> URL? {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [URLQueryItem(name: "id", value: actionID.uuidString)]
            + urls.map { URLQueryItem(name: "path", value: $0.path) }
        return components.url
    }

    static func parse(from url: URL) -> Payload? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, OpenRequest.acceptedSchemes.contains(scheme),
              components.host == host,
              let items = components.queryItems, !items.isEmpty
        else { return nil }

        var actionID: UUID?
        var paths: [URL] = []

        for item in items {
            switch item.name {
            case "id":
                guard actionID == nil, let raw = item.value, let parsed = UUID(uuidString: raw) else {
                    return nil
                }
                actionID = parsed
            case "path":
                guard let value = item.value, value.hasPrefix("/") else { return nil }
                paths.append(URL(fileURLWithPath: value))
            default:
                return nil
            }
        }

        guard let resolvedID = actionID, !paths.isEmpty else { return nil }
        return Payload(actionID: resolvedID, urls: paths)
    }
}

enum BuiltInContextMenuAction: String, Codable, CaseIterable, Sendable {
    case openIn
    case copyPath
    case newFile
    case convertTo
    case imageTools

    var title: String {
        switch self {
        case .openIn: return "Open in"
        case .copyPath: return "Copy Path"
        case .newFile: return "New File"
        case .convertTo: return "Convert to"
        case .imageTools: return "Image Tools"
        }
    }

    var subtitle: String {
        switch self {
        case .openIn: return "Configured apps from the Open in tab"
        case .copyPath: return "Copy POSIX paths of selected files or folders"
        case .newFile: return "Create new files from the New File tab"
        case .convertTo: return "Convert images, PDFs, media, and documents"
        case .imageTools: return "Resize, compress, and strip metadata from images"
        }
    }

    var symbolName: String {
        switch self {
        case .openIn: return "arrow.up.forward.app"
        case .copyPath: return "doc.on.clipboard"
        case .newFile: return "doc.badge.plus"
        case .convertTo: return "arrow.triangle.2.circlepath"
        case .imageTools: return "photo.badge.checkmark"
        }
    }
}

struct ContextMenuActionEntry: Codable, Identifiable, Equatable, Sendable {
    enum Kind: Codable, Equatable, Hashable, Sendable {
        case builtIn(BuiltInContextMenuAction)
        case custom(UUID)
    }

    var kind: Kind
    var isEnabled: Bool

    var id: String {
        switch kind {
        case .builtIn(let action): return "builtin:\(action.rawValue)"
        case .custom(let uuid): return "custom:\(uuid.uuidString)"
        }
    }

    init(kind: Kind, isEnabled: Bool = true) {
        self.kind = kind
        self.isEnabled = isEnabled
    }
}

struct ContextMenuConfiguration: Codable, Equatable, Sendable {
    var entries: [ContextMenuActionEntry]
    var customActions: [CustomAction]

    static var defaultEntries: [ContextMenuActionEntry] {
        BuiltInContextMenuAction.allCases.map { ContextMenuActionEntry(kind: .builtIn($0), isEnabled: true) }
    }

    init(
        entries: [ContextMenuActionEntry] = Self.defaultEntries,
        customActions: [CustomAction] = []
    ) {
        self.entries = entries
        self.customActions = customActions
    }

    func customAction(id: UUID) -> CustomAction? {
        customActions.first { $0.id == id }
    }

    /// Ensures every built-in action and custom action appears exactly once in `entries`,
    /// preserving the user's chosen order and dropping references to deleted custom actions.
    func normalized() -> ContextMenuConfiguration {
        let validCustomIDs = Set(customActions.map(\.id))
        var seen = Set<ContextMenuActionEntry.Kind>()
        var result: [ContextMenuActionEntry] = []

        for entry in entries {
            guard seen.insert(entry.kind).inserted else { continue }
            switch entry.kind {
            case .builtIn:
                result.append(entry)
            case .custom(let id):
                if validCustomIDs.contains(id) {
                    result.append(entry)
                }
            }
        }

        for builtIn in BuiltInContextMenuAction.allCases {
            let kind = ContextMenuActionEntry.Kind.builtIn(builtIn)
            if seen.insert(kind).inserted {
                result.append(ContextMenuActionEntry(kind: kind, isEnabled: true))
            }
        }

        for custom in customActions {
            let kind = ContextMenuActionEntry.Kind.custom(custom.id)
            if seen.insert(kind).inserted {
                result.append(ContextMenuActionEntry(kind: kind, isEnabled: true))
            }
        }

        return ContextMenuConfiguration(entries: result, customActions: customActions)
    }

    static var currentProcessStorageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("morf", isDirectory: true).appendingPathComponent("context-menu.json")
    }

    static var extensionContainerStorageURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Containers/\(OpenTargetStore.extensionBundleIdentifier)/Data/Library/Application Support/morf", isDirectory: true)
            .appendingPathComponent("context-menu.json")
    }

    static func load(from url: URL = currentProcessStorageURL) -> ContextMenuConfiguration {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(ContextMenuConfiguration.self, from: data)
        else {
            return ContextMenuConfiguration()
        }
        return decoded.normalized()
    }

    func save(to urls: [URL]? = nil) throws {
        let normalizedConfig = normalized()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalizedConfig)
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
        let config = load(from: currentProcessStorageURL)
        try? config.save()
    }
}
