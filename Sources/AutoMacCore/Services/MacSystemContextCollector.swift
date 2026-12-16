import AppKit
import CoreGraphics
import Foundation

public struct OpenAppState: Equatable, Sendable {
    public let name: String
    public let bundleIdentifier: String?
    public let isFrontmost: Bool
    public let isHidden: Bool
    public let windowTitles: [String]

    public var summaryLine: String {
        var flags: [String] = []
        if isFrontmost { flags.append("FRONTMOST") }
        if isHidden { flags.append("hidden") }
        if windowTitles.isEmpty {
            flags.append("no visible windows")
        } else {
            let titles = windowTitles.prefix(3).map { "\"\($0)\"" }.joined(separator: ", ")
            flags.append("windows: \(titles)")
        }
        return "\(name) [\(flags.joined(separator: "; "))]"
    }

    public init(
        name: String,
        bundleIdentifier: String? = nil,
        isFrontmost: Bool = false,
        isHidden: Bool = false,
        windowTitles: [String] = []
    ) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.isFrontmost = isFrontmost
        self.isHidden = isHidden
        self.windowTitles = windowTitles
    }
}

public struct MacSystemSnapshot: Equatable, Sendable {
    public let hardwareModel: String
    public let architecture: String
    public let macOSVersion: String
    public let defaultBrowserName: String?
    public let displaySummary: String
    public let currentDateDescription: String
    public let frontmostAppName: String?
    public let frontmostAppBundleID: String?
    public let activeWindowTitle: String?
    public let openApps: [OpenAppState]
    public let installedAppsSample: [String]
    public let browserTabs: [BrowserTabInfo]
    public let mediaStatus: ActiveMediaStatus

    public init(
        hardwareModel: String,
        architecture: String,
        macOSVersion: String,
        defaultBrowserName: String? = nil,
        displaySummary: String = "",
        currentDateDescription: String? = nil,
        frontmostAppName: String? = nil,
        frontmostAppBundleID: String? = nil,
        activeWindowTitle: String? = nil,
        openApps: [OpenAppState] = [],
        installedAppsSample: [String] = [],
        browserTabs: [BrowserTabInfo] = [],
        mediaStatus: ActiveMediaStatus = ActiveMediaStatus()
    ) {
        self.hardwareModel = hardwareModel
        self.architecture = architecture
        self.macOSVersion = macOSVersion
        self.defaultBrowserName = defaultBrowserName
        self.displaySummary = displaySummary
        self.currentDateDescription = currentDateDescription ?? Self.formattedLocalDate()
        self.frontmostAppName = frontmostAppName
        self.frontmostAppBundleID = frontmostAppBundleID
        self.activeWindowTitle = activeWindowTitle
        self.openApps = openApps
        self.installedAppsSample = installedAppsSample
        self.browserTabs = browserTabs
        self.mediaStatus = mediaStatus
    }

    public static func formattedLocalDate(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE, MMMM d, yyyy 'at' h:mm a"
        return formatter.string(from: date)
    }

    /// Detailed summary for the System 2 Planner LLM (GPT Luna).
    public var plannerContextBlock: String {
        var lines: [String] = []
        lines.append("CURRENT DATE & TIME: \(currentDateDescription)")
        lines.append("MACHINE: \(hardwareModel) (\(architecture)) running \(macOSVersion)")
        if !displaySummary.isEmpty {
            lines.append("DISPLAY: \(displaySummary)")
        }
        if let browser = defaultBrowserName {
            lines.append("DEFAULT BROWSER: \(browser)")
        }
        if let front = frontmostAppName {
            let winPart = activeWindowTitle.map { " — active window: \"\($0)\"" } ?? ""
            lines.append("CURRENTLY FOCUSED APP: \(front)\(winPart)")
        } else {
            lines.append("CURRENTLY FOCUSED APP: Unknown")
        }

        if openApps.isEmpty {
            lines.append("OPEN APPLICATIONS: None detected")
        } else {
            lines.append("OPEN APPLICATIONS & WINDOW STATE (\(openApps.count)):")
            for app in openApps.prefix(18) {
                lines.append("  - \(app.summaryLine)")
            }
        }

        if mediaStatus.isEmpty {
            let playingTabs = browserTabs.filter { $0.mediaStatus == .playing }
            if !playingTabs.isEmpty {
                let labels = playingTabs.map { "\($0.browserName) Tab \($0.tabIndex) (\"\($0.title)\")" }.joined(separator: ", ")
                lines.append("MEDIA & AUDIO STATUS: Playing in \(labels)")
            } else {
                lines.append("MEDIA & AUDIO STATUS: No active audio playing")
            }
        } else {
            lines.append("MEDIA & AUDIO STATUS: Actively outputting audio -> \(mediaStatus.activeAudioApps.joined(separator: ", "))")
        }

        if !browserTabs.isEmpty {
            lines.append("OPEN BROWSER TABS (\(browserTabs.count)):")
            var groupedKeys: [String] = []
            var groupedTabs: [String: [BrowserTabInfo]] = [:]
            for tab in browserTabs.prefix(24) {
                let key = "\(tab.browserName) [Window \(tab.windowIndex)]"
                if groupedTabs[key] == nil { groupedKeys.append(key) }
                groupedTabs[key, default: []].append(tab)
            }
            for key in groupedKeys {
                lines.append("  - \(key):")
                for tab in groupedTabs[key] ?? [] {
                    let marker = tab.isActive ? "*" : " "
                    lines.append("    \(marker) \(tab.plannerLine)")
                }
            }
        }

        if !installedAppsSample.isEmpty {
            lines.append("INSTALLED APPS AVAILABLE: \(installedAppsSample.prefix(35).joined(separator: ", "))")
        }

        return lines.joined(separator: "\n")
    }

    /// Compact high-signal summary for System 1 Decision Models (stays well within Clef's 2K token budget).
    public var decisionModelContextBlock: String {
        var lines: [String] = []
        let browserPart = defaultBrowserName.map { " | default browser: \($0)" } ?? ""
        lines.append("DATE: \(currentDateDescription) | SYSTEM: \(hardwareModel) (\(architecture)), \(macOSVersion)\(browserPart)")
        if !displaySummary.isEmpty {
            lines.append("DISPLAY: \(displaySummary)")
        }
        if let front = frontmostAppName {
            let bundle = frontmostAppBundleID.map { " (\($0))" } ?? ""
            let win = activeWindowTitle.map { " | active window: \"\($0)\"" } ?? ""
            lines.append("FOCUSED APP: \(front)\(bundle)\(win)")
        }
        if !openApps.isEmpty {
            let openSummary = openApps.prefix(18).map { app -> String in
                if app.isFrontmost {
                    let title = app.windowTitles.first.map { ":\"\(String($0.prefix(36)))\"" } ?? ""
                    return "\(app.name)[ACTIVE\(title)]"
                }
                if app.isHidden {
                    return "\(app.name)[hidden]"
                }
                let winCount = app.windowTitles.count
                return winCount > 0 ? "\(app.name)[\(winCount)w]" : app.name
            }.joined(separator: ", ")
            lines.append("OPEN APPS: \(openSummary)")
        }
        if !mediaStatus.isEmpty {
            lines.append("AUDIO PLAYING RIGHT NOW: \(mediaStatus.activeAudioApps.joined(separator: ", "))")
        }
        if !browserTabs.isEmpty {
            var browserOrder: [String] = []
            var byBrowser: [String: [BrowserTabInfo]] = [:]
            for tab in browserTabs.prefix(16) {
                if byBrowser[tab.browserName] == nil { browserOrder.append(tab.browserName) }
                byBrowser[tab.browserName, default: []].append(tab)
            }
            let tabSummary = browserOrder.map { name -> String in
                let tabs = (byBrowser[name] ?? []).prefix(8).map(\.compactTag).joined(separator: ", ")
                return "\(name): \(tabs)"
            }.joined(separator: " | ")
            lines.append("OPEN BROWSER TABS (*=active, PLAYING=audio): \(tabSummary)")
        }
        return lines.joined(separator: "\n")
    }
}

public enum MacSystemContextCollector {
    private static let hardwareModel = readSysctlString("hw.model") ?? "Mac"

    @MainActor
    public static func collect(excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier) -> MacSystemSnapshot {
        let finish = CommandTiming.current?.begin(.snapshot)
        defer { finish?() }
        let hardware = hardwareModel
        #if arch(arm64)
        let arch = "Apple Silicon arm64"
        #elseif arch(x86_64)
        let arch = "Intel x86_64"
        #else
        let arch = "macOS"
        #endif

        let osVersion = "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        let defaultBrowser = resolveDefaultBrowserName()
        let displaySummary = collectDisplaySummary()

        // Collect on-screen window IDs first so we can distinguish active-Space vs other-Space windows
        var onScreenWindowIDs: Set<CGWindowID> = []
        if let onScreenList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for entry in onScreenList {
                if let winID = entry[kCGWindowNumber as String] as? CGWindowID {
                    onScreenWindowIDs.insert(winID)
                }
            }
        }

        // Group normal windows (layer == 0) across ALL Spaces (including full-screen apps on other Spaces!)
        var windowsByPID: [pid_t: [String]] = [:]
        var offSpaceTitlesByPID: [pid_t: [String]] = [:]
        var topWindowTitleByPID: [pid_t: String] = [:]
        if let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for entry in list {
                guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                      pid != excludingPID,
                      let layer = entry[kCGWindowLayer as String] as? Int,
                      layer == 0,
                      let winID = entry[kCGWindowNumber as String] as? CGWindowID else {
                    continue
                }
                let isOnScreen = onScreenWindowIDs.contains(winID)
                // Filter out tiny invisible helper/backing windows on other Spaces
                if let boundsDict = entry[kCGWindowBounds as String] as? [String: Any],
                   let w = boundsDict["Width"] as? Double,
                   let h = boundsDict["Height"] as? Double,
                   w < 80 || h < 80 {
                    continue
                }
                let rawTitle = (entry[kCGWindowName as String] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !isOnScreen && rawTitle.isEmpty {
                    continue
                }
                let baseTitle = rawTitle.isEmpty ? "(untitled window)" : String(rawTitle.prefix(80))
                let labeledTitle = isOnScreen ? baseTitle : "\(baseTitle) [other space]"

                if isOnScreen && topWindowTitleByPID[pid] == nil && !rawTitle.isEmpty {
                    topWindowTitleByPID[pid] = baseTitle
                }
                if !isOnScreen && !rawTitle.isEmpty {
                    var offArr = offSpaceTitlesByPID[pid] ?? []
                    if !offArr.contains(baseTitle) && offArr.count < 4 {
                        offArr.append(baseTitle)
                        offSpaceTitlesByPID[pid] = offArr
                    }
                }
                var arr = windowsByPID[pid] ?? []
                if !arr.contains(labeledTitle) && arr.count < 4 {
                    arr.append(labeledTitle)
                    windowsByPID[pid] = arr
                }
            }
        }

        // Resolve the real focused target app (never AutoMac itself!)
        let targetPID = TargetAppTracker.shared.resolveTargetPID()

        let regularApps = NSWorkspace.shared.runningApplications.filter { app in
            app.processIdentifier != excludingPID
                && !app.isTerminated
                && app.activationPolicy == .regular
        }

        var openApps: [OpenAppState] = regularApps.compactMap { app in
            guard let name = Self.canonicalAppName(for: app), !name.isEmpty else { return nil }
            let pid = app.processIdentifier
            let isFront = (pid == targetPID)
            let titles = windowsByPID[pid] ?? []
            return OpenAppState(
                name: name,
                bundleIdentifier: app.bundleIdentifier,
                isFrontmost: isFront,
                isHidden: app.isHidden,
                windowTitles: titles
            )
        }

        // Sort: frontmost first, then apps with visible windows, then alphabetical
        openApps.sort { lhs, rhs in
            if lhs.isFrontmost != rhs.isFrontmost { return lhs.isFrontmost }
            if lhs.windowTitles.isEmpty != rhs.windowTitles.isEmpty { return !lhs.windowTitles.isEmpty }
            if lhs.isHidden != rhs.isHidden { return !lhs.isHidden }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let frontApp = openApps.first(where: { $0.isFrontmost })
        let activeTitle = targetPID.flatMap { topWindowTitleByPID[$0] } ?? frontApp?.windowTitles.first
        let mediaStatus = BrowserTabAndMediaCollector.collectActiveMediaStatus()

        var offSpaceTitlesByBundle: [String: [String]] = [:]
        for app in regularApps {
            if let bid = app.bundleIdentifier, let titles = offSpaceTitlesByPID[app.processIdentifier], !titles.isEmpty {
                offSpaceTitlesByBundle[bid] = titles
            }
        }

        let browserTabs = BrowserTabAndMediaCollector.collectOpenBrowserTabs(
            activeAudioBundleIDs: Set(mediaStatus.activeAudioBundleIDs),
            offSpaceWindowTitlesByBundle: offSpaceTitlesByBundle
        )

        return MacSystemSnapshot(
            hardwareModel: hardware,
            architecture: arch,
            macOSVersion: osVersion,
            defaultBrowserName: defaultBrowser,
            displaySummary: displaySummary,
            frontmostAppName: frontApp?.name ?? TargetAppTracker.shared.lastTargetAppName,
            frontmostAppBundleID: frontApp?.bundleIdentifier ?? TargetAppTracker.shared.lastTargetBundleID,
            activeWindowTitle: activeTitle,
            openApps: openApps,
            installedAppsSample: collectInstalledAppsSample(),
            browserTabs: browserTabs,
            mediaStatus: mediaStatus
        )
    }

    /// Resolves a clean, user-facing macOS app name.
    /// Prefers the `.app` bundle filename (so Electron builds like `/Applications/Cursor.app` whose
    /// `localizedName` is `"Grok Build"`, or apps with invisible Unicode marks like `"\u{200E}WhatsApp"`,
    /// always report `"Cursor"` and `"WhatsApp"`).
    public static func canonicalAppName(bundleURL: URL?, localizedName: String?) -> String? {
        if let bundleName = bundleURL?.deletingPathExtension().lastPathComponent {
            let cleaned = stripInvisibleMarks(bundleName)
            if !cleaned.isEmpty {
                return cleaned
            }
        }
        if let localizedName {
            let cleaned = stripInvisibleMarks(localizedName)
            if !cleaned.isEmpty {
                return cleaned
            }
        }
        return nil
    }

    @MainActor
    public static func canonicalAppName(for app: NSRunningApplication) -> String? {
        canonicalAppName(bundleURL: app.bundleURL, localizedName: app.localizedName)
    }

    public static func stripInvisibleMarks(_ raw: String) -> String {
        let invisibleScalars: Set<Unicode.Scalar> = [
            "\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}", "\u{FEFF}"
        ]
        let filtered = String(raw.unicodeScalars.filter { !invisibleScalars.contains($0) })
        return filtered.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func readSysctlString(_ name: String) -> String? {
        var size: size_t = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(bytes: bytes, encoding: .utf8)
    }

    private static func resolveDefaultBrowserName() -> String? {
        guard let testURL = URL(string: "https://example.com"),
              let appURL = NSWorkspace.shared.urlForApplication(toOpen: testURL) else {
            return nil
        }
        return appURL.deletingPathExtension().lastPathComponent
    }

    @MainActor
    private static func collectDisplaySummary() -> String {
        let screens = NSScreen.screens
        guard let main = NSScreen.main ?? screens.first else { return "" }
        let w = Int(main.frame.width)
        let h = Int(main.frame.height)
        let scale = Int(main.backingScaleFactor.rounded())
        let multi = screens.count > 1 ? " (\(screens.count) displays)" : ""
        return "\(w)x\(h) pts @ \(scale)x\(multi)"
    }

    static let applicationDirectories = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                                         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
    @MainActor private static var installedCache: (dates: [Date?], names: [String])?
    @MainActor static func collectInstalledAppsSample(refresh: Bool = false) -> [String] {
        let fm = FileManager.default
        let dirs = applicationDirectories
        let dates = dirs.map { (try? fm.attributesOfItem(atPath: $0)[.modificationDate]) as? Date }
        if !refresh, let cached = installedCache, cached.dates == dates {
            CommandTiming.current?.cached()
            return cached.names
        }
        var names: [String] = []
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let name = String(item.dropLast(4))
                if name != "AutoMac" && !names.contains(name) {
                    names.append(name)
                }
            }
        }
        names.sort()
        installedCache = (dates, names)
        return names
    }
}
