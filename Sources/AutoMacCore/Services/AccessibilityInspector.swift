import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Reads interactive UI elements from the frontmost macOS application via Accessibility APIs.
/// Enables `AXEnhancedUserInterface` on Chromium/Electron apps and prioritizes `AXWebArea`
/// page content so websites and web apps expose clickable buttons, links, and inputs.
public enum AccessibilityInspector {
    private static let interactiveRoles: Set<String> = [
        kAXButtonRole as String,
        kAXTextFieldRole as String,
        "AXSearchField",
        kAXTextAreaRole as String,
        "AXLink",
        kAXCheckBoxRole as String,
        kAXRadioButtonRole as String,
        kAXPopUpButtonRole as String,
        kAXComboBoxRole as String,
        kAXMenuButtonRole as String,
        kAXMenuItemRole as String,
        "AXTab",
        "AXDisclosureTriangle"
    ]

    private static let interactiveActions: Set<String> = [
        kAXPressAction as String,
        kAXConfirmAction as String,
        kAXPickAction as String,
        "AXOpen",
        kAXShowMenuAction as String,
        kAXIncrementAction as String,
        kAXDecrementAction as String
    ]

    public struct AXHitResult: Equatable, Sendable {
        public let role: String
        public let label: String?
        public let isClickable: Bool
        public let isInWebContent: Bool

        public var description: String {
            let short = role.replacingOccurrences(of: "AX", with: "")
            if let label, !label.isEmpty {
                return "\(short) \"\(label)\""
            }
            return short.isEmpty ? "UI element" : short
        }

        /// True ONLY when macOS Accessibility definitively identifies a native (non-web) static text/heading
        /// label with zero pressable actions on itself or its immediate parent containers.
        public var isDefinitivelyNonClickableStaticHeader: Bool {
            !isClickable && !isInWebContent && (role == (kAXStaticTextRole as String) || role == "AXHeading")
        }
    }

    public struct RawAXElement: Sendable {
        public let role: String
        public let label: String
        public let normalizedCenter: NormalizedPoint
        public let normalizedRect: CGRect
        public let inWebContent: Bool
        public let isTextInput: Bool
    }

    @MainActor
    public static func focusedTextInputLabel(
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        preferredPID: pid_t? = nil
    ) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let targetPID: pid_t
        if let preferredPID, preferredPID != excludingPID {
            targetPID = preferredPID
        } else if let frontApp = NSWorkspace.shared.frontmostApplication,
                  frontApp.processIdentifier != excludingPID {
            targetPID = frontApp.processIdentifier
        } else if let tracked = TargetAppTracker.shared.resolveTargetPID() {
            targetPID = tracked
        } else {
            return nil
        }

        let appElement = AXUIElementCreateApplication(targetPID)
        guard let focused = copyElementAttribute(appElement, attribute: kAXFocusedUIElementAttribute as CFString) else {
            return nil
        }

        let role = copyStringAttribute(focused, attribute: kAXRoleAttribute as CFString) ?? ""
        let subrole = copyStringAttribute(focused, attribute: kAXSubroleAttribute as CFString) ?? ""
        var valueSettable: DarwinBoolean = false
        let canSetValue = AXUIElementIsAttributeSettable(focused, kAXValueAttribute as CFString, &valueSettable) == .success && valueSettable.boolValue

        let isTextRole = role == (kAXTextFieldRole as String)
            || role == "AXSearchField"
            || role == (kAXTextAreaRole as String)
            || role == (kAXComboBoxRole as String)
            || subrole == "AXSearchField"

        guard isTextRole || (canSetValue && role != (kAXSliderRole as String) && role != (kAXScrollBarRole as String)) else {
            return nil
        }

        let placeholder = copyStringAttribute(focused, attribute: "AXPlaceholderValue" as CFString)
        let desc = copyStringAttribute(focused, attribute: kAXDescriptionAttribute as CFString)
        let title = copyStringAttribute(focused, attribute: kAXTitleAttribute as CFString)
        let raw = [placeholder, desc, title]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Search / Text Field"
        return String(raw.prefix(54))
    }

    /// O(1) `<1ms` Accessibility hit-test at an exact CoreGraphics screen coordinate (zero tree walk).
    /// Walks up at most 2 ancestors so hitting an `AXStaticText` inside an `AXButton` is correctly classified as clickable.
    @MainActor
    public static func hitTest(at point: CGPoint, pid: pid_t) -> AXHitResult? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.03)
        var hitRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(appElement, Float(point.x), Float(point.y), &hitRef) == .success,
              let element = hitRef else {
            return nil
        }
        AXUIElementSetMessagingTimeout(element, 0.03)
        let role = copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) ?? ""
        let label = bestLabel(of: element)

        var isClickable = isElementDirectlyInteractive(element, role: role)
        var isInWebContent = (role == "AXWebArea")

        // Walk up ancestors: 2 levels for clickability (e.g. label inside button/link/cell), up to 8 for AXWebArea detection.
        var cursor: AXUIElement? = element
        for depth in 1...8 {
            guard let parent = cursor.flatMap({ copyElementAttribute($0, attribute: kAXParentAttribute as CFString) }) else {
                break
            }
            AXUIElementSetMessagingTimeout(parent, 0.02)
            let parentRole = copyStringAttribute(parent, attribute: kAXRoleAttribute as CFString) ?? ""
            if parentRole == "AXWebArea" {
                isInWebContent = true
                break
            }
            if depth <= 2 && !isClickable && isElementDirectlyInteractive(parent, role: parentRole) {
                isClickable = true
            }
            if parentRole == (kAXWindowRole as String) || parentRole == (kAXApplicationRole as String) {
                break
            }
            cursor = parent
        }

        return AXHitResult(
            role: role,
            label: label,
            isClickable: isClickable,
            isInWebContent: isInWebContent
        )
    }

    /// O(1) `<1ms` Accessibility hit-test formatted as a concise debug string.
    @MainActor
    public static func describeElement(at point: CGPoint, pid: pid_t) -> String? {
        hitTest(at: point, pid: pid)?.description
    }

    /// Fast bounded (`<= 55ms`) Accessibility scan that classifies visible frontmost-window elements into
    /// verified CLICKABLE controls (interactive role or `AXPress`/action support) vs. NON-CLICKABLE static headers
    /// (e.g. Calendar's `"December 2026"` or `"Sun 20"`), without running OCR or drawing badges over the screenshot.
    @MainActor
    public static func inspectClickabilityMap(
        displayBounds: CGRect,
        excludingPID: pid_t,
        preferredPID: pid_t? = nil,
        maxClickable: Int = 28,
        maxNonClickable: Int = 10
    ) -> ScreenClickabilityMap? {
        guard AXIsProcessTrusted(), displayBounds.width > 0, displayBounds.height > 0 else { return nil }

        let targetPID: pid_t
        if let preferredPID, preferredPID != excludingPID {
            targetPID = preferredPID
        } else if let frontApp = NSWorkspace.shared.frontmostApplication,
                  frontApp.processIdentifier != excludingPID {
            targetPID = frontApp.processIdentifier
        } else if let tracked = TargetAppTracker.shared.resolveTargetPID() {
            targetPID = tracked
        } else {
            return nil
        }

        let appElement = AXUIElementCreateApplication(targetPID)
        AXUIElementSetMessagingTimeout(appElement, 0.04)

        var windowRoot: AXUIElement = appElement
        if let focusedWindow = copyElementAttribute(appElement, attribute: kAXFocusedWindowAttribute as CFString) {
            windowRoot = focusedWindow
        } else if let mainWindow = copyElementAttribute(appElement, attribute: kAXMainWindowAttribute as CFString) {
            windowRoot = mainWindow
        }
        AXUIElementSetMessagingTimeout(windowRoot, 0.04)

        let deadline = ContinuousClock.now + .milliseconds(55)
        var clickable: [ScreenClickabilityMap.Entry] = []
        var nonClickable: [ScreenClickabilityMap.Entry] = []
        var seenClickableCenters: [CGPoint] = []
        var seenStaticLabels: Set<String> = []
        var visited = 0
        let maxNodes = 260

        func walk(_ element: AXUIElement, depth: Int, insideClickableAncestor: Bool, insideWebArea: Bool) {
            guard depth <= 9,
                  visited < maxNodes,
                  (clickable.count < maxClickable || nonClickable.count < maxNonClickable),
                  !Task.isCancelled,
                  ContinuousClock.now < deadline else { return }
            visited += 1
            AXUIElementSetMessagingTimeout(element, 0.025)

            let role = copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) ?? ""
            let inWeb = insideWebArea || role == "AXWebArea"
            let directlyClickable = isElementDirectlyInteractive(element, role: role)
            let isNowClickable = insideClickableAncestor || directlyClickable

            if directlyClickable, clickable.count < maxClickable, let frame = copyFrame(of: element) {
                if frame.width >= 10, frame.height >= 10,
                   frame.width <= displayBounds.width * 0.9,
                   frame.height <= displayBounds.height * 0.85,
                   displayBounds.intersects(frame) {
                    let center = CGPoint(x: frame.midX, y: frame.midY)
                    if displayBounds.contains(center),
                       !seenClickableCenters.contains(where: { hypot($0.x - center.x, $0.y - center.y) < 12 }) {
                        if let label = bestLabel(of: element), !label.isEmpty {
                            seenClickableCenters.append(center)
                            let normX = ((center.x - displayBounds.origin.x) / displayBounds.width) * 1000.0
                            let normY = ((center.y - displayBounds.origin.y) / displayBounds.height) * 1000.0
                            clickable.append(.init(
                                role: role,
                                label: label,
                                normalizedCenter: NormalizedPoint(x: normX.rounded(), y: normY.rounded()),
                                isClickable: true
                            ))
                        }
                    }
                }
            } else if !inWeb && !isNowClickable
                        && (role == (kAXStaticTextRole as String) || role == "AXHeading")
                        && nonClickable.count < maxNonClickable,
                      let frame = copyFrame(of: element) {
                // Capture prominent native non-clickable headers/labels (e.g. Calendar "December 2026", "Sun 20")
                if frame.width >= 20, frame.height >= 12,
                   frame.width <= displayBounds.width * 0.65,
                   displayBounds.intersects(frame) {
                    let center = CGPoint(x: frame.midX, y: frame.midY)
                    if displayBounds.contains(center),
                       let label = bestLabel(of: element),
                       label.count >= 2,
                       !seenStaticLabels.contains(label.lowercased()) {
                        seenStaticLabels.insert(label.lowercased())
                        let normX = ((center.x - displayBounds.origin.x) / displayBounds.width) * 1000.0
                        let normY = ((center.y - displayBounds.origin.y) / displayBounds.height) * 1000.0
                        nonClickable.append(.init(
                            role: role,
                            label: label,
                            normalizedCenter: NormalizedPoint(x: normX.rounded(), y: normY.rounded()),
                            isClickable: false
                        ))
                    }
                }
            }

            if let children = copyElementArrayAttribute(element, attribute: kAXChildrenAttribute as CFString) {
                for child in children.prefix(40) {
                    if visited >= maxNodes || ContinuousClock.now >= deadline { break }
                    walk(child, depth: depth + 1, insideClickableAncestor: isNowClickable, insideWebArea: inWeb)
                }
            }
        }

        walk(windowRoot, depth: 0, insideClickableAncestor: false, insideWebArea: false)
        let map = ScreenClickabilityMap(clickable: clickable, nonClickable: nonClickable)
        return map.isEmpty ? nil : map
    }

    private static func isElementDirectlyInteractive(_ element: AXUIElement, role: String) -> Bool {
        if interactiveRoles.contains(role) || role == "AXSegmentedControl" {
            return true
        }
        // Check actual macOS Accessibility action list (`AXPress`, `AXConfirm`, `AXPick`, `AXOpen`, `AXShowMenu`, etc.)
        var namesRef: CFArray?
        if AXUIElementCopyActionNames(element, &namesRef) == .success,
           let names = namesRef as? [String],
           names.contains(where: { interactiveActions.contains($0) }) {
            // Avoid flagging giant window/scroll/group containers that expose AXShowMenu only
            if role == (kAXWindowRole as String) || role == (kAXScrollAreaRole as String) || role == "AXSplitGroup" {
                return false
            }
            return true
        }
        return false
    }

    private static func bestLabel(of element: AXUIElement) -> String? {
        let title = copyStringAttribute(element, attribute: kAXTitleAttribute as CFString)
        let desc = copyStringAttribute(element, attribute: kAXDescriptionAttribute as CFString)
        let placeholder = copyStringAttribute(element, attribute: "AXPlaceholderValue" as CFString)
        let help = copyStringAttribute(element, attribute: kAXHelpAttribute as CFString)
        let value = copyStringAttribute(element, attribute: kAXValueAttribute as CFString)
        guard let raw = [title, desc, placeholder, help, value]
            .compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) else {
            return nil
        }
        return String(raw.prefix(44))
    }

    @MainActor
    public static func inspectFrontmostWindowElements(
        displayBounds: CGRect,
        excludingPID: pid_t,
        preferredPID: pid_t? = nil,
        maxElements: Int = 35
    ) -> [RawAXElement] {
        guard AXIsProcessTrusted() else { return [] }
        guard displayBounds.width > 0, displayBounds.height > 0 else { return [] }

        let targetPID: pid_t
        if let preferredPID, preferredPID != excludingPID {
            targetPID = preferredPID
        } else if let frontApp = NSWorkspace.shared.frontmostApplication,
                  frontApp.processIdentifier != excludingPID {
            targetPID = frontApp.processIdentifier
        } else if let tracked = TargetAppTracker.shared.resolveTargetPID() {
            targetPID = tracked
        } else {
            return []
        }

        let appElement = AXUIElementCreateApplication(targetPID)
        AXUIElementSetMessagingTimeout(appElement, 0.05)

        // Enable accessibility DOM exposure in Chromium/Electron apps (Chrome, Arc, Brave, WhatsApp, Slack, VS Code)
        _ = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        var windowRoot: AXUIElement = appElement
        if let focusedWindow = copyElementAttribute(appElement, attribute: kAXFocusedWindowAttribute as CFString) {
            windowRoot = focusedWindow
        } else if let mainWindow = copyElementAttribute(appElement, attribute: kAXMainWindowAttribute as CFString) {
            windowRoot = mainWindow
        }
        AXUIElementSetMessagingTimeout(windowRoot, 0.05)

        // Bound total AX walk so heavy Electron/web DOMs never stall the main actor
        let overallDeadline = ContinuousClock.now + .milliseconds(120)

        // First try to locate an AXWebArea (actual webpage DOM in Safari / Chrome / Electron)
        let webArea = findWebArea(in: windowRoot, maxDepth: 9, maxNodes: 160, deadline: overallDeadline)

        var collected: [RawAXElement] = []
        var acceptedCenters: [CGPoint] = []

        func collect(from root: AXUIElement, inWebContent: Bool, maxDepth: Int, maxNodes: Int, limit: Int) {
            var visited = 0

            func walk(_ element: AXUIElement, depth: Int) {
                guard depth <= maxDepth,
                      visited < maxNodes,
                      collected.count < limit,
                      !Task.isCancelled,
                      ContinuousClock.now < overallDeadline else { return }
                visited += 1
                AXUIElementSetMessagingTimeout(element, 0.04)

                let role = copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) ?? ""
                if interactiveRoles.contains(role), let frame = copyFrame(of: element) {
                    if frame.width >= 10,
                       frame.height >= 10,
                       frame.width <= displayBounds.width * 0.95,
                       frame.height <= displayBounds.height * 0.9,
                       displayBounds.intersects(frame) {
                        let center = CGPoint(x: frame.midX, y: frame.midY)
                        if displayBounds.contains(center) {
                            let tooClose = acceptedCenters.contains { hypot($0.x - center.x, $0.y - center.y) < 18 }
                            if !tooClose {
                                let title = copyStringAttribute(element, attribute: kAXTitleAttribute as CFString)
                                let desc = copyStringAttribute(element, attribute: kAXDescriptionAttribute as CFString)
                                let placeholder = copyStringAttribute(element, attribute: "AXPlaceholderValue" as CFString)
                                let help = copyStringAttribute(element, attribute: kAXHelpAttribute as CFString)
                                let value = copyStringAttribute(element, attribute: kAXValueAttribute as CFString)

                                let rawLabel = [title, desc, placeholder, help, value]
                                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                                    .first { !$0.isEmpty } ?? ""

                                let cleanedLabel = String(rawLabel.prefix(54))
                                let isTextInput = role == (kAXTextFieldRole as String)
                                    || role == "AXSearchField"
                                    || role == (kAXTextAreaRole as String)
                                    || role == (kAXComboBoxRole as String)

                                if !cleanedLabel.isEmpty || isTextInput {
                                    acceptedCenters.append(center)
                                    let normX = ((center.x - displayBounds.origin.x) / displayBounds.width) * 1000.0
                                    let normY = ((center.y - displayBounds.origin.y) / displayBounds.height) * 1000.0
                                    let normRect = CGRect(
                                        x: ((frame.origin.x - displayBounds.origin.x) / displayBounds.width) * 1000.0,
                                        y: ((frame.origin.y - displayBounds.origin.y) / displayBounds.height) * 1000.0,
                                        width: (frame.width / displayBounds.width) * 1000.0,
                                        height: (frame.height / displayBounds.height) * 1000.0
                                    )
                                    collected.append(RawAXElement(
                                        role: role,
                                        label: cleanedLabel,
                                        normalizedCenter: NormalizedPoint(x: normX, y: normY),
                                        normalizedRect: normRect,
                                        inWebContent: inWebContent,
                                        isTextInput: isTextInput
                                    ))
                                }
                            }
                        }
                    }
                }

                if let children = copyElementArrayAttribute(element, attribute: kAXChildrenAttribute as CFString) {
                    for child in children.prefix(48) {
                        if visited >= maxNodes || collected.count >= limit { break }
                        walk(child, depth: depth + 1)
                    }
                }
            }

            walk(root, depth: 0)
        }

        // Prioritize web page DOM elements FIRST when inside a browser or Electron app!
        if let webArea {
            collect(from: webArea, inWebContent: true, maxDepth: 14, maxNodes: 520, limit: maxElements - 4)
        }
        // Then fill remaining budget with native window controls (address bar, sidebar, buttons)
        collect(from: windowRoot, inWebContent: false, maxDepth: 8, maxNodes: 220, limit: maxElements)

        return collected
    }

    static func findWebArea(in root: AXUIElement, maxDepth: Int, maxNodes: Int, deadline: ContinuousClock.Instant? = nil) -> AXUIElement? {
        var visited = 0
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var head = 0

        while head < queue.count, visited < maxNodes {
            let (current, depth) = queue[head]
            head += 1
            visited += 1

            if Task.isCancelled { return nil }
            if let deadline {
                if ContinuousClock.now >= deadline { return nil }
                AXUIElementSetMessagingTimeout(current, 0.05)
            }
            let role = copyStringAttribute(current, attribute: kAXRoleAttribute as CFString) ?? ""
            if role == "AXWebArea" {
                return current
            }

            guard depth < maxDepth else { continue }
            if let children = copyElementArrayAttribute(current, attribute: kAXChildrenAttribute as CFString) {
                for child in children.prefix(32) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return nil
    }

    private static func copyStringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success else { return nil }
        return value as? String
    }

    private static func copyElementAttribute(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let cf = value, CFGetTypeID(cf) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(cf, to: AXUIElement.self)
    }

    private static func copyElementArrayAttribute(_ element: AXUIElement, attribute: CFString) -> [AXUIElement]? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let array = value as? [AXUIElement] else {
            return nil
        }
        return array
    }

    private static func copyFrame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }

        var position = CGPoint.zero
        var size = CGSize.zero
        let posAX = unsafeDowncast(posVal, to: AXValue.self)
        let sizeAX = unsafeDowncast(sizeVal, to: AXValue.self)
        guard AXValueGetValue(posAX, .cgPoint, &position),
              AXValueGetValue(sizeAX, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: position, size: size)
    }
}
