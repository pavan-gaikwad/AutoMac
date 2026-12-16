import AppKit
import ApplicationServices
import Foundation

/// Represents a single actionable command discovered from a macOS application's native Menu Bar (`AXMenuBar`).
public struct MenuBarItem: Equatable, Hashable, Codable, Sendable {
    /// Menu hierarchy path, e.g. `["View", "Go to Date…"]` or `["File", "Export as PDF…"]`.
    public let path: [String]
    /// Leaf menu item title.
    public let title: String
    /// Optional keyboard shortcut string if advertised (e.g. `"⇧⌘T"`).
    public let shortcut: String?

    public init(path: [String], title: String? = nil, shortcut: String? = nil) {
        self.path = path
        self.title = title ?? path.last ?? ""
        self.shortcut = shortcut
    }

    public var displayPath: String {
        let joined = path.joined(separator: " > ")
        if let shortcut, !shortcut.isEmpty {
            return "\(joined) (\(shortcut))"
        }
        return joined
    }
}

/// Universal macOS `AXMenuBar` introspector & direct 1-step executor.
/// Automatically discovers and triggers native commands in ANY macOS app (Calendar, Notes, Mail,
/// Finder, Preview, Xcode, Slack, Figma, VS Code, etc.) via `AXPress` in `<15ms` with zero per-app hardcoding.
@MainActor
public enum MenuBarService {
    private struct CacheEntry {
        let pid: pid_t
        let timestamp: Date
        let items: [MenuBarItem]
    }

    private static var cache: [String: CacheEntry] = [:]
    private static let cacheTTL: TimeInterval = 45.0

    public static func invalidateCache(for bundleID: String? = nil) {
        if let bundleID {
            cache.removeValue(forKey: bundleID)
        } else {
            cache.removeAll()
        }
    }

    /// Reads (or returns cached) actionable menu items from the frontmost/target application's `AXMenuBar`.
    /// Bounded by a strict `60ms` deadline so even huge apps (Xcode, Logic, Photoshop) never stall the main actor.
    public static func menuItems(
        forPID pid: pid_t,
        bundleID: String? = nil
    ) -> [MenuBarItem] {
        guard AXIsProcessTrusted() else { return [] }
        let cacheKey = bundleID ?? "pid:\(pid)"
        if let cached = cache[cacheKey],
           cached.pid == pid,
           Date().timeIntervalSince(cached.timestamp) < cacheTTL {
            return cached.items
        }

        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.04)
        guard let menuBar = copyElement(appEl, attr: kAXMenuBarAttribute as CFString),
              let topMenus = copyChildren(menuBar) else {
            return []
        }

        let deadline = ContinuousClock.now + .milliseconds(60)
        var discovered: [MenuBarItem] = []
        var seenPaths: Set<String> = []
        let maxItems = 180

        for topItem in topMenus.dropFirst() { // Drop Apple menu ()
            guard discovered.count < maxItems, ContinuousClock.now < deadline else { break }
            AXUIElementSetMessagingTimeout(topItem, 0.025)
            guard let topTitle = copyString(topItem, attr: kAXTitleAttribute as CFString)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !topTitle.isEmpty,
                  topTitle != "Help" else { continue }

            // Each AXMenuBarItem holds a single AXMenu child containing its AXMenuItems
            guard let topChildren = copyChildren(topItem),
                  let menu = topChildren.first else { continue }
            collectMenu(
                menu,
                prefix: [topTitle],
                depth: 0,
                maxDepth: 1,
                deadline: deadline,
                maxItems: maxItems,
                seenPaths: &seenPaths,
                into: &discovered
            )
        }

        cache[cacheKey] = CacheEntry(pid: pid, timestamp: Date(), items: discovered)
        return discovered
    }

    /// Filters a full menu catalog to the top `maxCount` items most relevant to `goal`.
    public nonisolated static func relevantItems(
        for goal: String,
        in items: [MenuBarItem],
        maxCount: Int = 6
    ) -> [MenuBarItem] {
        guard !items.isEmpty else { return [] }
        let stopWords: Set<String> = [
            "the", "and", "for", "with", "that", "this", "from", "into", "please", "can", "you",
            "app", "mac", "open", "click", "press", "menu", "item", "button", "here", "now", "to", "in", "on", "of", "a", "an"
        ]
        let tokens = goal.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stopWords.contains($0) }
        guard !tokens.isEmpty else { return [] }

        let scored: [(MenuBarItem, Double)] = items.compactMap { item in
            let titleLower = normalizeTitle(item.title)
            let fullLower = item.path.map(normalizeTitle).joined(separator: " ")
            var score = 0.0
            var matchedTokens = 0

            if tokens.count >= 2 {
                let phrase = tokens.joined(separator: " ")
                if titleLower == phrase { score += 40.0 }
                else if titleLower.contains(phrase) { score += 26.0 }
            }
            for token in tokens {
                if titleLower == token {
                    score += 18.0
                    matchedTokens += 1
                } else if titleLower.split(whereSeparator: \.isWhitespace).contains(where: { String($0) == token }) {
                    score += 12.0
                    matchedTokens += 1
                } else if titleLower.contains(token) {
                    score += 6.0
                    matchedTokens += 1
                } else if fullLower.contains(token) {
                    score += 3.0
                    matchedTokens += 1
                }
            }
            guard matchedTokens > 0 && score >= 10.0 else { return nil }
            // Slight bonus for shallower items with shortcuts
            if item.path.count == 2 { score += 1.5 }
            if item.shortcut != nil { score += 1.0 }
            return (item, score)
        }

        return scored
            .sorted { $0.1 > $1.1 }
            .prefix(maxCount)
            .map(\.0)
    }

    /// Directly invokes a native menu bar item by its path (e.g. `["View", "Go to Date…"]`) via `AXPress` in `<15ms`.
    public static func performMenuAction(
        path: [String],
        preferredAppName: String? = nil
    ) async -> ActionExecutionResult {
        guard AXIsProcessTrusted() else {
            return ActionExecutionResult(
                succeeded: false,
                message: "Accessibility permission is required to trigger menu bar commands."
            )
        }
        let cleanPath = path.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard cleanPath.count >= 2 else {
            return ActionExecutionResult(succeeded: false, message: "Invalid menu path (need at least Menu > Item).")
        }

        guard let pid = TargetAppTracker.shared.resolveTargetPID(preferredAppName: preferredAppName) else {
            return ActionExecutionResult(succeeded: false, message: "Could not resolve target application for menu action.")
        }
        let focused = await TargetAppTracker.shared.ensureFocused(pid: pid)
        guard focused else {
            return ActionExecutionResult(succeeded: false, message: "Could not focus target application for menu action.")
        }

        var appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.12)
        var topMenus: [AXUIElement]? = {
            guard let menuBar = copyElement(appEl, attr: kAXMenuBarAttribute as CFString) else { return nil }
            return copyChildren(menuBar)
        }()
        if topMenus == nil {
            // Brief settle retry in case the target app just finished activating and exposing its AXMenuBar.
            try? await Task.sleep(nanoseconds: 60_000_000)
            let retryPID = TargetAppTracker.shared.resolveTargetPID(preferredAppName: preferredAppName) ?? pid
            appEl = AXUIElementCreateApplication(retryPID)
            AXUIElementSetMessagingTimeout(appEl, 0.12)
            if let menuBar = copyElement(appEl, attr: kAXMenuBarAttribute as CFString) {
                topMenus = copyChildren(menuBar)
            }
        }
        guard let topMenus else {
            let appLabel = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
            return ActionExecutionResult(succeeded: false, message: "Target application (\(appLabel)) has no accessible menu bar.")
        }

        let targetTop = normalizeTitle(cleanPath[0])
        guard let matchedTop = topMenus.first(where: { el in
            guard let t = copyString(el, attr: kAXTitleAttribute as CFString) else { return false }
            return normalizeTitle(t) == targetTop
        }) else {
            return ActionExecutionResult(succeeded: false, message: "Menu \"\(cleanPath[0])\" was not found.")
        }

        var currentContainer: AXUIElement? = copyChildren(matchedTop)?.first
        for segmentIndex in 1..<cleanPath.count {
            guard let menu = currentContainer, let items = copyChildren(menu) else {
                return ActionExecutionResult(
                    succeeded: false,
                    message: "Menu path \"\(cleanPath.joined(separator: " > "))\" could not be traversed."
                )
            }
            let needle = normalizeTitle(cleanPath[segmentIndex])
            guard let match = items.first(where: { el in
                guard let t = copyString(el, attr: kAXTitleAttribute as CFString) else { return false }
                return normalizeTitle(t) == needle
            }) ?? items.first(where: { el in
                guard let t = copyString(el, attr: kAXTitleAttribute as CFString) else { return false }
                let norm = normalizeTitle(t)
                return norm.hasPrefix(needle) || needle.hasPrefix(norm)
            }) else {
                return ActionExecutionResult(
                    succeeded: false,
                    message: "Menu item \"\(cleanPath[segmentIndex])\" was not found under \(cleanPath[0])."
                )
            }

            if segmentIndex == cleanPath.count - 1 {
                if !isEnabled(match) {
                    return ActionExecutionResult(
                        succeeded: false,
                        message: "Menu item \"\(cleanPath.joined(separator: " > "))\" is currently disabled."
                    )
                }
                guard !Task.isCancelled else {
                    return ActionExecutionResult(succeeded: false, message: "Action cancelled.")
                }
                CommandTiming.current?.mark(.dispatch)
                let status = AXUIElementPerformAction(match, kAXPressAction as CFString)
                if status == .success {
                    CommandTiming.current?.mark(.effect)
                    return ActionExecutionResult(
                        succeeded: true,
                        message: "Triggered menu \(cleanPath.joined(separator: " > "))."
                    )
                }
                return ActionExecutionResult(
                    succeeded: false,
                    message: "Menu press failed for \"\(cleanPath.joined(separator: " > "))\" (AX error \(status.rawValue))."
                )
            } else {
                currentContainer = copyChildren(match)?.first
            }
        }

        return ActionExecutionResult(succeeded: false, message: "Menu item not found.")
    }

    // MARK: - Private AX Helpers

    private static func collectMenu(
        _ menu: AXUIElement,
        prefix: [String],
        depth: Int,
        maxDepth: Int,
        deadline: ContinuousClock.Instant,
        maxItems: Int,
        seenPaths: inout Set<String>,
        into result: inout [MenuBarItem]
    ) {
        guard result.count < maxItems, ContinuousClock.now < deadline else { return }
        AXUIElementSetMessagingTimeout(menu, 0.025)
        guard let children = copyChildren(menu) else { return }

        for item in children.prefix(48) {
            guard result.count < maxItems, ContinuousClock.now < deadline else { break }
            AXUIElementSetMessagingTimeout(item, 0.02)
            guard let rawTitle = copyString(item, attr: kAXTitleAttribute as CFString)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawTitle.isEmpty,
                  isEnabled(item) else { continue }

            let fullPath = prefix + [rawTitle]
            let subChildren = copyChildren(item)
            if let subMenu = subChildren?.first, depth < maxDepth {
                collectMenu(
                    subMenu,
                    prefix: fullPath,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    deadline: deadline,
                    maxItems: maxItems,
                    seenPaths: &seenPaths,
                    into: &result
                )
            } else if subChildren?.isEmpty ?? true {
                let key = fullPath.map(normalizeTitle).joined(separator: ">")
                guard !seenPaths.contains(key) else { continue }
                seenPaths.insert(key)
                let shortcut = formatShortcut(for: item)
                result.append(MenuBarItem(path: fullPath, title: rawTitle, shortcut: shortcut))
            }
        }
    }

    private static func formatShortcut(for item: AXUIElement) -> String? {
        guard let cmdChar = copyString(item, attr: "AXMenuItemCmdChar" as CFString), !cmdChar.isEmpty else {
            return nil
        }
        var modsRef: CFTypeRef?
        let rawMods: Int = {
            if AXUIElementCopyAttributeValue(item, "AXMenuItemCmdModifiers" as CFString, &modsRef) == .success,
               let n = modsRef as? Int {
                return n
            }
            return 0
        }()
        // macOS AXMenuItemCmdModifiers bitmask: 0=Cmd, bit0(1)=Shift, bit1(2)=Option, bit2(4)=Control, bit3(8)=NoCommand
        var prefix = ""
        if (rawMods & 4) != 0 { prefix += "⌃" }
        if (rawMods & 2) != 0 { prefix += "⌥" }
        if (rawMods & 1) != 0 { prefix += "⇧" }
        if (rawMods & 8) == 0 { prefix += "⌘" }
        return "\(prefix)\(cmdChar.uppercased())"
    }

    nonisolated static func normalizeTitle(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isEnabled(_ el: AXUIElement) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXEnabledAttribute as CFString, &ref) == .success,
              let enabled = ref as? Bool else {
            return true
        }
        return enabled
    }

    private static func copyString(_ el: AXUIElement, attr: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func copyElement(_ el: AXUIElement, attr: CFString) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr, &ref) == .success,
              let cf = ref, CFGetTypeID(cf) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(cf, to: AXUIElement.self)
    }

    private static func copyChildren(_ el: AXUIElement) -> [AXUIElement]? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
              let array = ref as? [AXUIElement] else { return nil }
        return array
    }
}
