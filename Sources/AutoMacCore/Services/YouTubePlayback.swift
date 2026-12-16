import AppKit
import ApplicationServices

public struct YouTubeIntent: Codable, Equatable, Sendable {
    public let pause: Bool
    public let explicit: Bool
    public let browserName: String?

    public init(pause: Bool, explicit: Bool, browserName: String? = nil) {
        self.pause = pause
        self.explicit = explicit
        self.browserName = browserName
    }

    public var description: String {
        let verb = pause ? "Pause" : "Resume"
        if let browserName, !browserName.isEmpty {
            return "\(verb) playback in \(browserName)"
        }
        return "\(verb) playback"
    }

    static func parse(_ text: String) -> Self? {
        guard let match = LocalCommand.groups(
            #"^(?:(?:can|could|would) you )?(?:please\s+)?(pause|resume|unpause)(?:\s+(it|that|this|(?:the |this |that )?(?:youtube |you tube )?(?:video|music|audio|song|track|media|sound)(?:\s+(?:on|in)\s+(?:youtube|you tube))?|youtube|you tube|playback))?(?:\s+(?:on|in)\s+(?:the\s+)?(firefox|safari|google chrome|chrome|arc|brave|edge))?(?: please)?[.!?]?$"#,
            text
        ) else { return nil }
        let targetWord = match[1].lowercased().replacingOccurrences(of: " ", with: "")
        let browser = match[2].trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(
            pause: match[0].lowercased() == "pause",
            explicit: targetWord.contains("youtube") || !browser.isEmpty,
            browserName: browser.isEmpty ? nil : browser
        )
    }
}

struct PlayerTarget: Equatable {
    let pid: pid_t
    let video: String
    let window: AXUIElement
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pid == rhs.pid && lhs.video == rhs.video && CFEqual(lhs.window, rhs.window)
    }
}

enum PlayerState { case playing, paused, hidden, stale }

@MainActor protocol PlayerAccess {
    func identify(background: Bool) -> PlayerTarget?
    func state(_ target: PlayerTarget) -> PlayerState
    func raise(_ target: PlayerTarget) async -> Bool
    func press(_ target: PlayerTarget, expecting: PlayerState) -> Bool
    func sendSystemMediaPlayPause() -> Bool
    var isAudioPlayingInSystem: Bool { get }
}

extension PlayerAccess {
    func sendSystemMediaPlayPause() -> Bool { false }
    var isAudioPlayingInSystem: Bool { false }
}

/// Layered native playback controller:
/// 1. Tries exact Accessibility Play/Pause button on the active/remembered browser YouTube player (verifies state).
/// 2. Falls back to macOS native hardware Play/Pause media key (`NX_KEYTYPE_PLAY` -> Now Playing / MediaRemote),
///    which controls Firefox, Chrome, Safari, Spotify, and Music reliably even in the background.
@MainActor final class YouTubePlayback {
    private let access: PlayerAccess
    private var last: PlayerTarget?

    init(access: PlayerAccess = FirefoxPlayerAccess()) {
        self.access = access
    }

    nonisolated static func isPlaybackGoal(_ goal: String) -> Bool {
        LocalCommand.groups(#"\b(?:play|watch|start)\b"#, goal) != nil &&
        LocalCommand.groups(#"\b(?:you\s?tube|video)\b"#, goal) != nil
    }

    func forget() { last = nil }

    func rememberCurrentVideo() {
        last = access.identify(background: false)
    }

    func perform(_ intent: YouTubeIntent) async -> ActionExecutionResult {
        guard !Task.isCancelled else {
            return ActionExecutionResult(succeeded: false, message: "Action cancelled.")
        }

        // Capture which browser is currently playing audio BEFORE pausing so follow-up actions
        // like "and close the tab" target the exact browser that was playing!
        if let explicitBrowser = intent.browserName, !explicitBrowser.isEmpty {
            TargetAppTracker.shared.lastMediaBrowserName = explicitBrowser
        } else {
            let media = BrowserTabAndMediaCollector.collectActiveMediaStatus()
            if let playingBrowser = media.activeAudioBundleIDs.compactMap({ bid in
                AppTarget.browsers.first(where: { $0.bundleID == bid })?.name
            }).first {
                TargetAppTracker.shared.lastMediaBrowserName = playingBrowser
            }
        }

        // Layer 1: Exact Accessibility player control (works cleanly when exposed, with state verification)
        if let target = last ?? access.identify(background: true) {
            var state = access.state(target)
            if state == .hidden {
                if await access.raise(target), !Task.isCancelled {
                    state = access.state(target)
                }
            }
            if state == .stale {
                last = nil
            } else if state == .playing || state == .paused {
                let desired: PlayerState = intent.pause ? .paused : .playing
                last = target
                if state == desired {
                    // Guard against multiple YouTube tabs: if the user asked to pause and CoreAudio still detects
                    // audio playing, this paused tab is NOT the one playing audio -> fall through to media key!
                    let stillOutputtingAudio = intent.pause && access.isAudioPlayingInSystem
                    if !stillOutputtingAudio {
                        CommandTiming.current?.mark(.satisfied)
                        return .init(
                            succeeded: true,
                            message: intent.pause ? "The video was already paused." : "The video was already playing."
                        )
                    }
                } else if !Task.isCancelled, access.press(target, expecting: state) {
                    let deadline = ContinuousClock.now + .milliseconds(1200)
                    let finish = CommandTiming.current?.begin(.verification)
                    defer { finish?() }
                    repeat {
                        guard !Task.isCancelled else {
                            return .init(succeeded: false, message: "Action cancelled.")
                        }
                        let observed = access.state(target)
                        if observed == desired {
                            return .init(
                                succeeded: true,
                                message: intent.pause ? "Paused the video." : "Resumed the video."
                            )
                        }
                        if observed == .stale { last = nil; break }
                        do { try await Task.sleep(for: .milliseconds(70)) } catch { break }
                    } while ContinuousClock.now < deadline
                    return .init(succeeded: false, message: "I couldn’t confirm the playback change.")
                }
            }
        }

        // Layer 2: Native macOS hardware media Play/Pause key (routes through Now Playing to Firefox/Chrome/Safari/Music in background!)
        if !Task.isCancelled, access.sendSystemMediaPlayPause() {
            return .init(
                succeeded: true,
                message: intent.pause ? "Paused playback." : "Resumed playback."
            )
        }

        return ActionExecutionResult(
            succeeded: false,
            message: "I couldn’t control playback natively."
        )
    }
}

@MainActor public struct FirefoxPlayerAccess: PlayerAccess {
    private static let supportedBrowserBundles = [
        "org.mozilla.firefox",
        "com.google.Chrome",
        "com.apple.Safari",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "com.microsoft.edgemac"
    ]

    private func attribute(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func focused(_ pid: pid_t) -> AXUIElement? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let ref = attribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute),
              CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(ref, to: AXUIElement.self)
    }

    nonisolated static func videoID(_ url: URL) -> String? {
        guard url.scheme == "https", let host = url.host?.lowercased(),
              ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host),
              url.user == nil, url.password == nil else { return nil }
        if url.path == "/watch",
           let ids = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter({ $0.name == "v" }),
           ids.count == 1, let id = ids.first?.value, !id.isEmpty {
            return id
        }
        if url.path.hasPrefix("/shorts/") {
            let shortID = String(url.path.dropFirst("/shorts/".count)).split(separator: "/").first.map(String.init)
            if let shortID, !shortID.isEmpty { return shortID }
        }
        return nil
    }

    private func document(_ window: AXUIElement) -> (String, AXUIElement?)? {
        guard !Task.isCancelled else { return nil }
        AXUIElementSetMessagingTimeout(window, 0.1)
        let area = AccessibilityInspector.findWebArea(in: window, maxDepth: 16, maxNodes: 260, deadline: .now + .milliseconds(160))
        let values = [attribute(window, kAXDocumentAttribute), area.flatMap { attribute($0, kAXURLAttribute) }]
        let urls = values.compactMap { ($0 as? URL) ?? ($0 as? String).flatMap(URL.init(string:)) }
        if let url = urls.first, let id = Self.videoID(url) {
            return (id, area)
        }
        // Fallback: identify YouTube tab by title when browser does not expose AXDocument/AXURL
        let title = (attribute(window, kAXTitleAttribute) as? String) ?? ""
        if title.localizedCaseInsensitiveContains("youtube"), area != nil {
            return ("title:\(title)", area)
        }
        return nil
    }

    func identify(background: Bool) -> PlayerTarget? {
        guard AXIsProcessTrusted(), !Task.isCancelled else { return nil }

        // Prioritize browsers actively outputting audio via CoreAudio first, then frontmost browser, then all running browsers!
        let activeAudioBundles = Set(BrowserTabAndMediaCollector.collectActiveMediaStatus().activeAudioBundleIDs)
        var candidateApps: [NSRunningApplication] = []
        func appendIfNew(_ app: NSRunningApplication) {
            if !candidateApps.contains(where: { $0.processIdentifier == app.processIdentifier }) {
                candidateApps.append(app)
            }
        }

        if background {
            for bundle in Self.supportedBrowserBundles where activeAudioBundles.contains(bundle) {
                NSRunningApplication.runningApplications(withBundleIdentifier: bundle).forEach(appendIfNew)
            }
        }
        if let front = NSWorkspace.shared.frontmostApplication,
           let bid = front.bundleIdentifier,
           Self.supportedBrowserBundles.contains(bid) {
            appendIfNew(front)
        }
        if background {
            for bundle in Self.supportedBrowserBundles {
                NSRunningApplication.runningApplications(withBundleIdentifier: bundle).forEach(appendIfNew)
            }
        }

        for app in candidateApps {
            let pid = app.processIdentifier
            let appEl = AXUIElementCreateApplication(pid)
            _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

            var windows: [AXUIElement] = []
            if let current = focused(pid) {
                windows.append(current)
            }
            if background, let all = attribute(appEl, kAXWindowsAttribute) as? [AXUIElement] {
                for w in all where !windows.contains(where: { CFEqual($0, w) }) {
                    windows.append(w)
                }
            }

            for window in windows.prefix(6) {
                if let (id, _) = document(window) {
                    return PlayerTarget(pid: pid, video: id, window: window)
                }
            }
        }
        return nil
    }

    private func verified(_ target: PlayerTarget) -> AXUIElement? {
        guard AXIsProcessTrusted(), !Task.isCancelled,
              let app = NSRunningApplication(processIdentifier: target.pid),
              !app.isTerminated,
              let (video, _) = document(target.window), video == target.video else { return nil }
        return target.window
    }

    nonisolated static func buttonState(_ label: String) -> PlayerState? {
        switch label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "pause", "pause (k)": return .playing
        case "play", "play (k)": return .paused
        default: return nil
        }
    }

    private func control(_ target: PlayerTarget) -> (PlayerState, AXUIElement?) {
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication(processIdentifier: target.pid),
              !app.isTerminated,
              let (id, area) = document(target.window), id == target.video else { return (.stale, nil) }
        guard let area else { return (.hidden, nil) }
        let limit = ContinuousClock.now + .milliseconds(220)
        var stack = [area]
        var visited = 0
        while let item = stack.popLast(), visited < 550, ContinuousClock.now < limit, !Task.isCancelled {
            visited += 1
            AXUIElementSetMessagingTimeout(item, 0.05)
            if attribute(item, kAXRoleAttribute) as? String == kAXButtonRole {
                let classes = attribute(item, "AXDOMClassList") as? [String] ?? []
                for key in [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute] {
                    guard let label = attribute(item, key) as? String, let state = Self.buttonState(label),
                          label.lowercased().contains("(k)") || classes.contains("ytp-play-button") else { continue }
                    return (state, item)
                }
            }
            if let children = attribute(item, kAXChildrenAttribute) as? [AXUIElement] {
                stack.append(contentsOf: children.prefix(64).reversed())
            }
        }
        return (.hidden, nil)
    }

    func state(_ target: PlayerTarget) -> PlayerState { control(target).0 }

    func raise(_ target: PlayerTarget) async -> Bool {
        guard let window = verified(target), let app = NSRunningApplication(processIdentifier: target.pid) else {
            return false
        }
        if focused(target.pid).map({ CFEqual($0, window) }) == true { return true }
        let finish = CommandTiming.current?.begin(.focus)
        defer { finish?() }
        guard !Task.isCancelled else { return false }
        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        _ = app.activate(options: [])
        for _ in 0..<12 {
            guard !Task.isCancelled else { return false }
            if let current = focused(target.pid), CFEqual(current, window) { return true }
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return false }
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
    }

    func press(_ target: PlayerTarget, expecting: PlayerState) -> Bool {
        let (state, button) = control(target)
        guard let button, state == expecting, !Task.isCancelled else { return false }
        CommandTiming.current?.mark(.dispatch)
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    var isAudioPlayingInSystem: Bool {
        !BrowserTabAndMediaCollector.collectActiveMediaStatus().activeAudioBundleIDs.isEmpty
    }

    /// Posts the native macOS hardware Play/Pause media key (`NX_KEYTYPE_PLAY` = 16),
    /// which macOS Now Playing routes to the active audio/video session (Firefox, Chrome, Safari, Spotify, Music)
    /// without changing window focus.
    func sendSystemMediaPlayPause() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let keyCode = 16 // NX_KEYTYPE_PLAY
        let keyDownData = (keyCode << 16) | (0xa << 8)
        let keyUpData = (keyCode << 16) | (0xb << 8)
        guard let down = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: 0xa00),
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: keyDownData,
            data2: -1
        )?.cgEvent,
              let up = NSEvent.otherEvent(
                  with: .systemDefined,
                  location: .zero,
                  modifierFlags: NSEvent.ModifierFlags(rawValue: 0xb00),
                  timestamp: 0,
                  windowNumber: 0,
                  context: nil,
                  subtype: 8,
                  data1: keyUpData,
                  data2: -1
              )?.cgEvent else {
            return false
        }
        CommandTiming.current?.mark(.dispatch)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}
