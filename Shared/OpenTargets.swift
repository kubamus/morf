import Foundation

struct OpenTarget: Codable, Identifiable, Equatable, Sendable {
    enum TargetMode: String, Codable, CaseIterable, Sendable {
        case directory
        case selection

        var label: String {
            switch self {
            case .directory: return "Folder"
            case .selection: return "Files & Folders"
            }
        }
    }

    var id: UUID
    var name: String
    var appPath: String
    var bundleIdentifier: String?
    var mode: TargetMode
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        name: String,
        appPath: String,
        bundleIdentifier: String? = nil,
        mode: TargetMode,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.appPath = appPath
        self.bundleIdentifier = bundleIdentifier
        self.mode = mode
        self.isEnabled = isEnabled
    }

    static let ghosttyID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    static let ghosttyDefault = OpenTarget(
        id: ghosttyID,
        name: "Ghostty",
        appPath: "/Applications/Ghostty.app",
        bundleIdentifier: "com.mitchellh.ghostty",
        mode: .directory,
        isEnabled: true
    )

    var menuTitle: String {
        "Open in \(name)"
    }

    var menuSymbolName: String {
        switch mode {
        case .directory: return "terminal"
        case .selection: return "arrow.up.forward.app"
        }
    }

    private static let terminalBundleIDs: Set<String> = [
        "com.mitchellh.ghostty",
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
        "com.raphaelamorim.rio",
    ]

    static func recommendedMode(bundleIdentifier: String?, name: String) -> TargetMode {
        if let id = bundleIdentifier, terminalBundleIDs.contains(id) {
            return .directory
        }
        let lower = name.lowercased()
        if lower.contains("terminal") || lower.contains("iterm") || lower.contains("ghostty") || lower.contains("warp") {
            return .directory
        }
        return .selection
    }

    struct Preset: Sendable {
        let name: String
        let bundleIdentifier: String
        let mode: TargetMode
    }

    static let popularPresets: [Preset] = [
        Preset(name: "Ghostty", bundleIdentifier: "com.mitchellh.ghostty", mode: .directory),
        Preset(name: "Terminal", bundleIdentifier: "com.apple.Terminal", mode: .directory),
        Preset(name: "iTerm", bundleIdentifier: "com.googlecode.iterm2", mode: .directory),
        Preset(name: "Warp", bundleIdentifier: "dev.warp.Warp-Stable", mode: .directory),
        Preset(name: "VS Code", bundleIdentifier: "com.microsoft.VSCode", mode: .selection),
        Preset(name: "Cursor", bundleIdentifier: "com.todesktop.230313mzl4w4u92", mode: .selection),
        Preset(name: "Zed", bundleIdentifier: "dev.zed.Zed", mode: .selection),
        Preset(name: "Sublime Text", bundleIdentifier: "com.sublimetext.4", mode: .selection),
        Preset(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", mode: .selection),
    ]
}

enum OpenTargetStore {
    static let extensionBundleIdentifier = "com.musfixes.OpenInGhostty.FinderExtension"

    /// Standard Application Support path for the current process:
    /// - In the unsandboxed host app: ~/Library/Application Support/morf/targets.json
    /// - In the sandboxed Finder extension: ~/Library/Containers/<ext>/Data/Library/Application Support/morf/targets.json
    static var currentProcessStorageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("morf", isDirectory: true).appendingPathComponent("targets.json")
    }

    /// Extension container storage URL, written by the unsandboxed host app so the
    /// sandboxed Finder extension can read user-configured targets without App Groups.
    static var extensionContainerStorageURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Containers/\(extensionBundleIdentifier)/Data/Library/Application Support/morf", isDirectory: true)
            .appendingPathComponent("targets.json")
    }

    static func load(from url: URL = currentProcessStorageURL) -> [OpenTarget] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([OpenTarget].self, from: data)
        else {
            return [.ghosttyDefault]
        }
        return decoded
    }

    static func save(_ targets: [OpenTarget], to urls: [URL]? = nil) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(targets)
        let destinations = urls ?? [currentProcessStorageURL, extensionContainerStorageURL]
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

    /// Ensures the extension container has a synced copy of the host's configuration on launch.
    static func syncToExtensionContainer() {
        let targets = load(from: currentProcessStorageURL)
        try? save(targets)
    }
}
