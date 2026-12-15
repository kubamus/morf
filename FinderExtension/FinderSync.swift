import AppKit
import FinderSync
import OSLog

@objc(GhosttyFinderSync)
final class FinderSync: FIFinderSync {
    private struct NewFileMenuAction {
        let typeID: String
        let targetURL: URL
    }

    private let logger = Logger(subsystem: "com.musfixes.OpenInGhostty.FinderExtension", category: "Finder")
    private var contextualURLs: [URL] = []
    private var contextualTargets: [OpenTarget] = []
    private var contextualCustomActions: [CustomAction] = []
    private var contextualImageActions: [ImageAction] = []
    private var newFileSnapshots: [[Int: NewFileMenuAction]] = []
    private var nextNewFileTag = 1_000
    private var iconCache: [String: NSImage] = [:]

    override var toolbarItemName: String { "New File" }
    override var toolbarItemToolTip: String { "Create a file with morf" }
    override var toolbarItemImage: NSImage {
        NSImage(systemSymbolName: "doc.badge.plus", accessibilityDescription: "New File") ?? NSImage()
    }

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

        if menuKind == .toolbarItemMenu {
            let target = controller.targetedURL() ?? controller.selectedItemURLs()?.first
            return makeToolbarNewFileMenu(targetURL: target)
        }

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

        let isContainer = menuKind == .contextualMenuForContainer
        let menuConfig = ContextMenuConfiguration.load()
        let enabledTargets = OpenTargetStore.load().filter(\.isEnabled)
        let newFileConfig = (try? NewFileConfiguration.load()) ?? NewFileConfiguration()
        let enabledNewFiles = newFileConfig.enabledTypes
        let convertGroups = menuKind == .contextualMenuForItems ? ConversionMenuPlan.menuGroups(for: urls) : nil
        let isImageSelection = menuKind == .contextualMenuForItems
            && urls.allSatisfy { FileCategory.category(for: $0) == .image }

        // Finder proxies NSMenuItems across processes; representedObject does not
        // survive that handoff. Keep the captured context in the extension.
        contextualURLs = urls
        contextualTargets = enabledTargets

        let menu = NSMenu()
        var matchedCustomActions: [CustomAction] = []
        var matchedImageActions: [ImageAction] = []

        for entry in menuConfig.entries where entry.isEnabled {
            switch entry.kind {
            case .builtIn(.openIn):
                guard !enabledTargets.isEmpty else { continue }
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

            case .builtIn(.copyPath):
                let title = urls.count > 1 ? "Copy Paths" : "Copy Path"
                let copyItem = NSMenuItem(title: title, action: #selector(copyPaths(_:)), keyEquivalent: "")
                copyItem.target = self
                copyItem.image = menuIcon(systemSymbolName: BuiltInContextMenuAction.copyPath.symbolName)
                menu.addItem(copyItem)

            case .builtIn(.newFile):
                if !enabledNewFiles.isEmpty, let targetURL = urls.first {
                    addNewFileItems(to: menu, config: newFileConfig, targetURL: targetURL)
                }

            case .builtIn(.convertTo):
                if let groups = convertGroups {
                    let convertItem = NSMenuItem(title: "Convert to", action: nil, keyEquivalent: "")
                    convertItem.image = menuIcon(systemSymbolName: BuiltInContextMenuAction.convertTo.symbolName)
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
                    submenu.addItem(.separator())
                    let customOptionsItem = NSMenuItem(title: "Convert with Options…", action: #selector(openConvertOptions(_:)), keyEquivalent: "")
                    customOptionsItem.target = self
                    submenu.addItem(customOptionsItem)
                    let prefsItem = NSMenuItem(title: "Defaults…", action: #selector(openConvertSettings(_:)), keyEquivalent: "")
                    prefsItem.target = self
                    submenu.addItem(prefsItem)
                    convertItem.submenu = submenu
                    menu.addItem(convertItem)
                }

            case .builtIn(.imageTools):
                if isImageSelection {
                    let toolsItem = NSMenuItem(title: "Image Tools", action: nil, keyEquivalent: "")
                    toolsItem.image = menuIcon(systemSymbolName: BuiltInContextMenuAction.imageTools.symbolName)
                    let submenu = NSMenu(title: "Image Tools")

                    let resizeItem = NSMenuItem(title: "Resize…", action: #selector(openResizeDialog(_:)), keyEquivalent: "")
                    resizeItem.target = self
                    submenu.addItem(resizeItem)

                    let compressItem = NSMenuItem(title: "Compress…", action: #selector(openCompressDialog(_:)), keyEquivalent: "")
                    compressItem.target = self
                    submenu.addItem(compressItem)

                    matchedImageActions.append(.stripMetadata)
                    let stripItem = NSMenuItem(title: "Strip Metadata", action: #selector(runImageAction(_:)), keyEquivalent: "")
                    stripItem.target = self
                    stripItem.tag = matchedImageActions.count
                    submenu.addItem(stripItem)

                    submenu.addItem(.separator())
                    let prefsItem = NSMenuItem(title: "Defaults…", action: #selector(openConvertSettings(_:)), keyEquivalent: "")
                    prefsItem.target = self
                    submenu.addItem(prefsItem)
                    toolsItem.submenu = submenu
                    menu.addItem(toolsItem)
                }

            case .custom(let actionID):
                guard let action = menuConfig.customAction(id: actionID),
                      action.matches(urls: urls, isContainer: isContainer)
                else { continue }
                matchedCustomActions.append(action)
                let customItem = NSMenuItem(title: action.name, action: #selector(runCustomAction(_:)), keyEquivalent: "")
                customItem.target = self
                customItem.tag = matchedCustomActions.count
                customItem.image = menuIcon(systemSymbolName: action.symbolName)
                menu.addItem(customItem)
            }
        }

        contextualCustomActions = matchedCustomActions
        contextualImageActions = matchedImageActions
        return menu.items.isEmpty ? nil : menu
    }

    private func makeToolbarNewFileMenu(targetURL: URL?) -> NSMenu {
        let menu = NSMenu(title: "New File")
        let config = (try? NewFileConfiguration.load()) ?? NewFileConfiguration()
        let enabledTypes = config.enabledTypes
        var snapshot: [Int: NewFileMenuAction] = [:]

        if let targetURL, !enabledTypes.isEmpty {
            for type in enabledTypes {
                let item = NSMenuItem(title: type.title, action: #selector(createNewFile(_:)), keyEquivalent: "")
                item.target = self
                item.tag = allocateNewFileTag()
                snapshot[item.tag] = NewFileMenuAction(typeID: type.id, targetURL: targetURL)
                menu.addItem(item)
            }
        } else {
            let message = enabledTypes.isEmpty ? "Enable file types in morf…" : "Choose a Finder folder to create a file"
            menu.addItem(NSMenuItem(title: message, action: nil, keyEquivalent: ""))
        }
        recordNewFileSnapshot(snapshot)

        menu.addItem(.separator())
        let customize = NSMenuItem(title: "Customize…", action: #selector(openNewFileSettings(_:)), keyEquivalent: "")
        customize.target = self
        menu.addItem(customize)
        return menu
    }

    private func addNewFileItems(to menu: NSMenu, config: NewFileConfiguration, targetURL: URL) {
        var snapshot: [Int: NewFileMenuAction] = [:]
        let enabledTypes = config.enabledTypes
        let containerMenu: NSMenu
        if config.useSubmenu {
            let parent = NSMenuItem(title: "New File", action: nil, keyEquivalent: "")
            parent.image = menuIcon(systemSymbolName: "doc.badge.plus")
            let submenu = NSMenu(title: "New File")
            parent.submenu = submenu
            menu.addItem(parent)
            containerMenu = submenu
        } else {
            containerMenu = menu
        }

        for type in enabledTypes {
            let item = NSMenuItem(title: type.title, action: #selector(createNewFile(_:)), keyEquivalent: "")
            item.target = self
            item.tag = allocateNewFileTag()
            if !config.useSubmenu {
                item.image = menuIcon(systemSymbolName: "doc.badge.plus")
            }
            snapshot[item.tag] = NewFileMenuAction(typeID: type.id, targetURL: targetURL)
            containerMenu.addItem(item)
        }
        recordNewFileSnapshot(snapshot)

        if config.useSubmenu {
            containerMenu.addItem(.separator())
            let customize = NSMenuItem(title: "Customize…", action: #selector(openNewFileSettings(_:)), keyEquivalent: "")
            customize.target = self
            containerMenu.addItem(customize)
        }
    }

    private func allocateNewFileTag() -> Int {
        let tag = nextNewFileTag
        nextNewFileTag += 1
        return tag
    }

    private func recordNewFileSnapshot(_ snapshot: [Int: NewFileMenuAction]) {
        newFileSnapshots.append(snapshot)
        if newFileSnapshots.count > 8 {
            newFileSnapshots.removeFirst(newFileSnapshots.count - 8)
        }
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

    @objc private func createNewFile(_ sender: NSMenuItem) {
        guard let action = newFileSnapshots.reversed().compactMap({ $0[sender.tag] }).first,
              let request = NewFileRequest.url(for: action.targetURL, typeID: action.typeID)
        else { return }
        forwardToHost(request)
    }

    @objc private func openNewFileSettings(_ sender: NSMenuItem) {
        guard let request = NewFileRequest.settingsURL else { return }
        forwardToHost(request, activates: true)
    }

    @objc private func convertSelection(_ sender: NSMenuItem) {
        guard let format = ConversionFormat.from(menuTag: sender.tag)
            ?? ConversionFormat.from(menuTitle: sender.title)
        else { return }

        if ConversionPreferences.load().alwaysPromptConvertOptions {
            guard let request = ConvertRequest.optionsURL(for: contextualURLs, format: format) else { return }
            forwardToHost(request, activates: true)
        } else {
            guard let request = ConvertRequest.url(for: contextualURLs, format: format) else { return }
            forwardToHost(request)
        }
    }

    @objc private func openConvertOptions(_ sender: NSMenuItem) {
        guard let request = ConvertRequest.optionsURL(for: contextualURLs) else { return }
        forwardToHost(request, activates: true)
    }

    @objc private func openResizeDialog(_ sender: NSMenuItem) {
        guard let request = ImageDialogRequest.url(for: contextualURLs, kind: .resize) else { return }
        forwardToHost(request, activates: true)
    }

    @objc private func openCompressDialog(_ sender: NSMenuItem) {
        guard let request = ImageDialogRequest.url(for: contextualURLs, kind: .compress) else { return }
        forwardToHost(request, activates: true)
    }

    @objc private func openConvertSettings(_ sender: NSMenuItem) {
        guard let request = ConvertRequest.settingsURL else { return }
        forwardToHost(request, activates: true)
    }

    @objc private func runImageAction(_ sender: NSMenuItem) {
        let action: ImageAction?
        if sender.tag > 0, contextualImageActions.indices.contains(sender.tag - 1) {
            action = contextualImageActions[sender.tag - 1]
        } else {
            action = contextualImageActions.first { $0.displayTitle == sender.title }
        }
        guard let action,
              let request = ImageActionRequest.url(for: contextualURLs, action: action)
        else { return }
        forwardToHost(request)
    }

    @objc private func copyPaths(_ sender: NSMenuItem) {
        guard let request = CopyPathRequest.url(for: contextualURLs) else { return }
        forwardToHost(request)
    }

    @objc private func runCustomAction(_ sender: NSMenuItem) {
        let action: CustomAction?
        if sender.tag > 0, contextualCustomActions.indices.contains(sender.tag - 1) {
            action = contextualCustomActions[sender.tag - 1]
        } else {
            action = contextualCustomActions.first { $0.name == sender.title }
        }
        guard let action,
              let request = CustomActionRequest.url(for: contextualURLs, actionID: action.id)
        else { return }
        forwardToHost(request)
    }

    private func forwardToHost(_ request: URL, activates: Bool = false) {
        // The containing application is three levels above Contents/PlugIns/*.appex.
        let host = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        NSWorkspace.shared.open([request], withApplicationAt: host, configuration: configuration) { [logger] _, error in
            if let error { logger.error("Could not launch host: \(error.localizedDescription, privacy: .public)") }
        }
    }
}
