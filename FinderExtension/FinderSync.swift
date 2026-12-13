import AppKit
import FinderSync
import OSLog

@objc(GhosttyFinderSync)
final class FinderSync: FIFinderSync {
    private let logger = Logger(subsystem: "com.musfixes.OpenInGhostty.FinderExtension", category: "Finder")
    private var contextualURLs: [URL] = []
    private lazy var menuIcon: NSImage? = Self.makeMenuIcon(systemSymbolName: "terminal")
    private lazy var convertMenuIcon: NSImage? = Self.makeMenuIcon(systemSymbolName: "arrow.triangle.2.circlepath")

    private static func makeMenuIcon(systemSymbolName: String) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: systemSymbolName, accessibilityDescription: nil) else { return nil }
        // Finder flattens extension menu images across its process boundary,
        // losing the SF Symbol's adaptive template rendering. Bake in a neutral
        // gray, like Finder's other contextual-menu icons, before handing it off.
        let image = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            NSColor.systemGray.setFill()
            rect.fill(using: .sourceIn)
            return true
        }
        image.isTemplate = false
        return image
    }

    override init() {
        super.init()
        updateObservedDirectories()
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(updateObservedDirectories), name: name, object: nil
            )
        }
    }

    deinit { NSWorkspace.shared.notificationCenter.removeObserver(self) }

    @objc private func updateObservedDirectories() {
        // Finder Sync observes descendants; root covers local folders, explicit
        // volume roots also cover external disks and mounted network shares.
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []
        FIFinderSyncController.default().directoryURLs = Set([URL(fileURLWithPath: "/")] + volumes)
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let controller = FIFinderSyncController.default()
        let urls: [URL]
        switch menuKind {
        case .contextualMenuForContainer:
            urls = controller.targetedURL().map { [$0] } ?? []
        case .contextualMenuForItems:
            urls = controller.selectedItemURLs() ?? []
        default:
            return nil
        }
        guard !urls.isEmpty else { return nil }
        let menu = NSMenu()
        let item = NSMenuItem(title: "Open in Ghostty", action: #selector(openInGhostty(_:)), keyEquivalent: "")
        item.target = self
        item.image = menuIcon
        // Finder proxies NSMenuItems across processes; representedObject does not
        // survive that handoff. Keep the captured context in the extension.
        contextualURLs = urls
        menu.addItem(item)

        if menuKind == .contextualMenuForItems, let groups = ConversionMenuPlan.menuGroups(for: urls) {
            let convertItem = NSMenuItem(title: "Convert to", action: nil, keyEquivalent: "")
            convertItem.image = convertMenuIcon
            let submenu = NSMenu(title: "Convert to")
            for (groupIndex, group) in groups.enumerated() {
                if groupIndex > 0 {
                    submenu.addItem(.separator())
                }
                for option in group {
                    let optionItem = NSMenuItem(title: option.title, action: #selector(convertSelection(_:)), keyEquivalent: "")
                    optionItem.target = self
                    optionItem.tag = option.format.menuTag
                    submenu.addItem(optionItem)
                }
            }
            convertItem.submenu = submenu
            menu.addItem(convertItem)
        }

        return menu
    }

    @objc private func openInGhostty(_ sender: NSMenuItem) {
        guard let request = OpenRequest.url(for: contextualURLs) else { return }
        forwardToHost(request)
    }

    @objc private func convertSelection(_ sender: NSMenuItem) {
        guard let format = ConversionFormat.from(menuTag: sender.tag)
            ?? ConversionFormat.from(menuTitle: sender.title),
              let request = ConvertRequest.url(for: contextualURLs, format: format)
        else { return }
        forwardToHost(request)
    }

    private func forwardToHost(_ request: URL) {
        // The containing application is three levels above Contents/PlugIns/*.appex.
        let host = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.open([request], withApplicationAt: host, configuration: configuration) { [logger] _, error in
            if let error { logger.error("Could not launch host: \(error.localizedDescription, privacy: .public)") }
        }
    }
}
