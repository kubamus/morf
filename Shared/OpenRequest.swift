import Foundation

enum OpenRequest {
    static let scheme = "open-in-ghostty"

    static func url(for urls: [URL]) -> URL? {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "open"
        components.queryItems = urls.map { URLQueryItem(name: "path", value: $0.path) }
        return components.url
    }

    static func paths(from url: URL) -> [URL]? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == scheme, components.host == "open",
              let items = components.queryItems, !items.isEmpty,
              items.allSatisfy({ $0.name == "path" && $0.value?.hasPrefix("/") == true })
        else { return nil }
        return items.compactMap(\.value).map { URL(fileURLWithPath: $0) }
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
