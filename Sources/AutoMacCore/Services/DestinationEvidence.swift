import AppKit
import ApplicationServices

/// Practical destination verification that handles real-world web redirects, tracking parameters,
/// and varying browser Accessibility exposure (Safari, Chrome, Firefox, Arc).
enum DestinationEvidence {
    enum State: Equatable {
        case ready, waiting, unknown, lostFocus
    }

    private static func canonicalHost(_ host: String) -> String {
        var h = host.lowercased()
        if h.hasPrefix("www.") { h = String(h.dropFirst(4)) }
        else if h.hasPrefix("m.") { h = String(h.dropFirst(2)) }
        switch h {
        case "gmail.com": return "mail.google.com"
        case "twitter.com": return "x.com"
        default: return h
        }
    }

    static func equivalent(_ expected: URL, _ actual: URL, search: Bool) -> Bool {
        guard let a = URLComponents(url: expected, resolvingAgainstBaseURL: false),
              let b = URLComponents(url: actual, resolvingAgainstBaseURL: false),
              let aScheme = a.scheme?.lowercased(), ["http", "https"].contains(aScheme),
              let bScheme = b.scheme?.lowercased(), ["http", "https"].contains(bScheme),
              let aHost = a.host?.lowercased(), !aHost.isEmpty,
              let bHost = b.host?.lowercased(), !bHost.isEmpty,
              a.user == nil, b.user == nil, a.password == nil, b.password == nil else { return false }

        // Allow http -> https upgrades; disallow https -> http downgrades and mismatched ports
        if aScheme == "https" && bScheme != "https" { return false }
        let expectedPort = a.port ?? (aScheme == "https" ? 443 : 80)
        let actualPort = b.port ?? (bScheme == "https" ? 443 : 80)
        guard expectedPort == actualPort else { return false }

        let normExpectedHost = canonicalHost(aHost)
        let normActualHost = canonicalHost(bHost)
        guard normExpectedHost == normActualHost else { return false }

        let expectedPath = a.percentEncodedPath.isEmpty ? "/" : a.percentEncodedPath
        let actualPath = b.percentEncodedPath.isEmpty ? "/" : b.percentEncodedPath

        if !search {
            // Homepage navigations routinely redirect (e.g. x.com -> x.com/home, gmail -> /mail/u/0/#inbox)
            if expectedPath == "/" {
                return true
            }
            let trimA = expectedPath.hasSuffix("/") ? String(expectedPath.dropLast()) : expectedPath
            let trimB = actualPath.hasSuffix("/") ? String(actualPath.dropLast()) : actualPath
            return trimB == trimA || trimB.hasPrefix(trimA + "/")
        }

        // Google Maps encodes search queries in the path (/maps/search/<query>) and often redirects to /maps/place/...
        if normExpectedHost == "google.com" && expectedPath.hasPrefix("/maps/search/") {
            return actualPath.hasPrefix("/maps")
        }

        // For search URLs, require every expected query item to be present in actual (allowing extra tracking params)
        func normalizedItems(_ c: URLComponents) -> [String: String] {
            var copy = c
            copy.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
            var map: [String: String] = [:]
            for item in copy.queryItems ?? [] {
                map[item.name.lowercased()] = (item.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            return map
        }

        let expectedItems = normalizedItems(a)
        let actualItems = normalizedItems(b)
        if expectedItems.isEmpty {
            return true
        }
        return expectedItems.allSatisfy { key, val in
            actualItems[key] == val
        }
    }

    static func query(_ url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let prefix = "/maps/search/"
        if let host = parts.host?.lowercased(), canonicalHost(host) == "google.com", parts.percentEncodedPath.hasPrefix(prefix) {
            return String(parts.percentEncodedPath.dropFirst(prefix.count)).removingPercentEncoding
        }
        let key: String
        switch parts.host?.lowercased().replacingOccurrences(of: "www.", with: "") {
        case "youtube.com": key = "search_query"
        case "amazon.com": key = "k"
        case "en.wikipedia.org": key = "search"
        case "linkedin.com": key = "keywords"
        default: key = "q"
        }
        return parts.queryItems?.first { $0.name == key }?.value
    }

    static func page(expected: URL, search: Bool, document: URL?, webURL: URL?, title: String, loaded: Bool?) -> State {
        let urls = [document, webURL].compactMap { $0 }
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let loweredTitle = text.lowercased()

        let blockedPrefixes = ["loading", "sign in", "log in", "access denied", "page not found", "can't open the page", "problem loading page"]
        if loaded == false || blockedPrefixes.contains(where: { loweredTitle.hasPrefix($0) }) {
            return .waiting
        }

        if !urls.isEmpty {
            guard urls.contains(where: { equivalent(expected, $0, search: search) }) else {
                return .waiting
            }
            CommandTiming.current?.mark(.navigation)
            if !text.isEmpty && !urls.contains(where: { $0.absoluteString == text }) {
                return .ready
            }
            return loaded == true ? .ready : .waiting
        }

        // Many browsers (notably Firefox and Chromium without full AX DOM) don't expose kAXURLAttribute,
        // so fall back to matching the window title against the search term or destination host!
        guard !text.isEmpty else { return .unknown }
        if search, let term = query(expected), !term.isEmpty, text.localizedCaseInsensitiveContains(term) {
            CommandTiming.current?.mark(.navigation)
            return .ready
        }
        if !search, let host = expected.host {
            let brand = canonicalHost(host).split(separator: ".").first.map(String.init) ?? ""
            if brand.count >= 3 && text.localizedCaseInsensitiveContains(brand) {
                CommandTiming.current?.mark(.navigation)
                return .ready
            }
        }
        return .unknown
    }

    static func folder(_ name: String, document: URL?) -> Bool {
        guard let expected = ShortcutCatalog.directory(name), let document, document.isFileURL else { return false }
        return document.resolvingSymlinksInPath().standardizedFileURL.path == expected.resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func pane(_ key: String, title: String) -> Bool {
        guard let pane = ShortcutCatalog.panes.first(where: { $0.key == key }) else { return false }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if key == "accessibility" {
            return trimmed.localizedCaseInsensitiveContains("accessibility")
                || trimmed.localizedCaseInsensitiveContains("privacy")
        }
        return pane.matches(trimmed) || trimmed.localizedCaseInsensitiveContains(pane.title)
    }

    @MainActor final class Observer {
        private var sawTargetApp = false

        func read(_ shortcut: MacShortcut) -> State {
            let bundle: String
            switch shortcut {
            case .navigate(_, let target, _): bundle = target.bundleID
            case .openFolder: bundle = "com.apple.finder"
            case .openSettingsPane: bundle = "com.apple.systempreferences"
            default: return .unknown
            }
            guard !Task.isCancelled else { return .lostFocus }
            guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == bundle else {
                return sawTargetApp ? .lostFocus : .waiting
            }
            sawTargetApp = true
            guard AXIsProcessTrusted() else { return .unknown }

            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.12)
            func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
                var result: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
                return result
            }
            func url(_ raw: CFTypeRef?) -> URL? {
                if let url = raw as? URL { return url }
                guard let text = raw as? String else { return nil }
                return text.hasPrefix("/") ? URL(fileURLWithPath: text) : URL(string: text)
            }
            guard let ref = value(root, kAXFocusedWindowAttribute) ?? value(root, kAXMainWindowAttribute),
                  CFGetTypeID(ref) == AXUIElementGetTypeID() else {
                return .waiting
            }
            let window = unsafeDowncast(ref, to: AXUIElement.self)
            if case .navigate = shortcut {
                _ = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
            AXUIElementSetMessagingTimeout(window, 0.12)
            let title = value(window, kAXTitleAttribute) as? String ?? ""
            let document = url(value(window, kAXDocumentAttribute))
            switch shortcut {
            case .openFolder(let name):
                if DestinationEvidence.folder(name, document: document) { return .ready }
                if !title.isEmpty && title.caseInsensitiveCompare(name) == .orderedSame { return .ready }
                return .waiting
            case .openSettingsPane(let key):
                return DestinationEvidence.pane(key, title: title) ? .ready : .waiting
            case .navigate(let raw, _, let search):
                guard let expected = URL(string: raw) else { return .unknown }
                let area = AccessibilityInspector.findWebArea(in: window, maxDepth: 10, maxNodes: 140, deadline: .now + .milliseconds(80))
                if let area { AXUIElementSetMessagingTimeout(area, 0.1) }
                let webURL = area.flatMap { url(value($0, kAXURLAttribute)) }
                let webTitle = area.flatMap { value($0, kAXTitleAttribute) as? String }
                let loaded = area.flatMap { element -> Bool? in
                    if let flag = value(element, "AXLoaded") as? Bool { return flag }
                    return (value(element, "AXLoadingProgress") as? Double).map { $0 >= 0.99 }
                }
                return DestinationEvidence.page(
                    expected: expected,
                    search: search,
                    document: document,
                    webURL: webURL,
                    title: (webTitle?.isEmpty == false ? webTitle! : title),
                    loaded: loaded
                )
            default: return .unknown
            }
        }
    }
}
