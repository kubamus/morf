import AppKit
import FinderSync
import OSLog

@objc(GhosttyFinderSync)
final class FinderSync: FIFinderSync {
    private let logger = Logger(subsystem: "com.musfixes.OpenInGhostty.FinderExtension", category: "Finder")
    private var contextualURLs: [URL] = []
    private var contextualTargets: [OpenTarget] = []
    private var iconCache: [String: NSImage] = [:]

    private func menuIcon(systemSymbolName: String) -> NSImage? {
        if let cached = iconCache[systemSymbolName] { return cached }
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
        iconCache[systemSymbolName] = image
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

        let enabledTargets = OpenTargetStore.load().filter(\.isEnabled)
        let convertGroups = menuKind == .contextualMenuForItems ? ConversionMenuPlan.menuGroups(for: urls) : nil
        guard !enabledTargets.isEmpty || convertGroups != nil else { return nil }

        // Finder proxies NSMenuItems across processes; representedObject does not
        // survive that handoff. Keep the captured context in the extension.
        contextualURLs = urls
        contextualTargets = enabledTargets

        let menu = NSMenu()

        if enabledTargets.count <= 3 {
            for (index, target) in enabledTargets.enumerated() {
                let item = NSMenuItem(title: target.menuTitle, action: #selector(openInTarget(_:)), keyEquivalent: "")
                item.target = self
                item.tag = index + 1
                item.image = menuIcon(systemSymbolName: target.menuSymbolName)
                menu.addItem(item)
            }
        } else {
            let openInItem = NSMenuItem(title: "Open in", action: nil, keyEquivalent: "")
            openInItem.image = menuIcon(systemSymbolName: "arrow.up.forward.app")
            let submenu = NSMenu(title: "Open in")
            for (index, target) in enabledTargets.enumerated() {
                let item = NSMenuItem(title: target.name, action: #selector(openInTarget(_:)), keyEquivalent: "")
                item.target = self
                item.tag = index + 1
                item.image = menuIcon(systemSymbolName: target.menuSymbolName)
                submenu.addItem(item)
            }
            openInItem.submenu = submenu
            menu.addItem(openInItem)
        }

        if let groups = convertGroups {
            let convertItem = NSMenuItem(title: "Convert to", action: nil, keyEquivalent: "")
            convertItem.image = menuIcon(systemSymbolName: "arrow.triangle.2.circlepath")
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

    @objc private func openInTarget(_ sender: NSMenuItem) {
        let target: OpenTarget?
        if sender.tag > 0, contextualTargets.indices.contains(sender.tag - 1) {
            target = contextualTargets[sender.tag - 1]
        } else {
            target = contextualTargets.first { $0.menuTitle == sender.title || $0.name == sender.title }
        }
        guard let request = OpenRequest.url(for: contextualURLs, targetID: target?.id) else { return }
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
