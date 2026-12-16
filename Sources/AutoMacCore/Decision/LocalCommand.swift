import AppKit
import os

public struct AppTarget: Codable, Equatable, Sendable {
    public let name: String
    public let bundleID: String

    static let browsers = [
        AppTarget(name: "Safari", bundleID: "com.apple.Safari"),
        AppTarget(name: "Google Chrome", bundleID: "com.google.Chrome"),
        AppTarget(name: "Firefox", bundleID: "org.mozilla.firefox"),
        AppTarget(name: "Arc", bundleID: "company.thebrowser.Browser"),
        AppTarget(name: "Brave Browser", bundleID: "com.brave.Browser"),
        AppTarget(name: "Microsoft Edge", bundleID: "com.microsoft.edgemac")
    ]
    static let browserAliases = ["chrome": "google chrome", "brave": "brave browser", "edge": "microsoft edge"]
    static func browser(_ name: String) -> AppTarget? {
        let key = name.lowercased()
        return browsers.first { $0.name.lowercased() == (browserAliases[key] ?? key) }
    }

    @MainActor static func installed(_ name: String) -> AppTarget? {
        let workspace = NSWorkspace.shared
        if let known = browser(name) {
            return workspace.urlForApplication(withBundleIdentifier: known.bundleID) == nil ? nil : known
        }
        let matches = workspace.runningApplications.filter {
            $0.activationPolicy == .regular && $0.localizedName?.lowercased() == name.lowercased()
        }
        var ids = Set(matches.compactMap(\.bundleIdentifier))
        let names = MacSystemContextCollector.collectInstalledAppsSample()
        let exact = names.filter { $0.lowercased() == name.lowercased() }
        for item in exact {
            for dir in MacSystemContextCollector.applicationDirectories {
                if let id = Bundle(path: "\(dir)/\(item).app")?.bundleIdentifier { ids.insert(id) }
            }
        }
        guard ids.count == 1, let id = ids.first, id != Bundle.main.bundleIdentifier else { return nil }
        return AppTarget(name: exact.first ?? matches.first?.localizedName ?? name, bundleID: id)
    }

    @MainActor static func handler(for url: URL) -> AppTarget? {
        guard let path = NSWorkspace.shared.urlForApplication(toOpen: url),
              let id = Bundle(url: path)?.bundleIdentifier else { return nil }
        return AppTarget(name: path.deletingPathExtension().lastPathComponent, bundleID: id)
    }
}

/// Lightweight snapshot of what the user is currently looking at (used so "search for XYZ"
/// searches the current website/app in context instead of blindly opening Google).
public struct ActiveScreenContext: Equatable, Sendable {
    public let frontmostAppName: String?
    public let frontmostBundleID: String?
    public let windowTitle: String?
    public let activeTabURL: String?

    public init(
        frontmostAppName: String? = nil,
        frontmostBundleID: String? = nil,
        windowTitle: String? = nil,
        activeTabURL: String? = nil
    ) {
        self.frontmostAppName = frontmostAppName
        self.frontmostBundleID = frontmostBundleID
        self.windowTitle = windowTitle
        self.activeTabURL = activeTabURL
    }

    public var activeBrowser: AppTarget? {
        if let bid = frontmostBundleID,
           let known = AppTarget.browsers.first(where: { $0.bundleID == bid }) {
            return known
        }
        if let name = frontmostAppName {
            return AppTarget.browser(name)
        }
        return nil
    }

    /// Detects if the active browser window/tab is currently on a known searchable site (e.g. Amazon, YouTube, GitHub).
    public var activeKnownSearchSite: (siteKey: String, host: String?)? {
        guard activeBrowser != nil else { return nil }
        let urlObj = activeTabURL.flatMap(URL.init(string:))
        let hostLower = urlObj?.host?.lowercased() ?? ""
        let titleLower = (windowTitle ?? "").lowercased()

        // Match by URL host first (most reliable, preserves regional domains like amazon.in)
        if !hostLower.isEmpty {
            if hostLower.contains("amazon.") { return ("amazon", urlObj?.host) }
            if hostLower.contains("youtube.com") { return ("youtube", urlObj?.host) }
            if hostLower.contains("github.com") { return ("github", urlObj?.host) }
            if hostLower.contains("reddit.com") { return ("reddit", urlObj?.host) }
            if hostLower.contains("wikipedia.org") { return ("wikipedia", urlObj?.host) }
            if hostLower.contains("linkedin.com") { return ("linkedin", urlObj?.host) }
            if hostLower.contains("stackoverflow.com") { return ("stackoverflow", urlObj?.host) }
            if hostLower == "x.com" || hostLower.hasSuffix(".x.com") || hostLower.contains("twitter.com") { return ("x", urlObj?.host) }
            if hostLower.contains("mail.google.com") { return ("gmail", urlObj?.host) }
            if hostLower.contains("perplexity.ai") { return ("perplexity", urlObj?.host) }
            if hostLower.contains("chatgpt.com") { return ("chatgpt", urlObj?.host) }
            if hostLower.contains("google.") && (urlObj?.path.hasPrefix("/maps") == true) { return ("google maps", urlObj?.host) }
            if hostLower.contains("google.") { return ("google", urlObj?.host) }
        }

        // Fall back to window/tab title when the browser (e.g. Firefox) does not expose URL over AX
        if !titleLower.isEmpty {
            if titleLower.contains("amazon.in") { return ("amazon", "www.amazon.in") }
            if titleLower.contains("amazon.co.uk") { return ("amazon", "www.amazon.co.uk") }
            if titleLower.contains("amazon") { return ("amazon", nil) }
            if titleLower.contains("youtube") { return ("youtube", nil) }
            if titleLower.contains("github") { return ("github", nil) }
            if titleLower.contains("reddit") { return ("reddit", nil) }
            if titleLower.contains("wikipedia") { return ("wikipedia", nil) }
            if titleLower.contains("linkedin") { return ("linkedin", nil) }
            if titleLower.contains("stack overflow") { return ("stackoverflow", nil) }
            if titleLower.contains("gmail") { return ("gmail", nil) }
            if titleLower.contains("google maps") { return ("google maps", nil) }
            if titleLower.contains("perplexity") { return ("perplexity", nil) }
            if titleLower.contains("chatgpt") { return ("chatgpt", nil) }
            if titleLower.contains("google") { return ("google", nil) }
        }
        return nil
    }

    /// True if the user is on a non-blank website (not Google/New Tab/Start Page) or inside a non-browser app
    /// that has its own in-app search (e.g. Flipkart, Slack, WhatsApp, Notion, Spotify, Mail, Notes).
    public var hasNonGoogleInContextSearchTarget: Bool {
        if let known = activeKnownSearchSite {
            return known.siteKey != "google"
        }
        if activeBrowser != nil {
            let title = (windowTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let blankTitles = ["", "new tab", "start page", "firefox", "google chrome", "safari", "arc", "brave", "microsoft edge", "mozilla firefox", "untitled"]
            if blankTitles.contains(title) || title.hasPrefix("new tab") || title.hasPrefix("start page") {
                return false
            }
            // User is on some other specific website (e.g., Flipkart, Airbnb, Jira, Docs) -> search IN that site!
            return true
        }
        // Non-browser apps with built-in search (excluding Finder/Desktop when user wants a general web search)
        if let bid = frontmostBundleID?.lowercased() {
            let nonWebDefaultApps: Set<String> = [
                "com.apple.finder",
                "com.apple.dock",
                "com.automac.app"
            ]
            if !nonWebDefaultApps.contains(bid) {
                return true
            }
        }
        return false
    }

    @MainActor
    public static func current() -> ActiveScreenContext {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let targetPID = TargetAppTracker.shared.resolveTargetPID()
        let app = targetPID.flatMap { NSRunningApplication(processIdentifier: $0) }
            ?? NSWorkspace.shared.frontmostApplication
        let resolvedApp = (app?.processIdentifier == ownPID) ? nil : app
        let appName = resolvedApp?.localizedName ?? TargetAppTracker.shared.lastTargetAppName
        let bundleID = resolvedApp?.bundleIdentifier ?? TargetAppTracker.shared.lastTargetBundleID

        var windowTitle: String?
        var tabURL: String?
        if let pid = resolvedApp?.processIdentifier {
            if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
                for entry in list {
                    guard entry[kCGWindowOwnerPID as String] as? pid_t == pid,
                          entry[kCGWindowLayer as String] as? Int == 0,
                          let raw = (entry[kCGWindowName as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !raw.isEmpty else { continue }
                    windowTitle = raw
                    break
                }
            }
            if AXIsProcessTrusted(), let bid = bundleID, AppTarget.browsers.contains(where: { $0.bundleID == bid }) {
                let appEl = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(appEl, 0.05)
                var winRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
                   let cfWin = winRef, CFGetTypeID(cfWin) == AXUIElementGetTypeID() {
                    let winEl = unsafeDowncast(cfWin, to: AXUIElement.self)
                    AXUIElementSetMessagingTimeout(winEl, 0.05)
                    var docRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(winEl, kAXDocumentAttribute as CFString, &docRef) == .success {
                        if let u = docRef as? URL { tabURL = u.absoluteString }
                        else if let s = docRef as? String, s.hasPrefix("http") { tabURL = s }
                    }
                    if windowTitle == nil {
                        var titleRef: CFTypeRef?
                        if AXUIElementCopyAttributeValue(winEl, kAXTitleAttribute as CFString, &titleRef) == .success,
                           let t = titleRef as? String, !t.isEmpty {
                            windowTitle = t
                        }
                    }
                }
            }
        }

        return ActiveScreenContext(
            frontmostAppName: appName,
            frontmostBundleID: bundleID,
            windowTitle: windowTitle,
            activeTabURL: tabURL
        )
    }
}

/// Fast, optimistic local parser for high-confidence everyday commands.
/// Anything ambiguous, multi-step, or outside this grammar cleanly returns `.fallback`
/// so the Planner / Decision Model handles it without blocking the user.
enum LocalCommand: Equatable {
    case run(MacShortcut, followUpVisualGoal: String? = nil)
    case review(String)
    case fallback
    case cancel

    // Only fixed grammar patterns are cached. Never key this by the transcript.
    private static let patterns = OSAllocatedUnfairLock(initialState: [String: NSRegularExpression]())

    static func groups(_ pattern: String, _ input: String) -> [String]? {
        let compiled: NSRegularExpression? = patterns.withLock { cache in
            if let regex = cache[pattern] { return regex }
            let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            cache[pattern] = regex
            return regex
        }
        guard let regex = compiled,
              let match = regex.firstMatch(in: input, range: NSRange(input.startIndex..., in: input)) else { return nil }
        return (1..<match.numberOfRanges).map {
            Range(match.range(at: $0), in: input).map { String(input[$0]) } ?? ""
        }
    }

    static let opener = #"^(?:please\s+)?(?:open|launch|focus|switch to|bring up)\s+"#
    static let browserNames = #"(google chrome|chrome|safari|firefox|arc|brave browser|brave|microsoft edge|edge)"#
    static let sites = "(" + ShortcutCatalog.sites.flatMap(\.names).map(NSRegularExpression.escapedPattern).joined(separator: "|") + ")"
    static let sensitive = #"\b(private|incognito|inprivate|profile|specific tab|existing tab|in this tab|in the current tab)\b"#
    static let revision = #"\b(actually|instead|rather|never mind|nevermind|don't|don’t|do not|cancel)\b"#

    static func corrected(_ text: String) -> String {
        if let parts = groups(opener + browserNames + #"[,\s]+(?:no[,\s]+)?(?:actually|instead)[,\s]+(?:open\s+)?"# + browserNames + #"(.*)$"#, text) {
            let tail = parts[2].trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
            return "Open " + parts[1] + (tail.isEmpty ? "" : (tail.lowercased().hasPrefix("search ") ? " and " : " ") + tail)
        }
        return text
    }

    static func parse(
        _ raw: String,
        resolve: (String) -> AppTarget?,
        handler: (URL) -> AppTarget?,
        activeContext: ActiveScreenContext? = nil
    ) -> LocalCommand {
        var text = corrected(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if groups(#"^(?:.*[,\s]+)?(?:never mind|nevermind|cancel that|cancel)[.!]?$"#, text) != nil { return .cancel }
        if groups(#"^(?:don['’]t|do not|never)\s+(?:open|launch|focus|search|close|pause|resume|unpause|set|play)\b"#, text) != nil {
            return .review("Please enter the action you want.")
        }

        // Fast-path system controls (volume, mute, dark mode)
        if let value = groups(#"^(?:please\s+)?set (?:the )?(?:system |output |mac )?volume (?:to )?(\d+)\s*(?:%|percent)?[.!]?$"#, text)?.first {
            guard let number = Int(value), (0...100).contains(number) else { return .review("Choose a volume between 0 and 100.") }
            return .run(.systemControl(operation: .volumeSet, value: number))
        }
        if groups(#"^(?:please\s+)?(?:turn (?:up )?(?:the )?volume up|volume up|increase (?:the )?volume|louder)[.!]?$"#, text) != nil {
            return .run(.systemControl(operation: .volumeUp))
        }
        if groups(#"^(?:please\s+)?(?:turn (?:down )?(?:the )?volume down|volume down|decrease (?:the )?volume|lower (?:the )?volume|quieter)[.!]?$"#, text) != nil {
            return .run(.systemControl(operation: .volumeDown))
        }
        if groups(#"^(?:please\s+)?(?:mute|unmute|toggle mute)(?: (?:the )?(?:sound|audio|volume|mac))?[.!]?$"#, text) != nil {
            return .run(.systemControl(operation: .muteToggle))
        }
        if groups(#"^(?:please\s+)?(?:turn on|enable) dark mode[.!]?$"#, text) != nil {
            return .run(.systemControl(operation: .darkModeOn))
        }
        if groups(#"^(?:please\s+)?(?:turn off|disable) dark mode[.!]?$"#, text) != nil {
            return .run(.systemControl(operation: .darkModeOff))
        }
        if groups(#"^(?:please\s+)?toggle dark mode[.!]?$"#, text) != nil {
            return .run(.systemControl(operation: .darkModeToggle))
        }

        // Fast-path browser tab & window controls (avoid hitting `sensitive` or LLM overhead)
        if groups(#"^(?:please\s+)?(?:open )?(?:a )?new (?:browser )?tab[.!]?$"#, text) != nil {
            return .run(.browserTab(operation: .new))
        }
        if groups(#"^(?:please\s+)?close (?:this |the |current |active )?(?:browser )?tab[.!]?$"#, text) != nil {
            return .run(.browserTab(operation: .close))
        }
        if groups(#"^(?:please\s+)?reopen (?:the )?(?:last |closed )?tab[.!]?$"#, text) != nil {
            return .run(.browserTab(operation: .reopen))
        }
        if groups(#"^(?:please\s+)?(?:go to |switch to )?(?:the )?next tab[.!]?$"#, text) != nil {
            return .run(.browserTab(operation: .next))
        }
        if groups(#"^(?:please\s+)?(?:go to |switch to )?(?:the )?(?:previous|prev) tab[.!]?$"#, text) != nil {
            return .run(.browserTab(operation: .previous))
        }

        // Compound browser + tab switch: "Go to Firefox and switch to the YouTube tab" / "Open Chrome and go to tab 2"
        if let parts = groups(#"^(?:please\s+)?(?:open|launch|focus|switch to|go to|bring up)\s+"# + browserNames + #"\s*,?\s+(?:and\s+)?(?:then\s+)?(?:switch to|go to|focus|show|open)\s+(?:the\s+)?tab\s+(\d+)[.!]?$"#, text),
           let idx = Int(parts[1]), idx >= 1 {
            return .run(.switchTab(browser: parts[0], query: nil, tabIndex: idx, onlyPlaying: false))
        }
        if let parts = groups(#"^(?:please\s+)?(?:open|launch|focus|switch to|go to|bring up)\s+"# + browserNames + #"\s*,?\s+(?:and\s+)?(?:then\s+)?(?:switch to|go to|focus|show)\s+(?:the |my )?([\p{L}\p{N} ._-]+?)\s+tab[.!]?$"#, text) {
            let tabQuery = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if let ordinal = parseOrdinalTabIndex(tabQuery) {
                return .run(.switchTab(browser: parts[0], query: nil, tabIndex: ordinal, onlyPlaying: false))
            }
            let words = tabQuery.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
            let reserved: Set<String> = ["new", "next", "previous", "prev", "closed", "current", "active", "this", "browser", "a", "an"]
            let hasConjunction = words.contains("and") || words.contains("then") || words.contains("or")
            if !tabQuery.isEmpty && !hasConjunction && words.count <= 4 && !words.allSatisfy({ reserved.contains($0) }) {
                return .run(.switchTab(browser: parts[0], query: tabQuery, tabIndex: nil, onlyPlaying: false))
            }
        }

        // Direct tab switch by number, ordinal ("first/second/third/last tab"), playing state, or title keyword
        if let parts = groups(#"^(?:please\s+)?(?:switch to|go to|focus|show)\s+(?:the\s+)?tab\s+(\d+)(?:\s+in\s+(?:the\s+)?"# + browserNames + #")?[.!]?$"#, text),
           let idx = Int(parts[0]), idx >= 1 {
            let b = parts[1].isEmpty ? nil : parts[1]
            return .run(.switchTab(browser: b, query: nil, tabIndex: idx, onlyPlaying: false))
        }
        if let parts = groups(#"^(?:please\s+)?(?:switch to|go to|focus|show)\s+(?:the\s+)?(?:playing tab|audio tab|tab (?:that(?:'s| is) )?playing(?: (?:audio|sound|music|video))?)(?:\s+in\s+(?:the\s+)?"# + browserNames + #")?[.!]?$"#, text) {
            let b = parts[0].isEmpty ? nil : parts[0]
            return .run(.switchTab(browser: b, query: nil, tabIndex: nil, onlyPlaying: true))
        }
        if let parts = groups(#"^(?:please\s+)?(?:switch to|go to|focus|show)\s+(?:the |my )?([\p{L}\p{N} ._-]+?)\s+tab(?:\s+in\s+(?:the\s+)?"# + browserNames + #")?[.!]?$"#, text) {
            let tabQuery = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let b = parts[1].isEmpty ? nil : parts[1]
            if let ordinal = parseOrdinalTabIndex(tabQuery) {
                return .run(.switchTab(browser: b, query: nil, tabIndex: ordinal, onlyPlaying: false))
            }
            let words = tabQuery.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
            let reserved: Set<String> = ["new", "next", "previous", "prev", "closed", "current", "active", "this", "browser", "a", "an"]
            let hasConjunction = words.contains("and") || words.contains("then") || words.contains("or")
            if !tabQuery.isEmpty && !hasConjunction && words.count <= 4 && !words.allSatisfy({ reserved.contains($0) }) {
                return .run(.switchTab(browser: b, query: tabQuery, tabIndex: nil, onlyPlaying: false))
            }
        }
        if groups(#"^(?:please\s+)?(?:reload|refresh)(?: (?:this |the )?(?:page|tab))?[.!]?$"#, text) != nil {
            return .run(.browserTab(operation: .reload))
        }
        if groups(#"^(?:please\s+)?(?:go back|swipe back)[.!]?$"#, text) != nil {
            return .run(.browserTab(operation: .back))
        }
        if groups(#"^(?:please\s+)?(?:go forward|swipe forward)[.!]?$"#, text) != nil {
            return .run(.browserTab(operation: .forward))
        }
        if groups(#"^(?:please\s+)?find (?:on|in) (?:this |the )?page[.!]?$"#, text) != nil {
            return .run(.browserTab(operation: .find))
        }
        if groups(#"^(?:please\s+)?(?:open )?(?:a )?new window[.!]?$"#, text) != nil {
            return .run(.windowControl(operation: .newWindow))
        }
        if groups(#"^(?:please\s+)?(?:open )?(?:an? )?(?:new )?(?:incognito|private) window[.!]?$"#, text) != nil {
            return .run(.browserTab(operation: .incognito))
        }
        if groups(#"^(?:please\s+)?close (?:this |the |current |active )?window[.!]?$"#, text) != nil {
            return .run(.windowControl(operation: .closeWindow))
        }
        if groups(#"^(?:please\s+)?hide (?:this |the |current |active )?(?:app|application)[.!]?$"#, text) != nil {
            return .run(.windowControl(operation: .hideApp))
        }
        if groups(#"^(?:please\s+)?minimize (?:this |the )?window[.!]?$"#, text) != nil {
            return .run(.windowControl(operation: .minimize))
        }
        if groups(#"^(?:please\s+)?maximize (?:this |the )?window[.!]?$"#, text) != nil {
            return .run(.windowControl(operation: .maximize))
        }
        if groups(#"^(?:please\s+)?(?:(?:make|put) (?:this |the )?window (?:in |into )?full[ -]?screen|(?:enter|toggle) full[ -]?screen|window full[ -]?screen)[.!]?$"#, text) != nil {
            return .run(.windowControl(operation: .fullscreen))
        }
        if groups(#"^(?:please\s+)?(?:exit|leave) (?:the )?video full[ -]?screen[.!]?$"#, text) != nil {
            return .run(.gesture(.exitFullScreen))
        }
        if groups(#"^(?:please\s+)?(?:tile|snap|move|put) (?:this |the )?window (?:to )?(?:the )?left(?: half)?[.!]?$"#, text) != nil {
            return .run(.windowControl(operation: .tileLeft))
        }
        if groups(#"^(?:please\s+)?(?:tile|snap|move|put) (?:this |the )?window (?:to )?(?:the )?right(?: half)?[.!]?$"#, text) != nil {
            return .run(.windowControl(operation: .tileRight))
        }

        // Fast-path standard macOS trackpad, workspace, zoom, scroll, and editing gestures
        if groups(#"^(?:please\s+)?(?:open |show )?mission control[.!]?$"#, text) != nil {
            return .run(.gesture(.missionControl))
        }
        if groups(#"^(?:please\s+)?(?:open |show )?app expos[eé][.!]?$"#, text) != nil {
            return .run(.gesture(.appExpose))
        }
        if groups(#"^(?:please\s+)?(?:show|reveal) (?:the )?desktop[.!]?$"#, text) != nil {
            return .run(.gesture(.showDesktop))
        }
        if groups(#"^(?:please\s+)?(?:(?:switch|go|swipe) (?:to )?(?:the )?(?:left|previous|prev) (?:space|desktop)|(?:switch |swipe )?(?:space|desktop) left|(?:previous|prev) (?:space|desktop))[.!]?$"#, text) != nil {
            return .run(.gesture(.spaceLeft))
        }
        if groups(#"^(?:please\s+)?(?:(?:switch|go|swipe) (?:to )?(?:the )?(?:right|next) (?:space|desktop)|(?:switch |swipe )?(?:space|desktop) right|next (?:space|desktop))[.!]?$"#, text) != nil {
            return .run(.gesture(.spaceRight))
        }
        if groups(#"^(?:please\s+)?(?:switch (?:to )?(?:the )?(?:previous|last) app|switch app|previous app|last app|command tab)[.!]?$"#, text) != nil {
            return .run(.gesture(.switchApp))
        }
        if groups(#"^(?:please\s+)?(?:next window|switch window|cycle windows?)[.!]?$"#, text) != nil {
            return .run(.gesture(.cycleWindow))
        }
        if groups(#"^(?:please\s+)?(?:pinch to )?zoom in[.!]?$"#, text) != nil {
            return .run(.gesture(.zoomIn))
        }
        if groups(#"^(?:please\s+)?(?:pinch to )?zoom out[.!]?$"#, text) != nil {
            return .run(.gesture(.zoomOut))
        }
        if groups(#"^(?:please\s+)?(?:reset zoom|actual size|default zoom)[.!]?$"#, text) != nil {
            return .run(.gesture(.zoomReset))
        }
        if groups(#"^(?:please\s+)?scroll down[.!]?$"#, text) != nil {
            return .run(.gesture(.scrollDown))
        }
        if groups(#"^(?:please\s+)?scroll up[.!]?$"#, text) != nil {
            return .run(.gesture(.scrollUp))
        }
        if groups(#"^(?:please\s+)?scroll left[.!]?$"#, text) != nil {
            return .run(.gesture(.scrollLeft))
        }
        if groups(#"^(?:please\s+)?scroll right[.!]?$"#, text) != nil {
            return .run(.gesture(.scrollRight))
        }
        if groups(#"^(?:please\s+)?page down[.!]?$"#, text) != nil {
            return .run(.gesture(.pageDown))
        }
        if groups(#"^(?:please\s+)?page up[.!]?$"#, text) != nil {
            return .run(.gesture(.pageUp))
        }
        if groups(#"^(?:please\s+)?(?:scroll|go) to (?:the )?top[.!]?$"#, text) != nil {
            return .run(.gesture(.scrollToTop))
        }
        if groups(#"^(?:please\s+)?(?:scroll|go) to (?:the )?bottom[.!]?$"#, text) != nil {
            return .run(.gesture(.scrollToBottom))
        }
        if groups(#"^(?:please\s+)?copy(?: (?:that|this|it|selection))?[.!]?$"#, text) != nil {
            return .run(.gesture(.copy))
        }
        if groups(#"^(?:please\s+)?paste(?: (?:that|this|it))?[.!]?$"#, text) != nil {
            return .run(.gesture(.paste))
        }
        if groups(#"^(?:please\s+)?cut(?: (?:that|this|it|selection))?[.!]?$"#, text) != nil {
            return .run(.gesture(.cut))
        }
        if groups(#"^(?:please\s+)?undo(?: (?:that|this|it))?[.!]?$"#, text) != nil {
            return .run(.gesture(.undo))
        }
        if groups(#"^(?:please\s+)?redo(?: (?:that|this|it))?[.!]?$"#, text) != nil {
            return .run(.gesture(.redo))
        }
        if groups(#"^(?:please\s+)?select all[.!]?$"#, text) != nil {
            return .run(.gesture(.selectAll))
        }
        if groups(#"^(?:please\s+)?save(?: (?:this|the|my))?(?: (?:file|document|page))?[.!]?$"#, text) != nil {
            return .run(.gesture(.save))
        }
        if groups(#"^(?:please\s+)?(?:open )?quick ?look[.!]?$"#, text) != nil {
            return .run(.gesture(.quickLook))
        }
        if groups(#"^(?:please\s+)?look up(?: this word)?[.!]?$"#, text) != nil {
            return .run(.gesture(.lookUp))
        }
        if groups(#"^(?:please\s+)?(?:take a )?(?:screen ?shot|capture screen)[.!]?$"#, text) != nil {
            return .run(.gesture(.screenshotFull))
        }
        if groups(#"^(?:please\s+)?(?:take a )?(?:selection|partial) screen ?shot[.!]?$"#, text) != nil {
            return .run(.gesture(.screenshotSelection))
        }
        if groups(#"^(?:please\s+)?(?:open )?spotlight[.!]?$"#, text) != nil {
            return .run(.systemControl(operation: .spotlight))
        }
        if groups(#"^(?:please\s+)?lock (?:the |my )?(?:screen|mac|computer)[.!]?$"#, text) != nil {
            return .run(.systemControl(operation: .lockScreen))
        }
        // Instant $0 native built-in Apple app tools
        if groups(#"^(?:please\s+)?(?:show|reveal|open) (?:my |the )?(?:latest|most recent|newest) download[.!]?$"#, text) != nil {
            return .run(.nativeTool(.finderRevealLatestDownload))
        }
        if let calView = groups(#"^(?:please\s+)?switch calendar to (day|week|month|year)(?: view)?[.!]?$"#, text)?.first {
            return .run(.nativeTool(.calendarSwitchView(view: calView.lowercased())))
        }

        // Fast-path universal playback control (works across Firefox, Chrome, Safari, Spotify, Music, etc.)
        if let intent = YouTubeIntent.parse(text) {
            return .run(.youtubePlayback(intent))
        }
        if groups(#"^(?:please\s+)?(?:next|skip) (?:track|song)[.!]?$"#, text) != nil {
            return .run(.mediaControl(operation: .nextTrack))
        }
        if groups(#"^(?:please\s+)?(?:previous|prev|last) (?:track|song)[.!]?$"#, text) != nil {
            return .run(.mediaControl(operation: .previousTrack))
        }

        guard groups(#"^(?:please\s+)?(?:open|launch|focus|switch to|bring up|go to|visit|search|find|show|google)\s+"#, text) != nil else {
            return .fallback
        }
        // Any complex qualifiers, questions, or unresolved revisions fall back cleanly to Planner / Decision Model
        if groups(sensitive, text) != nil || groups(revision, text) != nil || text.hasSuffix("?") {
            return .fallback
        }

        // Direct Finder folder navigation
        if let parts = groups(#"^(?:please\s+)?(?:open|show|go to)\s+(?:my |the )?([\p{L} ]+?)(?: folder)?(?: in Finder)?[.!]?$"#, text),
           let folder = ShortcutCatalog.folders.first(where: { $0.caseInsensitiveCompare(parts[0]) == .orderedSame }) {
            return .run(.openFolder(folder: folder))
        }

        // Direct macOS System Settings panes (unknown settings like "Open Chrome settings" fall back cleanly!)
        if let name = groups(#"^(?:please\s+)?(?:open|show|go to)\s+(?:my |the )?(.+?)\s+(?:system )?settings[.!]?$"#, text)?.first,
           name.lowercased() != "system",
           let pane = ShortcutCatalog.panes.first(where: { $0.matches(name) }) {
            return .run(.openSettingsPane(pane: pane.key))
        }

        if groups(opener + #"(?:the |my )?(?:default )?browser[.!]?$"#, text) != nil {
            guard let url = URL(string: "https://example.com"), let app = handler(url) else { return .fallback }
            return .run(.activate(app))
        }

        var browser: AppTarget?
        if let parts = groups(opener + browserNames + #"\s*,?\s+(?:and\s+)?(?:then\s+)?((?:search|find|go to|visit|open)\s+.+)$"#, text) {
            guard let explicit = resolve(parts[0]) else { return .fallback }
            browser = explicit
            text = parts[1]
        }
        if let parts = groups(#"^(.+?)\s+in\s+(?:(?:my|the)\s+)?"# + browserNames + #"[.!]?$"#, text) {
            guard let requested = resolve(parts[1]), browser == nil || browser == requested else { return .fallback }
            browser = requested
            text = parts[0]
        }

        // Direct site homepage navigation
        if let parts = groups(#"^(?:please\s+)?(?:open|visit|go to)\s+(?:the )?"# + sites + #"( website| site)?[.!]?$"#, text),
           let site = ShortcutCatalog.sites.first(where: { $0.matches(parts[0]) }) {
            // If user said "open <name>" without "website" and an app with that exact name is installed, launch the app
            if browser == nil && parts[1].isEmpty && text.lowercased().contains("open "),
               let installedApp = resolve(parts[0]) ?? resolve(site.title) {
                return .run(.activate(installedApp))
            }
            let raw = ShortcutCatalog.homepage(site)
            guard let url = URL(string: raw), let target = browser ?? handler(url) else { return .fallback }
            return .run(.navigate(url: raw, browser: target, search: false))
        }

        // Direct site / web search
        var siteKey: String?
        var preferredSiteHost: String?
        var query: String?
        if let parts = groups(#"^(?:please\s+)?search\s+"# + sites + #"\s+for\s+(.+)$"#, text) {
            siteKey = ShortcutCatalog.sites.first { $0.matches(parts[0]) }?.key
            query = parts[1]
        } else if let parts = groups(#"^(?:please\s+)?(?:find|search for)\s+(.+?)\s+on\s+"# + sites + #"[.!]?$"#, text) {
            siteKey = ShortcutCatalog.sites.first { $0.matches(parts[1]) }?.key
            query = parts[0]
        } else if let words = groups(#"^(?:please\s+)?(?:google|search the web for|search google for)\s+(.+)$"#, text)?.first {
            siteKey = "google"
            query = words
        } else if let words = groups(#"^(?:please\s+)?search\s+for\s+(.+)$"#, text)?.first {
            if groups(#"\s+on\s+"#, words) != nil && groups(#"^(?:"[^"]+"|“[^”]+”)$"#, words) == nil {
                return .fallback
            }
            // Context-aware search! When user says "search for XYZ" without naming Google:
            // 1. If they are currently on a known searchable website (e.g. Amazon, YouTube, GitHub), search THAT site!
            // 2. If they are on another website/app (e.g. Flipkart, Slack, WhatsApp, Notion), fall back to the
            //    Screen-Aware Planner so it searches INSIDE the website/app currently on screen!
            // 3. Otherwise (Desktop / New Tab / Google / no active context), search Google.
            if browser == nil, let ctx = activeContext {
                if let known = ctx.activeKnownSearchSite {
                    siteKey = known.siteKey
                    preferredSiteHost = known.host
                    browser = ctx.activeBrowser
                    query = words
                } else if ctx.hasNonGoogleInContextSearchTarget {
                    return .fallback
                } else {
                    siteKey = "google"
                    query = words
                }
            } else {
                siteKey = "google"
                query = words
            }
        }
        if let siteKey, var query {
            if groups(#"\s+in\s+(?:the |my )?(?:opera|vivaldi|orion|zen|duckduckgo|.+ browser)[.!]?$"#, query) != nil {
                return .fallback
            }
            var followUpVisualGoal: String?
            if let tail = groups(#"^(.+?)\s*,?\s+and\s+(?:then\s+)?((?:play|click|open) (?:the )?first (?:video|result))[.!]?$"#, query) {
                query = tail[0]
                followUpVisualGoal = "the first non-sponsored search result"
            }
            if let literal = groups(#"^(?:"([^"]+)"|“([^”]+)”)$"#, query) {
                query = literal.first { !$0.isEmpty } ?? ""
            } else if groups(#"["“”]|\b(and|then|except|but|unless|using|via|before|after|in (?:my |the )?(?:google chrome|chrome|firefox|safari|edge|arc|brave|microsoft edge))\b|[,;]\s*(?:open|click|play|send|search)"#, query) != nil {
                return .fallback
            }
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .fallback }
            let rawURL = MacShortcut.buildSiteSearchURL(site: siteKey, query: query, preferredHost: preferredSiteHost)
            guard let url = URL(string: rawURL), let target = browser ?? handler(url) else { return .fallback }
            return .run(.navigate(url: rawURL, browser: target, search: true), followUpVisualGoal: followUpVisualGoal)
        }

        if browser == nil, let app = groups(opener + browserNames + #"[.!]?$"#, text)?.first {
            guard let target = resolve(app) else { return .fallback }
            return .run(.activate(target))
        }

        // Direct domain / URL navigation
        if let parts = groups(#"^(?:please\s+)?(?:open|go to|visit)\s+(\S+)$"#, text) {
            let token = parts[0]
            if token.dropLast().contains(".") || token.contains(":") {
                guard groups(#"^(?:https?://)?(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,63}(?:[/?#][^\s\\]*)?$"#, token) != nil,
                      let url = URL(string: token.contains("://") ? token : "https://" + token),
                      let target = browser ?? handler(url) else { return .fallback }
                return .run(.navigate(url: url.absoluteString, browser: target, search: false))
            }
        }

        // If a browser prefix was matched with extra unmatched instructions (e.g. "Open Chrome and click Login"),
        // fall back cleanly to the Planner so it handles the full multi-step intent!
        if browser != nil { return .fallback }

        // Direct app activation (including aliases like "Whats App", "VS Code")
        if let parts = groups(opener + #"([\p{L}\p{N}][\p{L}\p{N} +_-]*?)( app)?[.!]?$"#, text) {
            let fullName = parts[0] + parts[1]
            let name = ShortcutCatalog.apps.contains { $0.matches(fullName) } ? fullName : parts[0]
            let exact = resolve(name)
            if let alias = ShortcutCatalog.apps.first(where: { $0.matches(name) }) {
                if let app = name.caseInsensitiveCompare(alias.title) == .orderedSame ? exact : resolve(alias.title),
                   app.bundleID == alias.key {
                    return .run(.activate(app))
                }
                return .fallback
            }
            if let exact { return .run(.activate(exact)) }
        }
        return .fallback
    }

    private static func parseOrdinalTabIndex(_ raw: String) -> Int? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1st", "first": return 1
        case "2nd", "second": return 2
        case "3rd", "third": return 3
        case "4th", "fourth": return 4
        case "5th", "fifth": return 5
        case "6th", "sixth": return 6
        case "7th", "seventh": return 7
        case "8th", "eighth": return 8
        case "last", "9th", "ninth": return 9
        default: return nil
        }
    }
}
