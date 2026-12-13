import Foundation

enum OpenRequest {
    static let scheme = "morf"
    static let acceptedSchemes: Set<String> = ["morf", "open-in-ghostty"]

    struct Payload: Sendable, Equatable {
        let targetID: UUID?
        let urls: [URL]
    }

    static func url(for urls: [URL], targetID: UUID? = nil) -> URL? {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "open"
        var items: [URLQueryItem] = []
        if let targetID {
            items.append(URLQueryItem(name: "target", value: targetID.uuidString))
        }
        items.append(contentsOf: urls.map { URLQueryItem(name: "path", value: $0.path) })
        components.queryItems = items
        return components.url
    }

    static func parse(from url: URL) -> Payload? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, acceptedSchemes.contains(scheme),
              components.host == "open",
              let items = components.queryItems, !items.isEmpty
        else { return nil }

        var targetID: UUID?
        var paths: [URL] = []

        for item in items {
            switch item.name {
            case "target":
                guard targetID == nil, let raw = item.value, let parsed = UUID(uuidString: raw) else {
                    return nil
                }
                targetID = parsed
            case "path":
                guard let value = item.value, value.hasPrefix("/") else { return nil }
                paths.append(URL(fileURLWithPath: value))
            default:
                return nil
            }
        }

        guard !paths.isEmpty else { return nil }
        return Payload(targetID: targetID, urls: paths)
    }

    static func paths(from url: URL) -> [URL]? {
        parse(from: url)?.urls
    }
}

enum DirectoryResolver {
    /// Resolve in the host app: the sandboxed Finder extension only forwards URLs.
    static func directories(for urls: [URL]) throws -> [URL] {
        var seen = Set<String>()
        return try urls.map { url in
            guard url.isFileURL else { throw ResolutionError.notLocal }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let isDirectory = values.isSymbolicLink == true
                ? try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                : values.isDirectory == true
            return (isDirectory ? url : url.deletingLastPathComponent()).standardizedFileURL
        }.filter { seen.insert($0.path).inserted }
    }

    enum ResolutionError: LocalizedError {
        case notLocal
        var errorDescription: String? { "Choose a local file or folder in Finder." }
    }
}
