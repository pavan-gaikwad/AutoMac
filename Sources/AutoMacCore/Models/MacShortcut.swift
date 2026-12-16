import Foundation

/// High-level deterministic macOS Shortcut / Macro vocabulary.
/// Executed directly via native macOS APIs (URLs, NSWorkspace, AppleScript, focused shortcuts)
/// for ~10x speed and reliability before falling back to visual UI clicking.
public enum MacShortcut: Equatable, Codable, Sendable {
    case activate(AppTarget)
    case navigate(url: String, browser: AppTarget, search: Bool)
    case openApp(name: String)
    case quitApp(name: String)
    case finderFindApp(query: String)
    case openURL(url: String)
    case webSearch(query: String)
    case siteSearch(site: String, query: String)
    case browserTab(operation: BrowserTabOp)
    case switchTab(browser: String? = nil, query: String? = nil, tabIndex: Int? = nil, onlyPlaying: Bool = false)
    case windowControl(operation: WindowControlOp)
    case systemControl(operation: SystemControlOp, value: Int? = nil)
    case youtubePlayback(YouTubeIntent)
    case mediaControl(operation: MediaControlOp)
    case openSettingsPane(pane: String)
    case openFolder(folder: String)
    case gesture(MacGestureOp)
    case menuBarAction(path: [String], appName: String? = nil)
    case nativeTool(NativeMacTool)

    public enum BrowserTabOp: String, Codable, Sendable, CaseIterable {
        case new
        case close
        case reopen
        case next
        case previous
        case reload
        case back
        case forward
        case focusAddressBar = "focus_address_bar"
        case find
        case incognito
    }

    public enum WindowControlOp: String, Codable, Sendable, CaseIterable {
        case minimize
        case closeWindow = "close_window"
        case newWindow = "new_window"
        case hideApp = "hide_app"
        case quitApp = "quit_app"
        case fullscreen
        case tileLeft = "tile_left"
        case tileRight = "tile_right"
        case maximize
    }

    public enum SystemControlOp: String, Codable, Sendable, CaseIterable {
        case volumeUp = "volume_up"
        case volumeDown = "volume_down"
        case volumeSet = "volume_set"
        case muteToggle = "mute_toggle"
        case darkModeOn = "dark_mode_on"
        case darkModeOff = "dark_mode_off"
        case darkModeToggle = "dark_mode_toggle"
        case spotlight
        case lockScreen = "lock_screen"
    }

    public enum MediaControlOp: String, Codable, Sendable, CaseIterable {
        case playPause = "play_pause"
        case nextTrack = "next_track"
        case previousTrack = "previous_track"
    }

    /// Standard macOS trackpad, workspace, zoom, scrolling, and quick-editing gestures.
    public enum MacGestureOp: String, Codable, Sendable, CaseIterable {
        // Trackpad & Spaces gestures
        case missionControl = "mission_control"
        case appExpose = "app_expose"
        case showDesktop = "show_desktop"
        case spaceLeft = "space_left"
        case spaceRight = "space_right"
        case switchApp = "switch_app"
        case cycleWindow = "cycle_window"

        // Pinch / Zoom gestures
        case zoomIn = "zoom_in"
        case zoomOut = "zoom_out"
        case zoomReset = "zoom_reset"

        // Scroll & page navigation gestures
        case scrollDown = "scroll_down"
        case scrollUp = "scroll_up"
        case scrollLeft = "scroll_left"
        case scrollRight = "scroll_right"
        case pageDown = "page_down"
        case pageUp = "page_up"
        case scrollToTop = "scroll_to_top"
        case scrollToBottom = "scroll_to_bottom"

        // Standard Mac edit & quick interaction gestures
        case copy
        case paste
        case cut
        case undo
        case redo
        case selectAll = "select_all"
        case save
        case quickLook = "quick_look"
        case lookUp = "look_up"
        case screenshotFull = "screenshot_full"
        case screenshotSelection = "screenshot_selection"
        case exitFullScreen = "exit_full_screen"
    }

    var verifiesDuringExecution: Bool {
        switch self {
        case .youtubePlayback, .quitApp, .systemControl(.volumeSet, _): return true
        default: return false
        }
    }

    public var isPotentiallyDestructive: Bool {
        switch self {
        case .windowControl(.quitApp), .systemControl(.lockScreen, _):
            return true
        case .nativeTool(let tool):
            return tool.isPotentiallyDestructive
        default:
            return false
        }
    }

    /// True if this shortcut is expected to visibly alter pixels or active window/tab state.
    public var expectsVisualChange: Bool {
        switch self {
        case .quitApp,
             .systemControl(.volumeUp, _),
             .systemControl(.volumeDown, _),
             .systemControl(.volumeSet, _),
             .systemControl(.muteToggle, _),
             .mediaControl,
             .gesture(.copy),
             .gesture(.save),
             .gesture(.screenshotFull):
            return false
        case .nativeTool(let tool):
            return tool.expectsVisualChange
        default:
            return true
        }
    }

    public var symbolName: String {
        switch self {
        case .openApp, .activate: return "app.badge"
        case .quitApp: return "xmark.app.fill"
        case .finderFindApp: return "magnifyingglass.circle"
        case .openURL, .navigate: return "safari"
        case .webSearch, .siteSearch: return "magnifyingglass.circle.fill"
        case .browserTab: return "macwindow.on.rectangle"
        case .switchTab: return "rectangle.stack"
        case .windowControl: return "rectangle.split.2x1"
        case .systemControl: return "slider.horizontal.3"
        case .youtubePlayback, .mediaControl: return "play.circle.fill"
        case .openSettingsPane: return "gear"
        case .openFolder: return "folder.fill"
        case .gesture(let op):
            switch op {
            case .missionControl, .appExpose, .showDesktop, .spaceLeft, .spaceRight, .switchApp, .cycleWindow:
                return "rectangle.3.group"
            case .zoomIn: return "plus.magnifyingglass"
            case .zoomOut: return "minus.magnifyingglass"
            case .zoomReset: return "1.magnifyingglass"
            case .scrollDown, .scrollUp, .pageDown, .pageUp, .scrollToTop, .scrollToBottom:
                return "arrow.up.arrow.down"
            case .scrollLeft, .scrollRight:
                return "arrow.left.arrow.right"
            case .copy, .paste, .cut: return "doc.on.clipboard"
            case .undo: return "arrow.uturn.backward"
            case .redo: return "arrow.uturn.forward"
            case .selectAll: return "selection.pin.in.out"
            case .save: return "square.and.arrow.down"
            case .quickLook, .lookUp: return "eye"
            case .screenshotFull, .screenshotSelection: return "camera.viewfinder"
            case .exitFullScreen: return "arrow.down.right.and.arrow.up.left"
            }
        case .menuBarAction:
            return "menubar.rectangle"
        case .nativeTool(let tool):
            return tool.symbolName
        }
    }

    public var humanReadableSummary: String {
        switch self {
        case .activate(let target): return "Open \(target.name)"
        case .navigate(let url, let browser, _): return "Open \(url) in \(browser.name)"
        case .openApp(let name):
            return "Shortcut: Open \(name)"
        case .quitApp(let name):
            return "Shortcut: Quit \(name)"
        case .finderFindApp(let query):
            return "Finder fallback: Find \"\(query)\""
        case .openURL(let url):
            return "Shortcut: Open \(url)"
        case .webSearch(let query):
            return "Shortcut: Google \"\(query)\""
        case let .siteSearch(site, query):
            return "Shortcut: Search \(site.capitalized) for \"\(query)\""
        case .browserTab(let op):
            return "Shortcut: Browser tab (\(op.rawValue.replacingOccurrences(of: "_", with: " ")))"
        case let .switchTab(browser, query, tabIndex, onlyPlaying):
            let browserSuffix = browser.map { " in \($0)" } ?? ""
            if onlyPlaying {
                return "Switch to playing tab\(browserSuffix)"
            }
            if let query, !query.isEmpty {
                return "Switch to \"\(query)\" tab\(browserSuffix)"
            }
            if let tabIndex {
                return "Switch to tab \(tabIndex)\(browserSuffix)"
            }
            return "Switch browser tab\(browserSuffix)"
        case .windowControl(let op):
            return "Shortcut: Window (\(op.rawValue.replacingOccurrences(of: "_", with: " ")))"
        case let .systemControl(op, val):
            let suffix = val.map { " (\($0)%)" } ?? ""
            return "Shortcut: System \(op.rawValue.replacingOccurrences(of: "_", with: " "))\(suffix)"
        case .youtubePlayback(let intent): return intent.description
        case .mediaControl(let op):
            return "Shortcut: Media \(op.rawValue.replacingOccurrences(of: "_", with: " "))"
        case .openSettingsPane(let pane):
            let title = ShortcutCatalog.panes.first { $0.key == pane }?.title ?? pane
            return "Open \(title) settings"
        case .openFolder(let folder):
            return "Shortcut: Open folder \(folder)"
        case .gesture(let op):
            return "Gesture: \(op.rawValue.replacingOccurrences(of: "_", with: " "))"
        case let .menuBarAction(path, _):
            return "Menu: \(path.joined(separator: " > "))"
        case .nativeTool(let tool):
            return tool.humanReadableSummary
        }
    }

    /// Resolves a direct search URL for popular websites (`youtube`, `github`, `reddit`, `amazon`, etc.).
    /// When `preferredHost` is supplied (e.g. `www.amazon.in`), regional hosts are preserved for that site.
    public static func buildSiteSearchURL(site: String, query: String, preferredHost: String? = nil) -> String {
        let encoded = encodeQuery(query)
        let normalizedSite = site.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        switch normalizedSite {
        case "google": return "https://www.google.com/search?q=\(encoded)"
        case "youtube", "yt":
            return "https://www.youtube.com/results?search_query=\(encoded)"
        case "github", "gh":
            return "https://github.com/search?q=\(encoded)"
        case "reddit":
            return "https://www.reddit.com/search/?q=\(encoded)"
        case "amazon":
            let amazonHost: String = {
                if let host = preferredHost?.lowercased(), host.contains("amazon.") {
                    return host
                }
                return "www.amazon.com"
            }()
            return "https://\(amazonHost)/s?k=\(encoded)"
        case "wikipedia", "wiki":
            return "https://en.wikipedia.org/w/index.php?search=\(encoded)"
        case "maps", "google_maps", "google maps":
            return "https://www.google.com/maps/search/\(encoded)"
        case "gmail", "mail":
            return "https://mail.google.com/mail/u/0/#search/\(encoded)"
        case "x", "twitter":
            return "https://x.com/search?q=\(encoded)"
        case "linkedin":
            return "https://www.linkedin.com/search/results/all/?keywords=\(encoded)"
        case "stackoverflow", "stack overflow":
            return "https://stackoverflow.com/search?q=\(encoded)"
        case "perplexity":
            return "https://www.perplexity.ai/search?q=\(encoded)"
        case "chatgpt":
            return "https://chatgpt.com/?q=\(encoded)"
        default:
            let fallbackQuery = encodeQuery("\(site) \(query)")
            return "https://www.google.com/search?q=\(fallbackQuery)"
        }
    }

    static func encodeQuery(_ query: String) -> String {
        query.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
    }

    public static func settingsPaneURL(for pane: String) -> String {
        let normalized = pane.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        switch normalized {
        case "wifi", "wi-fi":
            return "x-apple.systempreferences:com.apple.wifi-settings-extension"
        case "bluetooth":
            return "x-apple.systempreferences:com.apple.BluetoothSettings"
        case "sound", "audio":
            return "x-apple.systempreferences:com.apple.Sound-Settings.extension"
        case "display", "displays", "screen":
            return "x-apple.systempreferences:com.apple.Displays-Settings.extension"
        case "battery", "power":
            return "x-apple.systempreferences:com.apple.Battery-Settings.extension"
        case "appearance", "dark_mode":
            return "x-apple.systempreferences:com.apple.Appearance-Settings.extension"
        case "accessibility":
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case "screen_recording":
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case "privacy", "security":
            return "x-apple.systempreferences:com.apple.preference.security"
        case "keyboard":
            return "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
        case "notifications":
            return "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        case "network":
            return "x-apple.systempreferences:com.apple.Network-Settings.extension"
        default:
            return "x-apple.systempreferences:com.apple.systempreferences.GeneralSettings"
        }
    }
}
