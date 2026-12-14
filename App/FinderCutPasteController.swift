import AppKit
import ApplicationServices
import Carbon.HIToolbox
import os

@MainActor
final class FinderCutPasteController {
    static let shared = FinderCutPasteController()

    private static let finderBundleID = "com.apple.finder"
    private static let axTimeout: Float = 0.5
    private static let syntheticEventMarker: Int64 = 0x4D55_5346_4958 // "MUSFIX"
    private static let textInputRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
        "AXSearchField",
    ]

    private static let log = Logger(subsystem: "com.musfixes.OpenInGhostty", category: "CutPaste")

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var cutChangeCount: Int?
    private var captureTask: Task<Void, Never>?

    var isRunning: Bool { eventTap != nil }

    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func promptAccessibilityPermission() {
        let key = "AXTrustedCheckOptionPrompt"
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @discardableResult
    func start() -> Bool {
        guard eventTap == nil else { return true }
        guard Self.isAccessibilityTrusted else {
            Self.log.info("Event tap not started: accessibility not trusted")
            return false
        }

        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<FinderCutPasteController>.fromOpaque(userInfo).takeUnretainedValue()
                return MainActor.assumeIsolated {
                    controller.handleEvent(type: type, event: event)
                }
            },
            userInfo: userInfo
        ) else {
            Self.log.error("Event tap creation failed")
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        Self.log.info("Event tap started")
        return true
    }

    func stop() {
        captureTask?.cancel()
        captureTask = nil
        cutChangeCount = nil

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        runLoopSource = nil
        eventTap = nil
        Self.log.info("Event tap stopped")
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            Self.log.error("Event tap re-enabled after \(type == .tapDisabledByTimeout ? "timeout" : "user input", privacy: .public)")
            return Unmanaged.passUnretained(event)
        }

        // Events we synthesized ourselves (fallback ⌘C / ⌘⌥V) pass through untouched.
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventMarker {
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let relevantModifiers: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]
        guard event.flags.intersection(relevantModifiers) == .maskCommand else {
            return Unmanaged.passUnretained(event)
        }

        guard let key = keyCharacter(for: event), key == "x" || key == "c" || key == "v" else {
            return Unmanaged.passUnretained(event)
        }

        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.finderBundleID else {
            return Unmanaged.passUnretained(event)
        }

        // Never hijack Cut/Copy/Paste while the user is renaming a file or typing in a search/input field.
        if isEditingText() {
            return Unmanaged.passUnretained(event)
        }

        switch key {
        case "c":
            captureTask?.cancel()
            cutChangeCount = nil
            return Unmanaged.passUnretained(event)

        case "x":
            let preCopyCount = NSPasteboard.general.changeCount
            cutChangeCount = nil
            Self.log.debug("Cut started, changeCount \(preCopyCount)")
            // Swallow ⌘X and trigger Finder's Copy asynchronously so the tap returns immediately.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if Self.pressFinderMenuItem(cmdChar: "C", modifiers: 0) {
                    Self.log.info("Copy via AX menu press")
                } else {
                    Self.log.info("Copy via key fallback")
                    Self.postKeystroke(kVK_ANSI_C, flags: .maskCommand)
                }
                self.captureCutPasteboardChange(after: preCopyCount)
            }
            return nil

        case "v":
            if let expected = cutChangeCount,
               NSPasteboard.general.changeCount == expected,
               Self.pasteboardContainsFiles()
            {
                cutChangeCount = nil
                Self.log.debug("Paste converted to move")
                DispatchQueue.main.async {
                    if Self.pressFinderMenuItem(cmdChar: "V", modifiers: 2) {
                        Self.log.info("Move via AX menu press")
                    } else {
                        Self.log.info("Move via key fallback")
                        Self.postKeystroke(kVK_ANSI_V, flags: [.maskCommand, .maskAlternate])
                    }
                }
                return nil
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func captureCutPasteboardChange(after preCopyCount: Int) {
        captureTask?.cancel()
        captureTask = Task { @MainActor [weak self] in
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 25_000_000)
                if Task.isCancelled { return }
                let current = NSPasteboard.general.changeCount
                if current != preCopyCount {
                    if Self.pasteboardContainsFiles() {
                        self?.cutChangeCount = current
                        Self.log.info("Cut armed, changeCount \(current)")
                    } else {
                        Self.log.info("Cut capture failed: no file URL type on pasteboard")
                    }
                    return
                }
            }
            Self.log.info("Cut capture failed: timed out waiting for pasteboard change")
        }
    }

    private func keyCharacter(for event: CGEvent) -> String? {
        // Prefer the typed character so non-QWERTY layouts (e.g. Dvorak) match the right keys.
        if let chars = NSEvent(cgEvent: event)?.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty {
            return chars
        }
        switch Int(event.getIntegerValueField(.keyboardEventKeycode)) {
        case kVK_ANSI_X: return "x"
        case kVK_ANSI_C: return "c"
        case kVK_ANSI_V: return "v"
        default: return nil
        }
    }

    private func isEditingText() -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, Self.axTimeout)
        var focusedRef: CFTypeRef?
        let focusedStatus = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard focusedStatus == .success, let focusedElement = focusedRef else {
            return false
        }
        // swiftlint:disable:next force_cast
        let element = focusedElement as! AXUIElement
        AXUIElementSetMessagingTimeout(element, Self.axTimeout)
        var roleRef: CFTypeRef?
        let roleStatus = AXUIElementCopyAttributeValue(
            element,
            kAXRoleAttribute as CFString,
            &roleRef
        )
        if roleStatus == .success, let role = roleRef as? String, Self.textInputRoles.contains(role) {
            return true
        }
        return false
    }

    private static func postKeystroke(_ keyCode: Int, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        for keyDown in [true, false] {
            guard let ev = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: keyDown) else {
                log.error("Failed to create synthetic key event")
                continue
            }
            ev.flags = flags
            ev.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
            ev.post(tap: .cghidEventTap)
        }
    }

    /// Presses the Finder menu item with the given key equivalent (locale-independent). Returns true on success.
    private static func pressFinderMenuItem(cmdChar: String, modifiers: Int) -> Bool {
        guard let finder = NSWorkspace.shared.frontmostApplication,
              finder.bundleIdentifier == finderBundleID
        else {
            log.error("AX press failed: Finder not frontmost")
            return false
        }
        let app = AXUIElementCreateApplication(finder.processIdentifier)
        AXUIElementSetMessagingTimeout(app, axTimeout)

        guard let menuBar = axElement(app, kAXMenuBarAttribute) else {
            log.error("AX press failed: no menu bar")
            return false
        }
        for barItem in axChildren(menuBar) {
            for menu in axChildren(barItem) {
                for item in axChildren(menu) {
                    var charRef: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(item, kAXMenuItemCmdCharAttribute as CFString, &charRef) == .success,
                          let char = charRef as? String,
                          char.caseInsensitiveCompare(cmdChar) == .orderedSame
                    else { continue }
                    var modRef: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(item, kAXMenuItemCmdModifiersAttribute as CFString, &modRef) == .success,
                          (modRef as? NSNumber)?.intValue == modifiers
                    else { continue }

                    var enabledRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabledRef) == .success,
                       let enabled = enabledRef as? Bool, !enabled
                    {
                        log.info("AX menu item \(cmdChar, privacy: .public)/\(modifiers) is disabled")
                        return false
                    }
                    let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
                    if result != .success {
                        log.error("AX press failed with error \(result.rawValue)")
                    }
                    return result == .success
                }
            }
        }
        log.info("AX menu item \(cmdChar, privacy: .public)/\(modifiers) not found")
        return false
    }

    private static func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID()
        else { return nil }
        // swiftlint:disable:next force_cast
        return (ref as! AXUIElement)
    }

    private static func axChildren(_ element: AXUIElement) -> [AXUIElement] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref) == .success else { return [] }
        return ref as? [AXUIElement] ?? []
    }

    private static func pasteboardContainsFiles() -> Bool {
        // Metadata only: reading pasteboard contents can trigger the macOS pasteboard privacy prompt.
        NSPasteboard.general.types?.contains(.fileURL) ?? false
    }
}
