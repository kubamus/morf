import AppKit
import ApplicationServices
import Carbon.HIToolbox

@MainActor
final class FinderCutPasteController {
    static let shared = FinderCutPasteController()

    private static let finderBundleID = "com.apple.finder"
    private static let textInputRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
        "AXSearchField",
    ]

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
        guard Self.isAccessibilityTrusted else { return false }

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
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        return true
    }

    func stop() {
        captureTask?.cancel()
        captureTask = nil
        cutChangeCount = nil

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        runLoopSource = nil
        eventTap = nil
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.finderBundleID else {
            return Unmanaged.passUnretained(event)
        }

        let relevantModifiers: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]
        guard event.flags.intersection(relevantModifiers) == .maskCommand else {
            return Unmanaged.passUnretained(event)
        }

        guard let key = keyCharacter(for: event), key == "x" || key == "c" || key == "v" else {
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
            // Rewrite ⌘X to ⌘C so Finder places the selected files on the pasteboard.
            event.setIntegerValueField(.keyboardEventKeycode, value: Int64(kVK_ANSI_C))
            captureCutPasteboardChange(after: preCopyCount)
            return Unmanaged.passUnretained(event)

        case "v":
            if let expected = cutChangeCount,
               NSPasteboard.general.changeCount == expected,
               Self.pasteboardContainsFiles()
            {
                cutChangeCount = nil
                // Rewrite ⌘V to ⌘⌥V so Finder performs its native "Move Item Here" (with Undo & conflict dialogs).
                event.flags.insert(.maskAlternate)
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func captureCutPasteboardChange(after preCopyCount: Int) {
        captureTask?.cancel()
        captureTask = Task { @MainActor [weak self] in
            for _ in 0..<16 {
                try? await Task.sleep(nanoseconds: 25_000_000)
                if Task.isCancelled { return }
                let current = NSPasteboard.general.changeCount
                if current != preCopyCount {
                    if Self.pasteboardContainsFiles() {
                        self?.cutChangeCount = current
                    }
                    return
                }
            }
        }
    }

    private func keyCharacter(for event: CGEvent) -> String? {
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

    private static func pasteboardContainsFiles() -> Bool {
        NSPasteboard.general.canReadObject(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        )
    }
}
