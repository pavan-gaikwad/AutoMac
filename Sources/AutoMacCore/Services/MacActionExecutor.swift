import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

public protocol ActionExecuting: Sendable {
    func execute(_ action: MacAction, displayBounds: CGRect) async -> ActionExecutionResult
}

public struct MacActionExecutor: ActionExecuting {
    public init() {}
    private var cancelled: ActionExecutionResult {
        ActionExecutionResult(succeeded: false, message: "Action cancelled.")
    }

    public func execute(_ action: MacAction, displayBounds: CGRect) async -> ActionExecutionResult {
        guard !Task.isCancelled else { return cancelled }
        switch action {
        case let .shortcut(shortcut):
            return await performShortcut(shortcut, displayBounds: displayBounds)

        case let .click(x, y, button, clickCount, modifiers):
            return await performClick(
                x: x,
                y: y,
                button: button,
                clickCount: clickCount,
                modifiers: modifiers,
                displayBounds: displayBounds
            )

        case let .clickAndType(x, y, text, pressReturn, replaceExisting):
            let point = NormalizedPoint(x: x, y: y).toScreenPoint(in: displayBounds)
            let intended = await TargetAppTracker.shared.ownerPID(at: point)
            let clickRes = await performClick(x: x, y: y, button: .left, clickCount: 1, displayBounds: displayBounds)
            guard clickRes.succeeded else { return clickRes }
            try? await Task.sleep(nanoseconds: replaceExisting ? 95_000_000 : 70_000_000)
            guard !Task.isCancelled else { return cancelled }
            if replaceExisting {
                let selectAllRes = await performKeyPress(key: "a", modifiers: [.command], intended: intended)
                guard selectAllRes.succeeded else { return selectAllRes }
                try? await Task.sleep(nanoseconds: 30_000_000)
                guard !Task.isCancelled else { return cancelled }
                let clearRes = await performKeyPress(key: "delete", modifiers: [], intended: intended)
                guard clearRes.succeeded else { return clearRes }
                try? await Task.sleep(nanoseconds: 25_000_000)
                guard !Task.isCancelled else { return cancelled }
            }
            let typeRes = await performTypeText(text, intended: intended)
            guard typeRes.succeeded else { return typeRes }
            if pressReturn {
                try? await Task.sleep(nanoseconds: 35_000_000)
                guard !Task.isCancelled else { return cancelled }
                let retRes = await performKeyPress(key: "return", modifiers: [], intended: intended)
                guard retRes.succeeded else { return retRes }
            }
            let verb = replaceExisting ? "replaced with" : "typed"
            return ActionExecutionResult(
                succeeded: true,
                message: "Clicked (\(Int(x)), \(Int(y))) and \(verb) \"\(text)\"\(pressReturn ? " + Return" : "")."
            )

        case let .move(x, y):
            return performMove(x: x, y: y, displayBounds: displayBounds)

        case let .drag(fromX, fromY, toX, toY):
            return await performDrag(fromX: fromX, fromY: fromY, toX: toX, toY: toY, displayBounds: displayBounds)

        case let .scroll(x, y, deltaX, deltaY):
            return await performScroll(x: x, y: y, deltaX: deltaX, deltaY: deltaY, displayBounds: displayBounds)

        case let .typeText(text, replaceExisting):
            if replaceExisting {
                let selectAllRes = await performKeyPress(key: "a", modifiers: [.command])
                guard selectAllRes.succeeded else { return selectAllRes }
                try? await Task.sleep(nanoseconds: 30_000_000)
                guard !Task.isCancelled else { return cancelled }
                let clearRes = await performKeyPress(key: "delete", modifiers: [])
                guard clearRes.succeeded else { return clearRes }
                try? await Task.sleep(nanoseconds: 25_000_000)
                guard !Task.isCancelled else { return cancelled }
            }
            return await performTypeText(text)

        case let .keyPress(key, modifiers):
            return await performKeyPress(key: key, modifiers: modifiers)

        case let .openApp(name):
            return await performOpenApp(name: name)

        case let .openURL(urlString):
            return await performOpenURL(urlString)

        case let .runAppleScript(script):
            return await runProcess(
                executable: "/usr/bin/osascript",
                arguments: ["-e", script],
                timeoutSeconds: 20,
                label: "AppleScript"
            )

        case let .wait(seconds):
            let clamped = min(max(seconds, 0.1), 15.0)
            try? await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
            return ActionExecutionResult(succeeded: true, message: String(format: "Waited %.1fs", clamped))

        case let .done(summary):
            return ActionExecutionResult(succeeded: true, message: summary)

        case let .fail(reason):
            return ActionExecutionResult(succeeded: false, message: reason)
        }
    }

    // MARK: - High-Level Mac Shortcut Vocabulary Execution

    private func performShortcut(_ shortcut: MacShortcut, displayBounds: CGRect) async -> ActionExecutionResult {
        switch shortcut {
        case .activate(let app):
            return await openExact(app, url: nil)
        case .navigate(let raw, let browser, _):
            guard let url = URL(string: raw), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil else { return ActionExecutionResult(succeeded: false, message: "Invalid website.") }
            return await openExact(browser, url: url)
        case .openApp(let name):
            return await performOpenApp(name: name)

        case .quitApp(let name):
            return await performQuitApp(name: name)

        case .finderFindApp(let query):
            return await performFinderFindApp(query: query)

        case .openURL(let url):
            return await performOpenURL(url)

        case .webSearch(let query):
            let encoded = MacShortcut.encodeQuery(query)
            return await performOpenURL("https://www.google.com/search?q=\(encoded)")

        case let .siteSearch(site, query):
            let url = MacShortcut.buildSiteSearchURL(site: site, query: query)
            return await performOpenURL(url)

        case .browserTab(let op):
            // Ensure the right open browser (frontmost browser -> browser playing/just-paused audio -> default browser -> browser with windows)
            // is frontmost AND give full-screen Space transitions time to settle BEFORE posting tab shortcuts!
            let browserName = await resolveBestRunningBrowserName()
            if let browserName {
                let wasAlreadyFront = await MainActor.run {
                    guard let front = NSWorkspace.shared.frontmostApplication else { return false }
                    let canonical = MacSystemContextCollector.canonicalAppName(for: front) ?? ""
                    return canonical.caseInsensitiveCompare(browserName) == .orderedSame
                }
                _ = await TargetAppTracker.shared.ensureTargetAppFocused(preferredAppName: browserName)
                if !wasAlreadyFront {
                    // Brief settle when switching across Spaces before posting tab shortcuts
                    try? await Task.sleep(nanoseconds: 220_000_000)
                }
            }
            switch op {
            case .new: return await performKeyPress(key: "t", modifiers: [.command])
            case .close: return await performKeyPress(key: "w", modifiers: [.command])
            case .reopen: return await performKeyPress(key: "t", modifiers: [.command, .shift])
            case .next: return await performKeyPress(key: "tab", modifiers: [.control])
            case .previous: return await performKeyPress(key: "tab", modifiers: [.control, .shift])
            case .reload: return await performKeyPress(key: "r", modifiers: [.command])
            case .back: return await performKeyPress(key: "[", modifiers: [.command])
            case .forward: return await performKeyPress(key: "]", modifiers: [.command])
            case .focusAddressBar: return await performKeyPress(key: "l", modifiers: [.command])
            case .find: return await performKeyPress(key: "f", modifiers: [.command])
            case .incognito: return await performKeyPress(key: "n", modifiers: [.command, .shift])
            }

        case let .switchTab(browser, query, tabIndex, onlyPlaying):
            let res = await BrowserTabAndMediaCollector.switchToMatchingTab(
                browserName: browser,
                query: query,
                tabIndex: tabIndex,
                onlyPlaying: onlyPlaying
            )
            return ActionExecutionResult(succeeded: res.succeeded, message: res.message)

        case .windowControl(let op):
            switch op {
            case .minimize: return await performKeyPress(key: "m", modifiers: [.command])
            case .closeWindow: return await performKeyPress(key: "w", modifiers: [.command])
            case .newWindow: return await performKeyPress(key: "n", modifiers: [.command])
            case .hideApp: return await performKeyPress(key: "h", modifiers: [.command])
            case .quitApp: return await performKeyPress(key: "q", modifiers: [.command])
            case .fullscreen: return await performKeyPress(key: "f", modifiers: [.control, .command])
            case .tileLeft:
                return await resizeFrontWindow(mode: .leftHalf, displayBounds: displayBounds)
            case .tileRight:
                return await resizeFrontWindow(mode: .rightHalf, displayBounds: displayBounds)
            case .maximize:
                return await resizeFrontWindow(mode: .maximize, displayBounds: displayBounds)
            }

        case let .systemControl(op, value):
            switch op {
            case .volumeUp:
                return await runAppleScript("set volume output volume ((output volume of (get volume settings)) + 15)")
            case .volumeDown:
                return await runAppleScript("set volume output volume ((output volume of (get volume settings)) - 15)")
            case .volumeSet:
                let clamped = min(max(value ?? 50, 0), 100)
                let result = await runAppleScript("""
                if (output volume of (get volume settings)) is not \(clamped) then set volume output volume \(clamped)
                if (output volume of (get volume settings)) is not \(clamped) then error "Could not confirm the volume."
                """)
                return .init(succeeded: result.succeeded, message: result.succeeded ? "Set volume to \(clamped)%." : result.message)
            case .muteToggle:
                return await runAppleScript("set volume output muted (not (output muted of (get volume settings)))")
            case .darkModeOn:
                return await runAppleScript("tell application \"System Events\" to tell appearance preferences to set dark mode to true")
            case .darkModeOff:
                return await runAppleScript("tell application \"System Events\" to tell appearance preferences to set dark mode to false")
            case .darkModeToggle:
                return await runAppleScript("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode")
            case .spotlight:
                return await performKeyPress(key: "space", modifiers: [.command])
            case .lockScreen:
                return await performKeyPress(key: "q", modifiers: [.control, .command])
            }

        case .youtubePlayback(let intent):
            return await YouTubePlayback().perform(intent)
        case .mediaControl(let op):
            let app = await resolveRunningMediaApp()
            let cmd: String = switch op {
            case .playPause: "playpause"
            case .nextTrack: "next track"
            case .previousTrack: "previous track"
            }
            return await runAppleScript("tell application \"\(app)\" to \(cmd)")

        case .openSettingsPane(let pane):
            guard let entry = ShortcutCatalog.panes.first(where: { $0.key == pane.lowercased() || $0.matches(pane) }),
                  let url = URL(string: MacShortcut.settingsPaneURL(for: entry.key)) else {
                return .init(succeeded: false, message: "Unknown Settings pane.")
            }
            return await openLocation(url, shortcut: .openSettingsPane(pane: entry.key))

        case .openFolder(let folder):
            if let name = ShortcutCatalog.folders.first(where: { $0.caseInsensitiveCompare(folder) == .orderedSame }),
               let directory = ShortcutCatalog.directory(name) {
                guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    return .init(succeeded: false, message: "The requested folder is unavailable.")
                }
                return await openLocation(directory, shortcut: .openFolder(folder: name))
            }
            let path = resolveFolderPath(folder)
            return await runProcess(
                executable: "/usr/bin/open",
                arguments: [path],
                timeoutSeconds: 8,
                label: "Open folder \(folder)"
            )

        case .gesture(let op):
            return await performGesture(op, displayBounds: displayBounds)

        case let .menuBarAction(path, appName):
            return await MenuBarService.performMenuAction(path: path, preferredAppName: appName)

        case .nativeTool(let tool):
            return await NativeMacToolExecutor.execute(tool)
        }
    }

    private func performGesture(_ op: MacShortcut.MacGestureOp, displayBounds: CGRect) async -> ActionExecutionResult {
        switch op {
        case .missionControl:
            let appURL = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
            if FileManager.default.fileExists(atPath: appURL.path) {
                let opened = await MainActor.run { () -> Bool in
                    guard !Task.isCancelled else { return false }
                    CommandTiming.current?.mark(.dispatch)
                    return NSWorkspace.shared.open(appURL)
                }
                if opened {
                    return ActionExecutionResult(succeeded: true, message: "Opened Mission Control.")
                }
            }
            return await performKeyPress(key: "up", modifiers: [.control])

        case .appExpose:
            return await performKeyPress(key: "down", modifiers: [.control])

        case .showDesktop:
            return await performKeyPress(key: "f11", modifiers: [])

        case .spaceLeft:
            return await performKeyPress(key: "left", modifiers: [.control])

        case .spaceRight:
            return await performKeyPress(key: "right", modifiers: [.control])

        case .switchApp:
            return await performKeyPress(key: "tab", modifiers: [.command])

        case .cycleWindow:
            return await performKeyPress(key: "`", modifiers: [.command])

        case .zoomIn:
            return await performKeyPress(key: "=", modifiers: [.command])

        case .zoomOut:
            return await performKeyPress(key: "-", modifiers: [.command])

        case .zoomReset:
            return await performKeyPress(key: "0", modifiers: [.command])

        case .scrollDown:
            return await performScroll(x: 500, y: 500, deltaX: 0, deltaY: -8, displayBounds: displayBounds)

        case .scrollUp:
            return await performScroll(x: 500, y: 500, deltaX: 0, deltaY: 8, displayBounds: displayBounds)

        case .scrollLeft:
            return await performScroll(x: 500, y: 500, deltaX: 8, deltaY: 0, displayBounds: displayBounds)

        case .scrollRight:
            return await performScroll(x: 500, y: 500, deltaX: -8, deltaY: 0, displayBounds: displayBounds)

        case .pageDown:
            return await performKeyPress(key: "pagedown", modifiers: [])

        case .pageUp:
            return await performKeyPress(key: "pageup", modifiers: [])

        case .scrollToTop:
            return await performKeyPress(key: "up", modifiers: [.command])

        case .scrollToBottom:
            return await performKeyPress(key: "down", modifiers: [.command])

        case .copy:
            return await performKeyPress(key: "c", modifiers: [.command])

        case .paste:
            return await performKeyPress(key: "v", modifiers: [.command])

        case .cut:
            return await performKeyPress(key: "x", modifiers: [.command])

        case .undo:
            return await performKeyPress(key: "z", modifiers: [.command])

        case .redo:
            return await performKeyPress(key: "z", modifiers: [.command, .shift])

        case .selectAll:
            return await performKeyPress(key: "a", modifiers: [.command])

        case .save:
            return await performKeyPress(key: "s", modifiers: [.command])

        case .quickLook:
            return await performKeyPress(key: "space", modifiers: [])

        case .lookUp:
            return await performKeyPress(key: "d", modifiers: [.control, .command])

        case .screenshotFull:
            return await performKeyPress(key: "3", modifiers: [.command, .shift])

        case .screenshotSelection:
            return await performKeyPress(key: "4", modifiers: [.command, .shift])

        case .exitFullScreen:
            return await performKeyPress(key: "escape", modifiers: [])
        }
    }

    // @impl LOW_LATENCY.folder LOW_LATENCY.pane
    @MainActor private func openLocation(_ url: URL, shortcut: MacShortcut) -> ActionExecutionResult {
        guard !Task.isCancelled else { return cancelled }
        if DestinationEvidence.Observer().read(shortcut) == .ready {
            CommandTiming.current?.mark(.satisfied)
            return .init(succeeded: true, message: "Already open.")
        }
        guard !Task.isCancelled else { return cancelled }
        CommandTiming.current?.mark(.dispatch)
        let opened = NSWorkspace.shared.open(url)
        return .init(succeeded: opened, message: opened ? "Open request accepted." : "Could not open the requested destination.")
    }

    private func runAppleScript(_ script: String) async -> ActionExecutionResult {
        await runProcess(
            executable: "/usr/bin/osascript",
            arguments: ["-e", script],
            timeoutSeconds: 15,
            label: "AppleScript"
        )
    }

    private func escapeAppleScriptString(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "<br>")
    }

    private func resolveFolderPath(_ folder: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        switch folder.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "home", "~": return home
        case "desktop": return "\(home)/Desktop"
        case "downloads": return "\(home)/Downloads"
        case "documents": return "\(home)/Documents"
        case "applications", "apps": return "/Applications"
        default:
            if folder.hasPrefix("~/") {
                return home + String(folder.dropFirst(1))
            }
            return folder
        }
    }

    @MainActor
    private func resolveBestRunningBrowserName() -> String? {
        let knownBrowsers = ["Safari", "Google Chrome", "Firefox", "Arc", "Brave Browser", "Microsoft Edge", "Dia", "Orion"]
        let runningRegular = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && $0.activationPolicy == .regular }

        // Build map of canonical browser name -> whether it has at least one real window across any Space
        let windowList = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var pidsWithWindows: Set<pid_t> = []
        for entry in windowList {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let w = bounds["Width"] as? Double, let h = bounds["Height"] as? Double,
                  w >= 80, h >= 80 else { continue }
            pidsWithWindows.insert(pid)
        }

        let runningBrowsers: [(name: String, bundleID: String?, hasWindow: Bool)] = runningRegular.compactMap { app in
            guard let canonical = MacSystemContextCollector.canonicalAppName(for: app),
                  knownBrowsers.contains(where: { $0.caseInsensitiveCompare(canonical) == .orderedSame }) else {
                return nil
            }
            return (canonical, app.bundleIdentifier, pidsWithWindows.contains(app.processIdentifier))
        }
        guard !runningBrowsers.isEmpty else { return nil }

        // 1. Currently focused / last-target app if it is a running browser with a window
        if let front = TargetAppTracker.shared.lastTargetAppName,
           let match = runningBrowsers.first(where: { $0.name.caseInsensitiveCompare(front) == .orderedSame && $0.hasWindow }) {
            return match.name
        }

        // 2. Browser currently outputting audio via CoreAudio
        let activeAudioBundles = Set(BrowserTabAndMediaCollector.collectActiveMediaStatus().activeAudioBundleIDs)
        if let playing = runningBrowsers.first(where: { b in
            if let bid = b.bundleID, activeAudioBundles.contains(bid) { return true }
            return false
        }) {
            return playing.name
        }

        // 3. Browser whose media/audio was most recently paused or controlled (e.g. Step 1 paused Firefox -> Step 2 closes tab in Firefox!)
        if let mediaBrowser = TargetAppTracker.shared.lastMediaBrowserName,
           let match = runningBrowsers.first(where: { $0.name.caseInsensitiveCompare(mediaBrowser) == .orderedSame && $0.hasWindow }) {
            return match.name
        }

        // 4. User's macOS default browser (if running with an open window)
        if let url = URL(string: "https://example.com"),
           let def = AppTarget.handler(for: url),
           let match = runningBrowsers.first(where: { $0.bundleID == def.bundleID && $0.hasWindow }) {
            return match.name
        }

        // 5. Any running browser that actually has a visible/off-Space window, then any running browser
        return runningBrowsers.first(where: \.hasWindow)?.name ?? runningBrowsers.first?.name
    }

    @MainActor
    private func resolveRunningMediaApp() -> String {
        let runningNames = Set(NSWorkspace.shared.runningApplications.compactMap(\.localizedName))
        if runningNames.contains("Spotify") {
            return "Spotify"
        }
        return "Music"
    }

    private enum WindowTileMode {
        case leftHalf, rightHalf, maximize
    }

    private func resizeFrontWindow(mode: WindowTileMode, displayBounds: CGRect) async -> ActionExecutionResult {
        if let denied = ensureAccessibility() { return denied }
        let focus = await TargetAppTracker.shared.ensureTargetAppFocused()
        guard focus.focused, let pid = await TargetAppTracker.shared.resolveTargetPID() else {
            return ActionExecutionResult(succeeded: false, message: "Could not focus target window to resize.")
        }

        let menuBarHeight: CGFloat = 28
        let usableX = displayBounds.origin.x
        let usableY = displayBounds.origin.y + menuBarHeight
        let usableW = displayBounds.width
        let usableH = max(displayBounds.height - menuBarHeight, 300)

        let targetOrigin: CGPoint
        let targetSize: CGSize
        switch mode {
        case .leftHalf:
            targetOrigin = CGPoint(x: usableX, y: usableY)
            targetSize = CGSize(width: usableW / 2.0, height: usableH)
        case .rightHalf:
            targetOrigin = CGPoint(x: usableX + usableW / 2.0, y: usableY)
            targetSize = CGSize(width: usableW / 2.0, height: usableH)
        case .maximize:
            targetOrigin = CGPoint(x: usableX, y: usableY)
            targetSize = CGSize(width: usableW, height: usableH)
        }

        let appEl = AXUIElementCreateApplication(pid)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let cfWin = winRef,
              CFGetTypeID(cfWin) == AXUIElementGetTypeID() else {
            return ActionExecutionResult(succeeded: false, message: "No focused window found to resize.")
        }
        let windowEl = unsafeDowncast(cfWin, to: AXUIElement.self)

        var pos = targetOrigin
        var size = targetSize
        if let posVal = AXValueCreate(.cgPoint, &pos) {
            _ = AXUIElementSetAttributeValue(windowEl, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            _ = AXUIElementSetAttributeValue(windowEl, kAXSizeAttribute as CFString, sizeVal)
        }
        return ActionExecutionResult(succeeded: true, message: "Resized window (\(mode)).")
    }

    // MARK: - Accessibility Check

    private func ensureAccessibility() -> ActionExecutionResult? {
        guard AXIsProcessTrusted() else {
            return ActionExecutionResult(
                succeeded: false,
                message: "Accessibility permission is required to control mouse and keyboard. Grant access in System Settings > Privacy & Security > Accessibility."
            )
        }
        return nil
    }

    // MARK: - Pointer Actions

    private func performMove(x: Double, y: Double, displayBounds: CGRect) -> ActionExecutionResult {
        if let denied = ensureAccessibility() { return denied }
        let point = NormalizedPoint(x: x, y: y).toScreenPoint(in: displayBounds)
        guard let source = CGEventSource(stateID: .privateState),
              let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) else {
            return ActionExecutionResult(succeeded: false, message: "Failed to create mouse move event.")
        }
        event.flags = []
        guard !Task.isCancelled else { return cancelled }
        CommandTiming.current?.mark(.dispatch)
        event.post(tap: .cghidEventTap)
        return ActionExecutionResult(succeeded: true, message: "Moved cursor to (\(Int(point.x)), \(Int(point.y))).")
    }

    private func performClick(
        x: Double,
        y: Double,
        button: MouseButton,
        clickCount: Int,
        modifiers: [KeyModifier] = [],
        displayBounds: CGRect
    ) async -> ActionExecutionResult {
        if let denied = ensureAccessibility() { return denied }
        let point = NormalizedPoint(x: x, y: y).toScreenPoint(in: displayBounds)

        // Focus the app owning the window under `point` FIRST so macOS does not swallow the click just to activate the window.
        // Best-effort only: system UI/popovers/menu bar items cannot become `frontmostApplication`, so never abort on them.
        if let ownerPID = await TargetAppTracker.shared.ownerPID(at: point) {
            _ = await TargetAppTracker.shared.ensureFocused(pid: ownerPID, timeoutMs: 450)
        } else {
            _ = await TargetAppTracker.shared.ensureTargetAppFocused()
        }

        // Use `.privateState` and explicit modifier flags (`[]` unless caller explicitly requested modifiers like Cmd+Click)
        // so normal clicks NEVER inherit stray ⌘/⌥/⌃/⇧ flags from hotkeys or prior shortcuts.
        guard let source = CGEventSource(stateID: .privateState) else {
            return ActionExecutionResult(succeeded: false, message: "Failed to create CGEventSource.")
        }
        let clickFlags = KeyCodeMapper.eventFlags(for: modifiers)

        let (downType, upType, cgButton): (CGEventType, CGEventType, CGMouseButton) = {
            switch button {
            case .left: return (.leftMouseDown, .leftMouseUp, .left)
            case .right: return (.rightMouseDown, .rightMouseUp, .right)
            case .center: return (.otherMouseDown, .otherMouseUp, .center)
            }
        }()

        guard !Task.isCancelled else { return cancelled }
        // Move cursor first so hover states and target windows update naturally
        if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: cgButton) {
            move.flags = []
            move.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(nanoseconds: 18_000_000)

        let totalClicks = min(max(clickCount, 1), 3)
        for index in 1...totalClicks {
            guard let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: point, mouseButton: cgButton),
                  let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: point, mouseButton: cgButton) else {
                return ActionExecutionResult(succeeded: false, message: "Failed to create mouse click event.")
            }
            down.flags = clickFlags
            up.flags = clickFlags
            down.setIntegerValueField(.mouseEventClickState, value: Int64(index))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(index))
            guard !Task.isCancelled else { return cancelled }
            CommandTiming.current?.mark(.dispatch)
            down.post(tap: .cghidEventTap)
            try? await Task.sleep(nanoseconds: 15_000_000)
            up.post(tap: .cghidEventTap)
            if index < totalClicks {
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
        }

        let modTag = modifiers.isEmpty ? "" : modifiers.map(\.rawValue).joined(separator: "+") + "+"
        return ActionExecutionResult(
            succeeded: true,
            message: "Clicked \(modTag)\(button.rawValue) (\(totalClicks)x) at (\(Int(point.x)), \(Int(point.y)))."
        )
    }

    private func performDrag(
        fromX: Double,
        fromY: Double,
        toX: Double,
        toY: Double,
        displayBounds: CGRect
    ) async -> ActionExecutionResult {
        if let denied = ensureAccessibility() { return denied }
        let start = NormalizedPoint(x: fromX, y: fromY).toScreenPoint(in: displayBounds)
        let end = NormalizedPoint(x: toX, y: toY).toScreenPoint(in: displayBounds)
        if let ownerPID = await TargetAppTracker.shared.ownerPID(at: start) {
            _ = await TargetAppTracker.shared.ensureFocused(pid: ownerPID, timeoutMs: 450)
        } else {
            _ = await TargetAppTracker.shared.ensureTargetAppFocused()
        }
        guard let source = CGEventSource(stateID: .privateState) else {
            return ActionExecutionResult(succeeded: false, message: "Failed to create CGEventSource.")
        }

        if let mv = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left) {
            mv.flags = []
            mv.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        guard !Task.isCancelled else { return cancelled }
        CommandTiming.current?.mark(.dispatch)
        if let dn = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left) {
            dn.flags = []
            dn.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(nanoseconds: 40_000_000)

        let steps = 12
        var last = start
        for step in 1...steps {
            if Task.isCancelled { break }
            let t = CGFloat(step) / CGFloat(steps)
            let pt = CGPoint(
                x: start.x + (end.x - start.x) * t,
                y: start.y + (end.y - start.y) * t
            )
            last = pt
            if let drag = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left) {
                drag.flags = []
                drag.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }

        if let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: last, mouseButton: .left) {
            up.flags = []
            up.post(tap: .cghidEventTap)
        }
        return ActionExecutionResult(
            succeeded: true,
            message: "Dragged from (\(Int(start.x)), \(Int(start.y))) to (\(Int(end.x)), \(Int(end.y)))."
        )
    }

    private func performScroll(
        x: Double,
        y: Double,
        deltaX: Int,
        deltaY: Int,
        displayBounds: CGRect
    ) async -> ActionExecutionResult {
        if let denied = ensureAccessibility() { return denied }
        let point = NormalizedPoint(x: x, y: y).toScreenPoint(in: displayBounds)
        if let ownerPID = await TargetAppTracker.shared.ownerPID(at: point) {
            _ = await TargetAppTracker.shared.ensureFocused(pid: ownerPID, timeoutMs: 250)
        }
        guard let source = CGEventSource(stateID: .privateState) else {
            return ActionExecutionResult(succeeded: false, message: "Failed to create CGEventSource.")
        }

        if let mv = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
            mv.flags = []
            mv.post(tap: .cghidEventTap)
        }

        guard let scroll = CGEvent(
            scrollWheelEvent2Source: source,
            units: .line,
            wheelCount: 2,
            wheel1: Int32(deltaY),
            wheel2: Int32(deltaX),
            wheel3: 0
        ) else {
            return ActionExecutionResult(succeeded: false, message: "Failed to create scroll event.")
        }
        scroll.flags = []
        guard !Task.isCancelled else { return cancelled }
        CommandTiming.current?.mark(.dispatch)
        scroll.post(tap: .cghidEventTap)
        return ActionExecutionResult(succeeded: true, message: "Scrolled (dx: \(deltaX), dy: \(deltaY)).")
    }

    // MARK: - Keyboard Actions

    private var focusLost: ActionExecutionResult {
        ActionExecutionResult(succeeded: false, message: "The intended app lost focus. Stopped input.")
    }

    private func performTypeText(_ text: String, intended: pid_t? = nil) async -> ActionExecutionResult {
        if let denied = ensureAccessibility() { return denied }
        let focus = await TargetAppTracker.shared.ensureTargetAppFocused()
        guard focus.focused else {
            return ActionExecutionResult(
                succeeded: false,
                message: "Could not focus target app before typing (AutoMac remained frontmost)."
            )
        }
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            return ActionExecutionResult(succeeded: false, message: "Failed to create CGEventSource.")
        }

        guard let pid = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier }),
              intended == nil || pid == intended else { return focusLost }

        // Batch ordinary Unicode runs (up to 16 UTF-16 code units per CGEvent) so typing a 40-char query
        // takes ~15ms instead of ~400ms of per-character MainActor hops and 8ms sleeps, while preserving Return/Tab.
        var pendingBatch: [UInt16] = []
        func flushBatch() async -> ActionExecutionResult? {
            guard !pendingBatch.isEmpty else { return nil }
            guard await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }) else {
                return focusLost
            }
            guard !Task.isCancelled else { return cancelled }
            let chunkSize = 16
            var offset = 0
            while offset < pendingBatch.count {
                let end = min(offset + chunkSize, pendingBatch.count)
                let slice = Array(pendingBatch[offset..<end])
                if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                   let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                    down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: slice)
                    up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: slice)
                    CommandTiming.current?.mark(.dispatch)
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                }
                offset = end
                if offset < pendingBatch.count {
                    try? await Task.sleep(nanoseconds: 4_000_000)
                }
            }
            pendingBatch.removeAll(keepingCapacity: true)
            return nil
        }

        for char in text {
            guard !Task.isCancelled else { return cancelled }
            if char == "\n" || char == "\r" {
                if let err = await flushBatch() { return err }
                let result = await performKeyPress(key: "return", modifiers: [], intended: pid)
                guard result.succeeded else { return result }
                continue
            }
            if char == "\t" {
                if let err = await flushBatch() { return err }
                let result = await performKeyPress(key: "tab", modifiers: [], intended: pid)
                guard result.succeeded else { return result }
                continue
            }
            pendingBatch.append(contentsOf: String(char).utf16)
        }
        if let err = await flushBatch() { return err }

        return ActionExecutionResult(succeeded: true, message: "Typed \(text.count) characters.")
    }

    private func performKeyPress(key: String, modifiers: [KeyModifier], intended: pid_t? = nil) async -> ActionExecutionResult {
        if let denied = ensureAccessibility() { return denied }
        let focus = await TargetAppTracker.shared.ensureTargetAppFocused()
        guard focus.focused else {
            return ActionExecutionResult(
                succeeded: false,
                message: "Could not focus target window before pressing \(key) (AutoMac remained frontmost)."
            )
        }
        guard let keyCode = KeyCodeMapper.keyCode(for: key) else {
            return ActionExecutionResult(succeeded: false, message: "Unknown key name: \(key)")
        }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return ActionExecutionResult(succeeded: false, message: "Failed to create keyboard event for \(key).")
        }

        if let intended {
            guard await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier == intended }) else { return focusLost }
        }
        let flags = KeyCodeMapper.eventFlags(for: modifiers)
        guard !Task.isCancelled else { return cancelled }
        CommandTiming.current?.mark(.dispatch)
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        try? await Task.sleep(nanoseconds: 25_000_000)
        up.post(tap: .cghidEventTap)

        let modLabel = modifiers.isEmpty ? "" : modifiers.map(\.rawValue).joined(separator: "+") + "+"
        let appTag = focus.appName.map { " in \($0)" } ?? ""
        return ActionExecutionResult(succeeded: true, message: "Pressed \(modLabel)\(key)\(appTag).")
    }

    // MARK: - Native App / URL / Script Actions

    /// @impl LOW_LATENCY.local
    @MainActor private func openExact(_ target: AppTarget, url: URL?) async -> ActionExecutionResult {
        let workspace = NSWorkspace.shared
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleID)
        guard let location = workspace.urlForApplication(withBundleIdentifier: target.bundleID),
              target.bundleID != Bundle.main.bundleIdentifier else {
            if let url {
                return await performOpenURL(url.absoluteString)
            }
            return await performOpenApp(name: target.name)
        }
        let trace = CommandTiming.current
        trace?.mark(running.isEmpty ? .cold : .warm)
        let finish = trace?.begin(.focus)
        defer { finish?() }
        guard !Task.isCancelled else { return cancelled }
        let app: NSRunningApplication
        do {
            if let url {
                trace?.mark(.dispatch)
                app = try await workspace.open([url], withApplicationAt: location, configuration: .init())
            } else if let existing = running.first, VisibleWindow.hasWindow(existing.processIdentifier) {
                app = existing
                if workspace.frontmostApplication == app {
                    if trace?.report.marks[.earlyFocus] == nil { trace?.mark(.satisfied) }
                } else {
                    trace?.mark(.dispatch)
                    app.activate(options: [])
                }
            } else {
                trace?.mark(.dispatch)
                app = try await workspace.openApplication(at: location, configuration: .init())
            }
        } catch {
            // Fall back cleanly to standard open -a / NSWorkspace.open
            if let url { return await performOpenURL(url.absoluteString) }
            return await performOpenApp(name: target.name)
        }
        for _ in 0..<80 {
            guard !Task.isCancelled else { return cancelled }
            if app.bundleIdentifier == target.bundleID, workspace.frontmostApplication == app {
                if url == nil { trace?.mark(.effect) }
                return ActionExecutionResult(succeeded: true, message: "\(target.name) is in front.")
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        // Fallback: if macOS launched/unminimized slowly, return success if the app is now running & accepted the request
        if url != nil || !running.isEmpty || !app.isTerminated {
            return ActionExecutionResult(succeeded: true, message: "Opened \(target.name).")
        }
        return ActionExecutionResult(succeeded: false, message: "Could not confirm a visible \(target.name) window.")
    }

    private func performOpenApp(name: String) async -> ActionExecutionResult {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ActionExecutionResult(succeeded: false, message: "Application name was empty.")
        }

        // 1. If already running (matching by canonical .app bundle name OR localizedName), activate cleanly!
        let existingPID: pid_t? = await MainActor.run {
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let lowered = trimmed.lowercased()
            return NSWorkspace.shared.runningApplications.first { app in
                guard app.processIdentifier != ownPID, !app.isTerminated, app.activationPolicy == .regular else {
                    return false
                }
                let canonical = (MacSystemContextCollector.canonicalAppName(for: app) ?? "").lowercased()
                let localized = MacSystemContextCollector.stripInvisibleMarks(app.localizedName ?? "").lowercased()
                return canonical == lowered || localized == lowered
            }?.processIdentifier
        }
        if let existingPID {
            let focused = await TargetAppTracker.shared.ensureFocused(pid: existingPID, timeoutMs: 700)
            if focused {
                try? await Task.sleep(nanoseconds: 120_000_000)
                return ActionExecutionResult(succeeded: true, message: "Focused \(trimmed).")
            }
        }

        // 2. Cold-launch the exact .app bundle via NSWorkspace and wait for its first window to paint
        //    (Electron apps like Cursor, VS Code, and Slack need ~2-3s on cold start before painting!).
        if let bundleURL = resolveApplicationBundleURL(named: trimmed) {
            if let launched = await launchBundleAndAwaitWindow(at: bundleURL, fallbackName: trimmed) {
                return launched
            }
        }

        // 3. Spotlight metadata fallback (`mdfind` for `.app` bundles anywhere on disk, e.g. ~/Downloads or custom folders)
        if let spotlightURL = await findApplicationBundleViaSpotlight(named: trimmed) {
            if let launched = await launchBundleAndAwaitWindow(at: spotlightURL, fallbackName: trimmed) {
                return launched
            }
        }

        // 4. Native `/usr/bin/open -a` fallback
        let result = await runProcess(
            executable: "/usr/bin/open",
            arguments: ["-a", trimmed],
            timeoutSeconds: 8,
            label: "Open app \(trimmed)"
        )
        if result.succeeded {
            let focused = await TargetAppTracker.shared.waitForNonAutoMacFocus(preferredAppName: trimmed, timeoutMs: 2500)
            return ActionExecutionResult(
                succeeded: true,
                message: focused != nil ? "Opened & focused \(focused!)." : "Opened \(trimmed)."
            )
        }

        // 5. Finder UI fallback: open Finder -> Applications and search for the app so the Visual Lane can locate & launch it!
        return await performFinderFindApp(query: trimmed)
    }

    private func launchBundleAndAwaitWindow(at bundleURL: URL, fallbackName: String) async -> ActionExecutionResult? {
        do {
            guard !Task.isCancelled else { return cancelled }
            CommandTiming.current?.mark(.dispatch)
            let launchedApp = try await NSWorkspace.shared.openApplication(at: bundleURL, configuration: .init())
            let canonical = await MainActor.run {
                MacSystemContextCollector.canonicalAppName(for: launchedApp) ?? fallbackName
            }
            let deadline = Date().addingTimeInterval(3.2)
            while Date() < deadline && !Task.isCancelled {
                let ready = await MainActor.run {
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == launchedApp.processIdentifier
                        && VisibleWindow.hasWindow(launchedApp.processIdentifier)
                }
                if ready {
                    await MainActor.run { TargetAppTracker.shared.record(launchedApp) }
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    CommandTiming.current?.mark(.effect)
                    return ActionExecutionResult(succeeded: true, message: "Opened & focused \(canonical).")
                }
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
            _ = await TargetAppTracker.shared.ensureFocused(pid: launchedApp.processIdentifier, timeoutMs: 400)
            return ActionExecutionResult(succeeded: true, message: "Opened \(canonical).")
        } catch is CancellationError {
            return cancelled
        } catch {
            return nil
        }
    }

    /// Searches macOS Spotlight index (`mdfind`) for any `.app` bundle matching `name` anywhere on disk.
    private func findApplicationBundleViaSpotlight(named name: String) async -> URL? {
        let escaped = name.replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "\\", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !escaped.isEmpty else { return nil }
        let query = "kMDItemContentType == 'com.apple.application-bundle' && (kMDItemFSName == '*\(escaped)*'cd || kMDItemDisplayName == '*\(escaped)*'cd)"
        let res = await runProcess(
            executable: "/usr/bin/mdfind",
            arguments: [query],
            timeoutSeconds: 3.0,
            label: "Spotlight app search"
        )
        guard res.succeeded, let output = res.output else { return nil }
        let candidates = output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasSuffix(".app") && !$0.contains("/Trash/") && !$0.contains("/.Trash/") && !$0.contains("/DerivedData/") }

        let lower = escaped.lowercased()
        // Prefer exact filename match in /Applications first, then shortest clean path
        let sorted = candidates.sorted { a, b in
            let aName = URL(fileURLWithPath: a).deletingPathExtension().lastPathComponent.lowercased()
            let bName = URL(fileURLWithPath: b).deletingPathExtension().lastPathComponent.lowercased()
            let aExact = aName == lower
            let bExact = bName == lower
            if aExact != bExact { return aExact }
            let aInApps = a.hasPrefix("/Applications/") || a.hasPrefix("/System/Applications/")
            let bInApps = b.hasPrefix("/Applications/") || b.hasPrefix("/System/Applications/")
            if aInApps != bInApps { return aInApps }
            return a.count < b.count
        }
        return sorted.first.map { URL(fileURLWithPath: $0) }
    }

    /// Finder fallback: opens Finder at `/Applications`, invokes Search (`⌘F`), and types the app name
    /// so the Visual Decision Model can inspect results and open the app visually.
    private func performFinderFindApp(query: String) async -> ActionExecutionResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ActionExecutionResult(succeeded: false, message: "No app name provided to search in Finder.")
        }
        let appsDir = URL(fileURLWithPath: "/Applications")
        let opened = await MainActor.run {
            CommandTiming.current?.mark(.dispatch)
            return NSWorkspace.shared.open(appsDir)
        }
        guard opened else {
            return ActionExecutionResult(succeeded: false, message: "Could not open Finder to search for \(trimmed).")
        }
        _ = await TargetAppTracker.shared.waitForNonAutoMacFocus(preferredAppName: "Finder", timeoutMs: 1200)
        try? await Task.sleep(nanoseconds: 200_000_000)
        _ = await performKeyPress(key: "f", modifiers: [.command])
        try? await Task.sleep(nanoseconds: 180_000_000)
        _ = await performTypeText(trimmed)
        return ActionExecutionResult(
            succeeded: true,
            message: "App \"\(trimmed)\" was not directly launchable — opened Finder search for \"\(trimmed)\"."
        )
    }

    private func resolveApplicationBundleURL(named name: String) -> URL? {
        let fm = FileManager.default
        let lowerTarget = name.lowercased()
        let searchDirs = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            "\(NSHomeDirectory())/Applications"
        ]
        for dir in searchDirs {
            let direct = "\(dir)/\(name).app"
            if fm.fileExists(atPath: direct) {
                return URL(fileURLWithPath: direct)
            }
            if let items = try? fm.contentsOfDirectory(atPath: dir) {
                if let match = items.first(where: {
                    $0.hasSuffix(".app") && String($0.dropLast(4)).lowercased() == lowerTarget
                }) {
                    return URL(fileURLWithPath: "\(dir)/\(match)")
                }
            }
        }
        return nil
    }

    private func performQuitApp(name: String) async -> ActionExecutionResult {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ActionExecutionResult(succeeded: false, message: "Application name was empty.")
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let lowered = trimmed.lowercased()

        let matchedApps: [NSRunningApplication] = await MainActor.run {
            let candidates = NSWorkspace.shared.runningApplications.filter { app in
                guard app.processIdentifier != ownPID, !app.isTerminated, app.activationPolicy == .regular else {
                    return false
                }
                let localized = MacSystemContextCollector.stripInvisibleMarks(app.localizedName ?? "").lowercased()
                let bundleName = MacSystemContextCollector.stripInvisibleMarks(
                    app.bundleURL?.deletingPathExtension().lastPathComponent ?? ""
                ).lowercased()
                return localized == lowered || bundleName == lowered
            }
            if !candidates.isEmpty { return candidates }
            return NSWorkspace.shared.runningApplications.filter { app in
                guard app.processIdentifier != ownPID, !app.isTerminated, app.activationPolicy == .regular else {
                    return false
                }
                let localized = MacSystemContextCollector.stripInvisibleMarks(app.localizedName ?? "").lowercased()
                let bundleName = MacSystemContextCollector.stripInvisibleMarks(
                    app.bundleURL?.deletingPathExtension().lastPathComponent ?? ""
                ).lowercased()
                return (!localized.isEmpty && (localized.contains(lowered) || lowered.contains(localized)))
                    || (!bundleName.isEmpty && (bundleName.contains(lowered) || lowered.contains(bundleName)))
            }
        }

        guard !matchedApps.isEmpty else {
            return ActionExecutionResult(succeeded: true, message: "\(trimmed) was already closed.")
        }

        let (resolvedName, resolvedBundleID): (String, String?) = await MainActor.run {
            let first = matchedApps.first
            let name = first.flatMap { MacSystemContextCollector.canonicalAppName(for: $0) } ?? trimmed
            return (name, first?.bundleIdentifier)
        }

        await MainActor.run {
            guard !Task.isCancelled else { return }
            CommandTiming.current?.mark(.dispatch)
            for app in matchedApps {
                _ = app.terminate()
            }
        }

        // Poll up to 700ms for graceful NSRunningApplication.terminate()
        let firstDeadline = Date().addingTimeInterval(0.7)
        while Date() < firstDeadline && !Task.isCancelled {
            let allDone = await MainActor.run { matchedApps.allSatisfy(\.isTerminated) }
            if allDone {
                CommandTiming.current?.mark(.effect)
                return ActionExecutionResult(succeeded: true, message: "Quit \(resolvedName).")
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        // Fallback to graceful AppleScript quit by bundle ID (immune to Electron localizedName mismatches like "Grok Build" for Cursor.app!)
        if let bundleID = resolvedBundleID, !bundleID.isEmpty {
            let escID = escapeAppleScriptString(bundleID)
            _ = await runAppleScript("tell application id \"\(escID)\" to quit")
        } else {
            let escName = escapeAppleScriptString(resolvedName)
            _ = await runAppleScript("tell application \"\(escName)\" to quit")
        }

        let secondDeadline = Date().addingTimeInterval(1.0)
        while Date() < secondDeadline && !Task.isCancelled {
            let allDone = await MainActor.run { matchedApps.allSatisfy(\.isTerminated) }
            if allDone {
                CommandTiming.current?.mark(.effect)
                return ActionExecutionResult(succeeded: true, message: "Quit \(resolvedName).")
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }

        // Stage 3 fallback: focus the app and press ⌘Q for stubborn UI apps that ignore background AppleEvents
        if let pid = matchedApps.first?.processIdentifier, !Task.isCancelled {
            let focused = await TargetAppTracker.shared.ensureFocused(pid: pid, timeoutMs: 600)
            if focused {
                _ = await performKeyPress(key: "q", modifiers: [.command], intended: pid)
                let thirdDeadline = Date().addingTimeInterval(0.9)
                while Date() < thirdDeadline && !Task.isCancelled {
                    let allDone = await MainActor.run { matchedApps.allSatisfy(\.isTerminated) }
                    if allDone {
                        CommandTiming.current?.mark(.effect)
                        return ActionExecutionResult(succeeded: true, message: "Quit \(resolvedName).")
                    }
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
            }
        }

        return ActionExecutionResult(
            succeeded: false,
            message: "\(resolvedName) did not quit (it may be waiting on a save dialog)."
        )
    }

    private func performOpenURL(_ urlString: String) async -> ActionExecutionResult {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: normalized), let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto", "x-apple.systempreferences", "file"].contains(scheme) else {
            return ActionExecutionResult(succeeded: false, message: "Invalid or unsupported URL: \(urlString)")
        }

        let opened = await MainActor.run {
            guard !Task.isCancelled else { return false }
            CommandTiming.current?.mark(.dispatch)
            return NSWorkspace.shared.open(url)
        }
        if opened {
            let focused = await TargetAppTracker.shared.waitForNonAutoMacFocus(timeoutMs: 900)
            return ActionExecutionResult(
                succeeded: true,
                message: focused != nil ? "Opened \(url.absoluteString) in \(focused!)." : "Opened \(url.absoluteString)."
            )
        }
        return ActionExecutionResult(succeeded: false, message: "Failed to open \(url.absoluteString).")
    }

    private func runProcess(
        executable: String,
        arguments: [String],
        timeoutSeconds: Double,
        label: String
    ) async -> ActionExecutionResult {
        let trace = CommandTiming.current
        guard !Task.isCancelled else { return cancelled }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let lock = NSLock()
                var didResume = false
                func finish(_ result: ActionExecutionResult) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !didResume else { return }
                    didResume = true
                    continuation.resume(returning: result)
                }

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    if process.isRunning {
                        process.terminate()
                    }
                    finish(ActionExecutionResult(
                        succeeded: false,
                        message: "\(label) timed out after \(Int(timeoutSeconds))s."
                    ))
                }

                do {
                    guard trace?.report.marks[.cancelled] == nil else {
                        timer.cancel()
                        timer.resume()
                        finish(cancelled)
                        return
                    }
                    trace?.mark(.dispatch)
                    try process.run()
                    timer.resume()
                    process.waitUntilExit()
                    timer.cancel()

                    let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    let stdout = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let stderr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                    if process.terminationStatus == 0 {
                        finish(ActionExecutionResult(
                            succeeded: true,
                            message: "\(label) succeeded.",
                            output: stdout.isEmpty ? nil : stdout
                        ))
                    } else {
                        let detail = stderr.isEmpty ? "Exit code \(process.terminationStatus)" : stderr
                        finish(ActionExecutionResult(
                            succeeded: false,
                            message: "\(label) failed: \(detail)",
                            output: stdout.isEmpty ? nil : stdout
                        ))
                    }
                } catch {
                    timer.cancel()
                    timer.resume()
                    finish(ActionExecutionResult(
                        succeeded: false,
                        message: "\(label) failed to launch: \(error.localizedDescription)"
                    ))
                }
            }
        }
    }
}
