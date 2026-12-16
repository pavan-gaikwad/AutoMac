import AppKit
import ApplicationServices
import CoreAudio
import Foundation

public enum TabMediaStatus: String, Codable, Equatable, Sendable {
    case none
    case playing
    case muted
}

public struct BrowserTabInfo: Equatable, Sendable {
    public let browserName: String
    public let browserBundleID: String
    public let windowIndex: Int
    public let tabIndex: Int
    public let title: String
    public let url: String?
    public let isActive: Bool
    public let mediaStatus: TabMediaStatus
    public let onOtherSpace: Bool

    public init(
        browserName: String,
        browserBundleID: String,
        windowIndex: Int = 1,
        tabIndex: Int,
        title: String,
        url: String? = nil,
        isActive: Bool = false,
        mediaStatus: TabMediaStatus = .none,
        onOtherSpace: Bool = false
    ) {
        self.browserName = browserName
        self.browserBundleID = browserBundleID
        self.windowIndex = windowIndex
        self.tabIndex = tabIndex
        self.title = title
        self.url = url
        self.isActive = isActive
        self.mediaStatus = mediaStatus
        self.onOtherSpace = onOtherSpace
    }

    public var plannerLine: String {
        var flags: [String] = []
        if isActive { flags.append("ACTIVE") }
        switch mediaStatus {
        case .playing: flags.append("PLAYING AUDIO")
        case .muted: flags.append("MUTED")
        case .none: break
        }
        if onOtherSpace { flags.append("OTHER SPACE") }
        let flagPart = flags.isEmpty ? "" : " [\(flags.joined(separator: ", "))]"
        let urlPart = url.map { " (\($0))" } ?? ""
        return "Tab \(tabIndex)\(flagPart): \"\(title)\"\(urlPart)"
    }

    public var compactTag: String {
        var markers = ""
        if isActive { markers += "*" }
        if mediaStatus == .playing { markers += "PLAYING" }
        else if mediaStatus == .muted { markers += "MUTED" }
        if onOtherSpace { markers += "@otherSpace" }
        let shortTitle = String(title.prefix(34))
        return "[\(tabIndex)\(markers)]\"\(shortTitle)\""
    }
}

public struct ActiveMediaStatus: Equatable, Sendable {
    /// Names of apps currently outputting audio via CoreAudio (e.g. ["Firefox"], ["Spotify"]).
    public let activeAudioApps: [String]
    /// Bundle IDs of apps currently outputting audio.
    public let activeAudioBundleIDs: [String]

    public var isEmpty: Bool { activeAudioApps.isEmpty }

    public init(activeAudioApps: [String] = [], activeAudioBundleIDs: [String] = []) {
        self.activeAudioApps = activeAudioApps
        self.activeAudioBundleIDs = activeAudioBundleIDs
    }
}

/// Fast, cross-Space collector for live macOS audio output status (CoreAudio, <1ms)
/// and open browser tabs across Firefox, Google Chrome, Safari, Arc, Brave, and Edge:
/// - Active Space / visible monitors: live Accessibility (`AXTabGroup`)
/// - Other full-screen Spaces: AppleScript (Chrome/Safari/Brave/Edge) + cached AX tabs + CGWindowList `.optionAll` titles
public enum BrowserTabAndMediaCollector {
    struct LiveTabHandle {
        let info: BrowserTabInfo
        let pid: pid_t
        let window: AXUIElement?
        let tabElement: AXUIElement?
    }

    private static let supportedBrowsers: [(bundleID: String, name: String)] = [
        ("org.mozilla.firefox", "Firefox"),
        ("com.google.Chrome", "Google Chrome"),
        ("com.apple.Safari", "Safari"),
        ("company.thebrowser.Browser", "Arc"),
        ("com.brave.Browser", "Brave Browser"),
        ("com.microsoft.edgemac", "Microsoft Edge")
    ]

    /// Cached AX tab lists per browser bundle ID so browsers moved to another full-screen Space
    /// (such as Firefox, which lacks AppleScript tab queries) retain visibility of their open tabs.
    @MainActor private static var lastKnownTabsByBundle: [String: [BrowserTabInfo]] = [:]
    /// Short-lived cache for AppleScript cross-Space queries (avoids repeated subprocess calls within 3s).
    @MainActor private static var scriptTabCache: [String: (timestamp: Date, tabs: [BrowserTabInfo])] = [:]
    /// Remembers bundles where macOS Automation permission was denied (-1743) so we never nag or stall.
    @MainActor private static var automationDeniedBundles: Set<String> = []

    // MARK: - Public Collection

    /// Detects apps currently outputting audio via macOS 14.2+ public CoreAudio process list (<1ms, zero permissions).
    @MainActor
    public static func collectActiveMediaStatus() -> ActiveMediaStatus {
        guard #available(macOS 14.2, *) else {
            return ActiveMediaStatus()
        }

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else {
            return ActiveMediaStatus()
        }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objects = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &objects) == noErr else {
            return ActiveMediaStatus()
        }

        var appNames: [String] = []
        var bundleIDs: [String] = []
        let runningApps = NSWorkspace.shared.runningApplications
        let ownPID = ProcessInfo.processInfo.processIdentifier

        for obj in objects {
            var isRunningOutput: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(obj, &runAddr, 0, nil, &runSize, &isRunningOutput) == noErr,
                  isRunningOutput != 0 else {
                continue
            }

            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(obj, &pidAddr, 0, nil, &pidSize, &pid) == noErr,
                  pid != ownPID else {
                continue
            }

            var rawBundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var bundleAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let rawBundleID: String
            if AudioObjectGetPropertyData(obj, &bundleAddr, 0, nil, &bundleSize, &rawBundle) == noErr,
               let cfStr = rawBundle?.takeRetainedValue() {
                rawBundleID = cfStr as String
            } else {
                rawBundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            }

            let resolved = resolveParentApp(pid: pid, bundleID: rawBundleID, runningApps: runningApps)
            guard let resolved else { continue }
            if !appNames.contains(resolved.name) {
                appNames.append(resolved.name)
            }
            if let bid = resolved.bundleID, !bundleIDs.contains(bid) {
                bundleIDs.append(bid)
            }
        }

        return ActiveMediaStatus(activeAudioApps: appNames, activeAudioBundleIDs: bundleIDs)
    }

    /// Collects open tabs across all running browsers — both on the current Space (via `AXTabGroup`)
    /// and on other full-screen Spaces (via AppleScript for Chromium/Safari, cached AX tabs, and `.optionAll` window titles).
    @MainActor
    public static func collectOpenBrowserTabs(
        activeAudioBundleIDs: Set<String> = [],
        offSpaceWindowTitlesByBundle: [String: [String]] = [:],
        maxTabsPerBrowser: Int = 12
    ) -> [BrowserTabInfo] {
        collectLiveTabHandles(
            activeAudioBundleIDs: activeAudioBundleIDs,
            offSpaceWindowTitlesByBundle: offSpaceWindowTitlesByBundle,
            maxTabsPerBrowser: maxTabsPerBrowser
        ).map(\.info)
    }

    /// Switches to a matching open browser tab natively — including tabs sitting in other full-screen macOS Spaces
    /// and browsers whose AX tab strip isn't exposed (using Firefox `⌘L` + `% <query>`, Chrome/Brave/Edge `⌘⇧A`, and `⌘1–⌘9`).
    @MainActor
    public static func switchToMatchingTab(
        browserName: String? = nil,
        query: String? = nil,
        tabIndex: Int? = nil,
        onlyPlaying: Bool = false
    ) async -> (succeeded: Bool, message: String, tab: BrowserTabInfo?) {
        let media = collectActiveMediaStatus()
        let offSpaceTitles = collectOffSpaceBrowserWindowTitles()
        let audioSet = Set(media.activeAudioBundleIDs)
        let handles = collectLiveTabHandles(
            activeAudioBundleIDs: audioSet,
            offSpaceWindowTitlesByBundle: offSpaceTitles,
            maxTabsPerBrowser: 20
        )

        let match = selectBestTab(
            from: handles,
            browserName: browserName,
            query: query,
            tabIndex: tabIndex,
            onlyPlaying: onlyPlaying,
            activeAudioBundleIDs: audioSet
        )

        // Resolve the target browser even when AX/cache didn't list background tabs yet!
        let targetApp: NSRunningApplication? = {
            if let match, let app = NSRunningApplication(processIdentifier: match.pid), !app.isTerminated {
                return app
            }
            return resolveTargetBrowserApp(
                preferredName: browserName,
                onlyPlaying: onlyPlaying,
                activeAudioBundleIDs: audioSet
            )
        }()

        guard let targetApp, let targetBundleID = targetApp.bundleIdentifier else {
            return (false, "No running browser found to switch tabs in.", nil)
        }
        let targetBrowserName = match?.info.browserName
            ?? supportedBrowsers.first(where: { $0.bundleID == targetBundleID })?.name
            ?? targetApp.localizedName
            ?? "Browser"
        let wasOffSpace = match?.info.onOtherSpace ?? (NSWorkspace.shared.frontmostApplication?.processIdentifier != targetApp.processIdentifier)

        // 1. Focus the browser app (slides macOS to its full-screen Space if needed!)
        _ = targetApp.activate(options: [])
        if let window = match?.window {
            _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
        _ = await TargetAppTracker.shared.ensureFocused(pid: targetApp.processIdentifier, timeoutMs: wasOffSpace ? 800 : 450)
        if wasOffSpace {
            // Allow macOS full-screen Space slide animation (~400-450ms) to finish before querying AXTabGroup or posting keys
            try? await Task.sleep(nanoseconds: 450_000_000)
        }

        // 2. Direct AX tab button press if we already have a live handle
        if let match, let tabEl = match.tabElement {
            if AXUIElementPerformAction(tabEl, kAXPressAction as CFString) == .success {
                return (true, "Switched to \"\(match.info.title)\" in \(targetBrowserName).", match.info)
            }
        }

        // 3. Direct AppleScript tab activation for Chromium / Safari when we have window+tab index
        if let match, await activateTabViaAppleScript(match.info) {
            return (true, "Switched to \"\(match.info.title)\" in \(targetBrowserName).", match.info)
        }

        // 4. Now that the browser IS frontmost on the active Space, re-query live AXTabGroup once!
        let refreshed = collectLiveTabHandles(
            activeAudioBundleIDs: audioSet,
            offSpaceWindowTitlesByBundle: [:],
            maxTabsPerBrowser: 24
        )
        if let liveMatch = selectBestTab(
            from: refreshed,
            browserName: targetBrowserName,
            query: query ?? match?.info.title,
            tabIndex: tabIndex ?? match?.info.tabIndex,
            onlyPlaying: onlyPlaying,
            activeAudioBundleIDs: audioSet
        ) {
            if let liveTabEl = liveMatch.tabElement,
               AXUIElementPerformAction(liveTabEl, kAXPressAction as CFString) == .success {
                return (true, "Switched to \"\(liveMatch.info.title)\" in \(targetBrowserName).", liveMatch.info)
            }
            if await activateTabViaAppleScript(liveMatch.info) {
                return (true, "Switched to \"\(liveMatch.info.title)\" in \(targetBrowserName).", liveMatch.info)
            }
        }

        // 5. Direct keyboard shortcut by tab index (`⌘1`..`⌘9`) ONLY when the user explicitly asked for a tab number
        //    (no title query) OR when the index came from a verified live (non-off-Space) tab match.
        //    Never fire a stale off-Space `⌘1` when switching by title query (e.g. "MKBHD - YouTube") — fall through to native tab search!
        let hasTitleQuery = !(query?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let resolvedIndex: Int? = {
            if !hasTitleQuery {
                return tabIndex ?? match?.info.tabIndex
            }
            if let m = match, !m.info.onOtherSpace, m.tabElement != nil {
                return m.info.tabIndex
            }
            return nil
        }()
        if let idx = resolvedIndex, (1...9).contains(idx) {
            if await postKey(String(idx), modifiers: .maskCommand) {
                let titleHint = match.map { " (\"\($0.info.title)\")" } ?? ""
                return (true, "Switched to tab \(idx)\(titleHint) in \(targetBrowserName).", match?.info)
            }
        }

        // 6. Native Browser Tab Search keyboard shortcut! Works 100% of the time across ALL tabs even without AXTabGroup:
        //    - Firefox: ⌘L -> "% <query>" -> ↓ -> Return (Firefox built-in Switch-to-Tab search mode)
        //    - Chrome / Brave / Edge: ⌘⇧A -> "<query>" -> Return (native Tab Search popover)
        //    - Arc: ⌘T -> "<query>" -> Return (Command Bar jumps to matching open tab)
        let searchQuery: String? = {
            if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty { return q }
            if let mTitle = match?.info.title, !mTitle.isEmpty { return mTitle }
            if onlyPlaying { return "youtube" }
            return nil
        }()

        if let searchQuery,
           await switchTabViaNativeBrowserSearch(
               bundleID: targetBundleID,
               browserName: targetBrowserName,
               query: searchQuery
           ) {
            return (true, "Switched to \"\(searchQuery)\" tab in \(targetBrowserName).", match?.info)
        }

        if let match, match.info.isActive {
            return (true, "Focused \"\(match.info.title)\" in \(targetBrowserName).", match.info)
        }

        return (false, "Focused \(targetBrowserName), but couldn't switch to the requested tab.", match?.info)
    }

    @MainActor
    private static func resolveTargetBrowserApp(
        preferredName: String?,
        onlyPlaying: Bool,
        activeAudioBundleIDs: Set<String>
    ) -> NSRunningApplication? {
        if let preferredName, !preferredName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let known = AppTarget.browser(preferredName),
               let app = NSRunningApplication.runningApplications(withBundleIdentifier: known.bundleID).first(where: { !$0.isTerminated }) {
                return app
            }
            if let app = NSWorkspace.shared.runningApplications.first(where: {
                !$0.isTerminated && $0.activationPolicy == .regular
                    && $0.localizedName?.localizedCaseInsensitiveContains(preferredName) == true
            }) {
                return app
            }
        }

        if onlyPlaying {
            for browser in supportedBrowsers where activeAudioBundleIDs.contains(browser.bundleID) {
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).first(where: { !$0.isTerminated }) {
                    return app
                }
            }
        }

        // Prefer frontmost or last-focused browser if it's a supported browser
        if let front = NSWorkspace.shared.frontmostApplication,
           let bid = front.bundleIdentifier,
           supportedBrowsers.contains(where: { $0.bundleID == bid }) {
            return front
        }
        if let lastBundle = TargetAppTracker.shared.lastTargetBundleID,
           supportedBrowsers.contains(where: { $0.bundleID == lastBundle }),
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: lastBundle).first(where: { !$0.isTerminated }) {
            return app
        }

        // Fall back to default browser if running, then any running supported browser
        if let url = URL(string: "https://example.com"),
           let def = AppTarget.handler(for: url),
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: def.bundleID).first(where: { !$0.isTerminated }) {
            return app
        }
        for browser in supportedBrowsers {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).first(where: { !$0.isTerminated }) {
                return app
            }
        }
        return nil
    }

    /// Uses each browser's built-in native keyboard tab-switcher (zero Accessibility DOM dependency!).
    @MainActor
    private static func switchTabViaNativeBrowserSearch(
        bundleID: String,
        browserName: String,
        query: String
    ) async -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let cleanQuery = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(50))
        guard !cleanQuery.isEmpty else { return false }

        switch bundleID {
        case "org.mozilla.firefox":
            // Firefox native Switch-to-Tab mode: ⌘L -> "% <query>" -> ↓ -> Return
            // Strip decorative separators (" - ", " — ") so Firefox AwesomeBar fuzzy-matches cleanly
            let firefoxQuery = cleanQuery
                .replacingOccurrences(of: " - ", with: " ")
                .replacingOccurrences(of: " — ", with: " ")
                .replacingOccurrences(of: " | ", with: " ")
            guard await postKey("l", modifiers: .maskCommand) else { return false }
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard await postUnicodeText("% \(firefoxQuery)") else { return false }
            try? await Task.sleep(nanoseconds: 320_000_000)
            _ = await postKey("down", modifiers: [])
            try? await Task.sleep(nanoseconds: 90_000_000)
            return await postKey("return", modifiers: [])

        case "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac":
            // Chromium native Search Tabs popover: ⌘⇧A -> "<query>" -> Return
            guard await postKey("a", modifiers: [.maskCommand, .maskShift]) else { return false }
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard await postUnicodeText(cleanQuery) else { return false }
            try? await Task.sleep(nanoseconds: 220_000_000)
            return await postKey("return", modifiers: [])

        case "company.thebrowser.Browser":
            // Arc Command Bar: ⌘T -> "<query>" -> Return (jumps directly to matching open tab)
            guard await postKey("t", modifiers: .maskCommand) else { return false }
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard await postUnicodeText(cleanQuery) else { return false }
            try? await Task.sleep(nanoseconds: 220_000_000)
            return await postKey("return", modifiers: [])

        default:
            return false
        }
    }

    @MainActor
    private static func postKey(_ key: String, modifiers: CGEventFlags) async -> Bool {
        guard let keyCode = KeyCodeMapper.keyCode(for: key),
              let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        down.flags = modifiers
        up.flags = modifiers
        down.post(tap: .cghidEventTap)
        try? await Task.sleep(nanoseconds: 25_000_000)
        up.post(tap: .cghidEventTap)
        return true
    }

    @MainActor
    private static func postUnicodeText(_ text: String) async -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return false }
        let utf16All = Array(text.utf16)
        let chunkSize = 16
        var offset = 0
        while offset < utf16All.count {
            let end = min(offset + chunkSize, utf16All.count)
            let chunk = Array(utf16All[offset..<end])
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
            offset = end
            if offset < utf16All.count {
                try? await Task.sleep(nanoseconds: 4_000_000)
            }
        }
        return true
    }

    // MARK: - Pure Parsing, Classification & Selection Helpers (Unit-Testable)

    /// Detects when a click opened a brand-new background tab in the frontmost browser
    /// (e.g. a `target="_blank"` link or browser new-tab preference) while the active tab remained unchanged.
    public static func detectNewlyOpenedBackgroundTab(
        before: ScreenContext,
        after: ScreenContext
    ) -> BrowserTabInfo? {
        guard let browserBundle = after.frontmostAppBundleID,
              before.frontmostAppBundleID == browserBundle,
              let beforeTabs = before.systemSnapshot?.browserTabs,
              let afterTabs = after.systemSnapshot?.browserTabs else {
            return nil
        }

        let beforeForBrowser = beforeTabs.filter { $0.browserBundleID == browserBundle }
        let afterForBrowser = afterTabs.filter { $0.browserBundleID == browserBundle }
        guard afterForBrowser.count > beforeForBrowser.count else { return nil }

        // Only treat as a background tab if the active tab stayed on the same page
        let beforeActive = beforeForBrowser.first(where: \.isActive)?.title ?? before.visibleWindows.first
        let afterActive = afterForBrowser.first(where: \.isActive)?.title ?? after.visibleWindows.first
        guard beforeActive == afterActive else { return nil }

        let beforeTitles = Set(beforeForBrowser.map(\.title))
        if let brandNew = afterForBrowser.reversed().first(where: { !$0.isActive && !beforeTitles.contains($0.title) }) {
            return brandNew
        }
        return afterForBrowser.reversed().first(where: { !$0.isActive })
    }

    public static func parseAppleScriptTabLines(
        _ output: String,
        browserName: String,
        browserBundleID: String,
        activeAudioBundleIDs: Set<String> = [],
        onOtherSpace: Bool = true
    ) -> [BrowserTabInfo] {
        var tabs: [BrowserTabInfo] = []
        let lines = output.components(separatedBy: .newlines)
        for line in lines {
            let parts = line.components(separatedBy: "\t")
            guard parts.count >= 4,
                  let winIdx = Int(parts[0].trimmingCharacters(in: .whitespaces)),
                  let tabIdx = Int(parts[1].trimmingCharacters(in: .whitespaces)) else {
                continue
            }
            let isActive = parts[2].trimmingCharacters(in: .whitespaces).lowercased() == "true"
            let rawTitle = parts[3]
            let urlStr = parts.count >= 5 ? parts[4].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let title = cleanTabTitle(rawTitle)
            guard !title.isEmpty else { continue }

            var media = classifyTabMediaStatus(title: rawTitle, description: nil, help: nil, childButtonLabels: [])
            if media == .none && activeAudioBundleIDs.contains(browserBundleID) && isLikelyMediaTab(title: title, url: urlStr) {
                media = .playing
            }

            tabs.append(BrowserTabInfo(
                browserName: browserName,
                browserBundleID: browserBundleID,
                windowIndex: winIdx,
                tabIndex: tabIdx,
                title: title,
                url: urlStr.hasPrefix("http") ? urlStr : nil,
                isActive: isActive,
                mediaStatus: media,
                onOtherSpace: onOtherSpace
            ))
        }
        return tabs
    }

    public static func classifyTabMediaStatus(
        title: String,
        description: String?,
        help: String?,
        childButtonLabels: [String]
    ) -> TabMediaStatus {
        let combined = ([title, description ?? "", help ?? ""] + childButtonLabels)
            .joined(separator: " ")
            .lowercased()

        if combined.contains("unmute") || combined.contains("audio muted") || combined.contains("tab muted") || combined.contains("— muted") {
            return .muted
        }
        if combined.contains("mute tab")
            || combined.contains("mute this tab")
            || combined.contains("mute site")
            || combined.contains("audio playing")
            || combined.contains("playing audio")
            || combined.contains("— playing")
            || combined.contains("sound playing") {
            return .playing
        }
        return .none
    }

    public static func cleanTabTitle(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixes = [
            " - Audio playing",
            " - Audio muted",
            " — Playing",
            " — Muted",
            " - Google Chrome",
            " — Mozilla Firefox",
            " - Mozilla Firefox",
            " - Brave",
            " - Microsoft Edge"
        ]
        for suffix in suffixes where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(s.prefix(75))
    }

    private static func isLikelyMediaTab(title: String, url: String?) -> Bool {
        let hay = "\(title) \(url ?? "")".lowercased()
        return hay.contains("youtube") || hay.contains("spotify") || hay.contains("netflix")
            || hay.contains("twitch") || hay.contains("vimeo") || hay.contains("soundcloud")
            || hay.contains("music.apple") || hay.contains("primevideo")
    }

    static func selectBestTab(
        from handles: [LiveTabHandle],
        browserName: String?,
        query: String?,
        tabIndex: Int?,
        onlyPlaying: Bool,
        activeAudioBundleIDs: Set<String>
    ) -> LiveTabHandle? {
        var candidates = handles

        if let browserName, !browserName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let targetBundle = AppTarget.browser(browserName)?.bundleID
            let filtered = candidates.filter { handle in
                if let targetBundle {
                    return handle.info.browserBundleID == targetBundle
                }
                return handle.info.browserName.localizedCaseInsensitiveContains(browserName)
            }
            if !filtered.isEmpty {
                candidates = filtered
            }
        }

        if onlyPlaying {
            let explicitPlaying = candidates.filter { $0.info.mediaStatus == .playing }
            if let first = explicitPlaying.first { return first }
            let audioAppTabs = candidates.filter { activeAudioBundleIDs.contains($0.info.browserBundleID) }
            if let mediaTab = audioAppTabs.first(where: { isLikelyMediaTab(title: $0.info.title, url: $0.info.url) }) {
                return mediaTab
            }
            if let activeAudioTab = audioAppTabs.first(where: { $0.info.isActive }) {
                return activeAudioTab
            }
            return audioAppTabs.first
        }

        // Prefer matching by title/URL query BEFORE tabIndex so a stale cached/off-Space tabIndex
        // (e.g. tabIndex 1 from a background window snapshot) never overrides the actual named tab!
        if let query {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty {
                let words = trimmed.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 2 }
                let scored: [(LiveTabHandle, Int)] = candidates.compactMap { handle in
                    let titleLower = handle.info.title.lowercased()
                    let urlLower = (handle.info.url ?? "").lowercased()
                    var score = 0
                    if titleLower.contains(trimmed) { score += 50 }
                    if urlLower.contains(trimmed) { score += 40 }
                    for word in words {
                        if titleLower.contains(word) { score += 15 }
                        if urlLower.contains(word) { score += 10 }
                    }
                    if score > 0 && handle.info.mediaStatus == .playing { score += 5 }
                    if score > 0, let tabIndex, handle.info.tabIndex == tabIndex { score += 3 }
                    return score > 0 ? (handle, score) : nil
                }
                if let best = scored.max(by: { $0.1 < $1.1 })?.0 {
                    return best
                }
            }
        }

        if let tabIndex, tabIndex > 0 {
            if let exact = candidates.first(where: { $0.info.tabIndex == tabIndex }) {
                return exact
            }
        }

        return nil
    }

    // MARK: - Private AX + Cross-Space Collection

    @MainActor
    private static func collectLiveTabHandles(
        activeAudioBundleIDs: Set<String>,
        offSpaceWindowTitlesByBundle: [String: [String]],
        maxTabsPerBrowser: Int
    ) -> [LiveTabHandle] {
        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        var result: [LiveTabHandle] = []

        let orderedBrowsers = supportedBrowsers.sorted { lhs, rhs in
            if lhs.bundleID == frontBundle { return true }
            if rhs.bundleID == frontBundle { return false }
            return false
        }

        let axTrusted = AXIsProcessTrusted()

        for browser in orderedBrowsers {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID)
            guard let app = running.first, !app.isTerminated else {
                lastKnownTabsByBundle.removeValue(forKey: browser.bundleID)
                scriptTabCache.removeValue(forKey: browser.bundleID)
                continue
            }
            let pid = app.processIdentifier
            var browserHandles: [LiveTabHandle] = []

            // 1. Live AXTabGroup inspection (fast, sees all windows on active Space & visible external monitors)
            if axTrusted {
                let appEl = AXUIElementCreateApplication(pid)
                _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                AXUIElementSetMessagingTimeout(appEl, 0.08)

                if let windows = axAttribute(appEl, kAXWindowsAttribute) as? [AXUIElement], !windows.isEmpty {
                    for (winIdx, window) in windows.prefix(3).enumerated() {
                        if browserHandles.count >= maxTabsPerBrowser { break }
                        AXUIElementSetMessagingTimeout(window, 0.08)
                        let windowTitle = (axAttribute(window, kAXTitleAttribute) as? String) ?? ""
                        let windowURL = axURLString(axAttribute(window, kAXDocumentAttribute))

                        let tabElements = findTabElements(in: window, maxNodes: 220, deadline: .now + .milliseconds(75))
                        if tabElements.isEmpty {
                            let cleanTitle = cleanTabTitle(windowTitle)
                            if !cleanTitle.isEmpty {
                                let mediaStatus: TabMediaStatus = activeAudioBundleIDs.contains(browser.bundleID)
                                    && isLikelyMediaTab(title: cleanTitle, url: windowURL) ? .playing : .none
                                let info = BrowserTabInfo(
                                    browserName: browser.name,
                                    browserBundleID: browser.bundleID,
                                    windowIndex: winIdx + 1,
                                    tabIndex: 1,
                                    title: cleanTitle,
                                    url: windowURL,
                                    isActive: true,
                                    mediaStatus: mediaStatus,
                                    onOtherSpace: false
                                )
                                browserHandles.append(LiveTabHandle(info: info, pid: pid, window: window, tabElement: nil))
                            }
                            continue
                        }

                        for (tabIdx, tabEl) in tabElements.prefix(maxTabsPerBrowser - browserHandles.count).enumerated() {
                            AXUIElementSetMessagingTimeout(tabEl, 0.03)
                            let rawTitle = (axAttribute(tabEl, kAXTitleAttribute) as? String) ?? ""
                            let rawDesc = (axAttribute(tabEl, kAXDescriptionAttribute) as? String) ?? ""
                            let rawHelp = (axAttribute(tabEl, kAXHelpAttribute) as? String) ?? ""
                            let titleCandidate = !rawTitle.isEmpty ? rawTitle : (!rawDesc.isEmpty ? rawDesc : rawHelp)
                            let title = cleanTabTitle(titleCandidate)
                            guard !title.isEmpty else { continue }

                            if title.lowercased() == "new tab" && (axAttribute(tabEl, kAXRoleAttribute) as? String) == kAXButtonRole {
                                continue
                            }

                            let valueInt = (axAttribute(tabEl, kAXValueAttribute) as? NSNumber)?.intValue
                            let selectedBool = (axAttribute(tabEl, kAXSelectedAttribute) as? Bool) ?? false
                            let isActive = (valueInt == 1) || selectedBool || (!windowTitle.isEmpty && windowTitle.localizedCaseInsensitiveContains(title))

                            var childLabels: [String] = []
                            if let children = axAttribute(tabEl, kAXChildrenAttribute) as? [AXUIElement] {
                                for child in children.prefix(4) {
                                    AXUIElementSetMessagingTimeout(child, 0.02)
                                    if let d = axAttribute(child, kAXDescriptionAttribute) as? String, !d.isEmpty { childLabels.append(d) }
                                    if let t = axAttribute(child, kAXTitleAttribute) as? String, !t.isEmpty { childLabels.append(t) }
                                    if let h = axAttribute(child, kAXHelpAttribute) as? String, !h.isEmpty { childLabels.append(h) }
                                }
                            }

                            var media = classifyTabMediaStatus(
                                title: rawTitle,
                                description: rawDesc,
                                help: rawHelp,
                                childButtonLabels: childLabels
                            )
                            if media == .none && isActive && activeAudioBundleIDs.contains(browser.bundleID)
                                && isLikelyMediaTab(title: title, url: windowURL) {
                                media = .playing
                            }

                            let info = BrowserTabInfo(
                                browserName: browser.name,
                                browserBundleID: browser.bundleID,
                                windowIndex: winIdx + 1,
                                tabIndex: tabIdx + 1,
                                title: title,
                                url: isActive ? windowURL : nil,
                                isActive: isActive,
                                mediaStatus: media,
                                onOtherSpace: false
                            )
                            browserHandles.append(LiveTabHandle(info: info, pid: pid, window: window, tabElement: tabEl))
                        }
                    }
                }
            }

            if !browserHandles.isEmpty {
                // Remember live AX tabs so if the user moves to another full-screen Space, we still know this browser's tabs!
                lastKnownTabsByBundle[browser.bundleID] = browserHandles.map(\.info)
                result.append(contentsOf: browserHandles)
                continue
            }

            // 2. Cross-Space fallback (browser is full-screen on another Space or minimized, so AX returned 0 windows):
            // 2a. For Chromium / Safari: query all tabs across all Spaces via fast AppleScript (<= 450ms, 3s cache)
            let scriptTabs = fetchCrossSpaceTabsViaAppleScript(
                browserName: browser.name,
                bundleID: browser.bundleID,
                activeAudioBundleIDs: activeAudioBundleIDs,
                maxTabs: maxTabsPerBrowser
            )
            if !scriptTabs.isEmpty {
                lastKnownTabsByBundle[browser.bundleID] = scriptTabs
                for info in scriptTabs {
                    result.append(LiveTabHandle(info: info, pid: pid, window: nil, tabElement: nil))
                }
                continue
            }

            // 2b. For Firefox (or if AppleScript automation isn't granted): use cached tabs enriched with live
            //     .optionAll window titles + live CoreAudio active-audio status!
            let offTitles = offSpaceWindowTitlesByBundle[browser.bundleID] ?? []
            if let cached = lastKnownTabsByBundle[browser.bundleID], !cached.isEmpty {
                let enriched = cached.prefix(maxTabsPerBrowser).map { tab -> BrowserTabInfo in
                    let matchesLiveWindow = offTitles.contains { $0.localizedCaseInsensitiveContains(tab.title) }
                    let media: TabMediaStatus = {
                        if tab.mediaStatus != .none { return tab.mediaStatus }
                        if activeAudioBundleIDs.contains(browser.bundleID)
                            && (matchesLiveWindow || tab.isActive)
                            && isLikelyMediaTab(title: tab.title, url: tab.url) {
                            return .playing
                        }
                        return .none
                    }()
                    return BrowserTabInfo(
                        browserName: tab.browserName,
                        browserBundleID: tab.browserBundleID,
                        windowIndex: tab.windowIndex,
                        tabIndex: tab.tabIndex,
                        title: tab.title,
                        url: tab.url,
                        isActive: matchesLiveWindow || tab.isActive,
                        mediaStatus: media,
                        onOtherSpace: true
                    )
                }
                for info in enriched {
                    result.append(LiveTabHandle(info: info, pid: pid, window: nil, tabElement: nil))
                }
                continue
            }

            // 2c. Final cross-Space fallback: synthesize active tab(s) directly from CGWindowList `.optionAll` titles!
            for (winIdx, rawWinTitle) in offTitles.prefix(3).enumerated() {
                let cleanTitle = cleanTabTitle(rawWinTitle)
                guard !cleanTitle.isEmpty else { continue }
                let media: TabMediaStatus = activeAudioBundleIDs.contains(browser.bundleID)
                    && isLikelyMediaTab(title: cleanTitle, url: nil) ? .playing : .none
                let info = BrowserTabInfo(
                    browserName: browser.name,
                    browserBundleID: browser.bundleID,
                    windowIndex: winIdx + 1,
                    tabIndex: 1,
                    title: cleanTitle,
                    url: nil,
                    isActive: true,
                    mediaStatus: media,
                    onOtherSpace: true
                )
                result.append(LiveTabHandle(info: info, pid: pid, window: nil, tabElement: nil))
            }
        }

        return result
    }

    /// Collects window titles for running browsers located on inactive macOS Spaces via `.optionAll`.
    @MainActor
    private static func collectOffSpaceBrowserWindowTitles() -> [String: [String]] {
        var onScreenIDs: Set<CGWindowID> = []
        if let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for entry in onScreen {
                if let id = entry[kCGWindowNumber as String] as? CGWindowID { onScreenIDs.insert(id) }
            }
        }
        var pidToBundle: [pid_t: String] = [:]
        for browser in supportedBrowsers {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID) where !app.isTerminated {
                pidToBundle[app.processIdentifier] = browser.bundleID
            }
        }
        guard !pidToBundle.isEmpty,
              let all = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }
        var titlesByBundle: [String: [String]] = [:]
        for entry in all {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let bundle = pidToBundle[pid],
                  let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let winID = entry[kCGWindowNumber as String] as? CGWindowID,
                  !onScreenIDs.contains(winID),
                  let raw = (entry[kCGWindowName as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                continue
            }
            var arr = titlesByBundle[bundle] ?? []
            if !arr.contains(raw) && arr.count < 4 {
                arr.append(raw)
                titlesByBundle[bundle] = arr
            }
        }
        return titlesByBundle
    }

    // MARK: - Non-Blocking Cross-Space AppleScript Support (Chromium & Safari)

    @MainActor private static var inFlightScriptRefresh: Set<String> = []

    /// Non-blocking cache read: returns cached cross-Space tabs immediately (0ms on MainActor)
    /// and kicks off an asynchronous background refresh if stale. Never stalls MainActor!
    @MainActor
    private static func fetchCrossSpaceTabsViaAppleScript(
        browserName: String,
        bundleID: String,
        activeAudioBundleIDs: Set<String>,
        maxTabs: Int
    ) -> [BrowserTabInfo] {
        guard !automationDeniedBundles.contains(bundleID) else { return [] }

        let now = Date()
        if let cached = scriptTabCache[bundleID] {
            if now.timeIntervalSince(cached.timestamp) >= 3.0 {
                scheduleBackgroundScriptRefresh(
                    browserName: browserName,
                    bundleID: bundleID,
                    activeAudioBundleIDs: activeAudioBundleIDs
                )
            }
            return Array(cached.tabs.prefix(maxTabs))
        }

        scheduleBackgroundScriptRefresh(
            browserName: browserName,
            bundleID: bundleID,
            activeAudioBundleIDs: activeAudioBundleIDs
        )
        return []
    }

    @MainActor
    private static func scheduleBackgroundScriptRefresh(
        browserName: String,
        bundleID: String,
        activeAudioBundleIDs: Set<String>
    ) {
        guard !inFlightScriptRefresh.contains(bundleID),
              !automationDeniedBundles.contains(bundleID),
              let script = tabListAppleScript(browserName: browserName, bundleID: bundleID) else {
            return
        }
        inFlightScriptRefresh.insert(bundleID)
        Task.detached(priority: .utility) {
            let result = await runAppleScriptAsync(script, timeoutSeconds: 0.45)
            await MainActor.run {
                inFlightScriptRefresh.remove(bundleID)
                if result.automationDenied {
                    automationDeniedBundles.insert(bundleID)
                    return
                }
                if let output = result.output {
                    let parsed = parseAppleScriptTabLines(
                        output,
                        browserName: browserName,
                        browserBundleID: bundleID,
                        activeAudioBundleIDs: activeAudioBundleIDs,
                        onOtherSpace: true
                    )
                    scriptTabCache[bundleID] = (Date(), parsed)
                    if !parsed.isEmpty {
                        lastKnownTabsByBundle[bundleID] = parsed
                    }
                }
            }
        }
    }

    private static func tabListAppleScript(browserName: String, bundleID: String) -> String? {
        switch bundleID {
        case "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac":
            return """
            tell application "\(browserName)"
                set out to ""
                repeat with wIdx from 1 to count of windows
                    set w to window wIdx
                    set actIdx to active tab index of w
                    repeat with tIdx from 1 to count of tabs of w
                        set t to tab tIdx of w
                        set out to out & wIdx & tab & tIdx & tab & (tIdx = actIdx) & tab & (title of t) & tab & (URL of t) & linefeed
                    end repeat
                end repeat
                return out
            end tell
            """
        case "com.apple.Safari":
            return """
            tell application "Safari"
                set out to ""
                repeat with wIdx from 1 to count of windows
                    set w to window wIdx
                    set curTab to current tab of w
                    repeat with tIdx from 1 to count of tabs of w
                        set t to tab tIdx of w
                        set isAct to (t is curTab)
                        set out to out & wIdx & tab & tIdx & tab & isAct & tab & (name of t) & tab & (URL of t) & linefeed
                    end repeat
                end repeat
                return out
            end tell
            """
        default:
            return nil
        }
    }

    @MainActor
    private static func activateTabViaAppleScript(_ tab: BrowserTabInfo) async -> Bool {
        guard !automationDeniedBundles.contains(tab.browserBundleID) else { return false }
        let script: String
        switch tab.browserBundleID {
        case "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac":
            script = """
            tell application "\(tab.browserName)"
                if (count of windows) >= \(tab.windowIndex) then
                    set active tab index of window \(tab.windowIndex) to \(tab.tabIndex)
                    set index of window \(tab.windowIndex) to 1
                    activate
                    return "ok"
                end if
            end tell
            """
        case "com.apple.Safari":
            script = """
            tell application "Safari"
                if (count of windows) >= \(tab.windowIndex) then
                    set current tab of window \(tab.windowIndex) to tab \(tab.tabIndex) of window \(tab.windowIndex)
                    set index of window \(tab.windowIndex) to 1
                    activate
                    return "ok"
                end if
            end tell
            """
        default:
            return false
        }

        let res = await runAppleScriptAsync(script, timeoutSeconds: 0.6)
        if res.automationDenied {
            automationDeniedBundles.insert(tab.browserBundleID)
            return false
        }
        return res.output?.trimmingCharacters(in: .whitespacesAndNewlines) == "ok"
    }

    private static func runAppleScriptAsync(
        _ script: String,
        timeoutSeconds: Double
    ) async -> (output: String?, automationDenied: Bool) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", script]

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let lock = NSLock()
                var resumed = false
                func finish(_ output: String?, denied: Bool) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: (output, denied))
                }

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    if process.isRunning { process.terminate() }
                    finish(nil, denied: false)
                }

                do {
                    try process.run()
                    timer.resume()
                    process.waitUntilExit()
                    timer.cancel()

                    if process.terminationStatus != 0 {
                        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        let errStr = String(data: errData, encoding: .utf8) ?? ""
                        let denied = errStr.contains("-1743") || errStr.localizedCaseInsensitiveContains("not authorized")
                        finish(nil, denied: denied)
                        return
                    }
                    let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    finish(String(data: outData, encoding: .utf8), denied: false)
                } catch {
                    timer.cancel()
                    timer.resume()
                    finish(nil, denied: false)
                }
            }
        }
    }

    // MARK: - Private AX Helpers

    private static func findTabElements(
        in window: AXUIElement,
        maxNodes: Int,
        deadline: ContinuousClock.Instant
    ) -> [AXUIElement] {
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var idx = 0
        while idx < queue.count && idx < maxNodes && ContinuousClock.now < deadline {
            let (node, depth) = queue[idx]
            idx += 1
            AXUIElementSetMessagingTimeout(node, 0.03)
            let role = axAttribute(node, kAXRoleAttribute) as? String ?? ""
            if role == kAXTabGroupRole {
                let tabs = extractTabs(fromTabGroup: node)
                if !tabs.isEmpty {
                    return tabs
                }
            }
            if role == "AXWebArea" { continue }
            if depth < 8, let children = axAttribute(node, kAXChildrenAttribute) as? [AXUIElement] {
                for child in children.prefix(24) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return []
    }

    private static func extractTabs(fromTabGroup group: AXUIElement) -> [AXUIElement] {
        if let tabs = axAttribute(group, kAXTabsAttribute) as? [AXUIElement], !tabs.isEmpty {
            return tabs
        }
        guard let children = axAttribute(group, kAXChildrenAttribute) as? [AXUIElement] else {
            return []
        }
        var found: [AXUIElement] = []
        for child in children.prefix(32) {
            let role = axAttribute(child, kAXRoleAttribute) as? String ?? ""
            if role == kAXRadioButtonRole || role == "AXTab" {
                found.append(child)
            } else if role == kAXGroupRole || role == kAXListRole || role == kAXScrollAreaRole {
                if let sub = axAttribute(child, kAXChildrenAttribute) as? [AXUIElement] {
                    for s in sub.prefix(32) {
                        let sRole = axAttribute(s, kAXRoleAttribute) as? String ?? ""
                        if sRole == kAXRadioButtonRole || sRole == "AXTab" {
                            found.append(s)
                        }
                    }
                }
            }
        }
        return found
    }

    private static func axAttribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func axURLString(_ raw: CFTypeRef?) -> String? {
        if let url = raw as? URL { return url.absoluteString }
        if let str = raw as? String, str.hasPrefix("http") { return str }
        return nil
    }

    @MainActor
    private static func resolveParentApp(
        pid: pid_t,
        bundleID: String,
        runningApps: [NSRunningApplication]
    ) -> (name: String, bundleID: String?)? {
        let lower = bundleID.lowercased()

        let helperMappings: [(prefix: String, parentBundle: String, name: String)] = [
            ("com.google.chrome", "com.google.Chrome", "Google Chrome"),
            ("org.mozilla.firefox", "org.mozilla.firefox", "Firefox"),
            ("com.apple.safari", "com.apple.Safari", "Safari"),
            ("company.thebrowser.browser", "company.thebrowser.Browser", "Arc"),
            ("com.brave.browser", "com.brave.Browser", "Brave Browser"),
            ("com.microsoft.edgemac", "com.microsoft.edgemac", "Microsoft Edge"),
            ("com.spotify.client", "com.spotify.client", "Spotify"),
            ("com.apple.music", "com.apple.Music", "Music")
        ]
        for mapping in helperMappings where lower.hasPrefix(mapping.prefix) {
            return (mapping.name, mapping.parentBundle)
        }
        if lower.contains("webkit.gpu") || lower.contains("webkit.webcontent") {
            if runningApps.contains(where: { $0.bundleIdentifier == "com.apple.Safari" && !$0.isTerminated }) {
                return ("Safari", "com.apple.Safari")
            }
        }

        if let app = NSRunningApplication(processIdentifier: pid),
           app.activationPolicy == .regular,
           let name = app.localizedName, !name.isEmpty {
            return (name, app.bundleIdentifier)
        }
        return nil
    }
}
