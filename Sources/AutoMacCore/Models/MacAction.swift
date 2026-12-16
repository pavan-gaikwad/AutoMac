import CoreGraphics
import Foundation

public struct NormalizedPoint: Equatable, Hashable, Sendable, Codable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    /// Maps normalized coordinates in [0, 1000] x [0, 1000] (top-left origin)
    /// into macOS global CoreGraphics display coordinates (top-left origin).
    public func toScreenPoint(in displayBounds: CGRect) -> CGPoint {
        let clampedX = min(max(x, 0), 1000)
        let clampedY = min(max(y, 0), 1000)
        let screenX = displayBounds.origin.x + (clampedX / 1000.0) * displayBounds.width
        let screenY = displayBounds.origin.y + (clampedY / 1000.0) * displayBounds.height
        return CGPoint(x: screenX, y: screenY)
    }
}

public struct AgentCursorCue: Equatable, Sendable {
    public enum Style: String, Equatable, Sendable {
        case click
        case clickAndType
        case drag
        case scroll
        case move
    }

    public let targetPoint: CGPoint
    public let secondaryPoint: CGPoint?
    public let label: String
    public let style: Style

    public init(
        targetPoint: CGPoint,
        secondaryPoint: CGPoint? = nil,
        label: String,
        style: Style
    ) {
        self.targetPoint = targetPoint
        self.secondaryPoint = secondaryPoint
        self.label = label
        self.style = style
    }
}

public enum HUDHitGeometry {
    /// Converts a CoreGraphics global screen point (top-left origin on primary display)
    /// into AppKit global screen coordinates (bottom-left origin on primary display)
    /// and returns true if it falls within `panelFrame` expanded by `margin`.
    public static func cgPoint(
        _ cgPoint: CGPoint,
        intersectsAppKitFrame panelFrame: CGRect,
        mainDisplayHeight: CGFloat,
        margin: CGFloat = 36
    ) -> Bool {
        let appKitPoint = CGPoint(x: cgPoint.x, y: mainDisplayHeight - cgPoint.y)
        return panelFrame.insetBy(dx: -margin, dy: -margin).contains(appKitPoint)
    }

    /// Returns true if any CoreGraphics screen point (or drag segment between 2 points)
    /// intersects `panelFrame` (AppKit bottom-left coordinates) expanded by `margin`.
    public static func cgPoints(
        _ points: [CGPoint],
        intersectAppKitFrame panelFrame: CGRect,
        mainDisplayHeight: CGFloat,
        margin: CGFloat = 36
    ) -> Bool {
        guard !points.isEmpty else { return false }
        let expanded = panelFrame.insetBy(dx: -margin, dy: -margin)
        let appKitPoints = points.map { CGPoint(x: $0.x, y: mainDisplayHeight - $0.y) }
        if appKitPoints.contains(where: { expanded.contains($0) }) {
            return true
        }
        if appKitPoints.count == 2 {
            let minX = min(appKitPoints[0].x, appKitPoints[1].x)
            let maxX = max(appKitPoints[0].x, appKitPoints[1].x)
            let minY = min(appKitPoints[0].y, appKitPoints[1].y)
            let maxY = max(appKitPoints[0].y, appKitPoints[1].y)
            let segmentBounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            return expanded.intersects(segmentBounds)
        }
        return false
    }
}

public enum MouseButton: String, Codable, Sendable, CaseIterable {
    case left
    case right
    case center
}

public enum KeyModifier: String, Codable, Sendable, CaseIterable {
    case command
    case shift
    case option
    case control
    case function

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        switch raw {
        case "command", "cmd", "meta", "super":
            self = .command
        case "shift":
            self = .shift
        case "option", "alt", "opt":
            self = .option
        case "control", "ctrl":
            self = .control
        case "function", "fn":
            self = .function
        default:
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown key modifier: \(raw)")
        }
    }
}

public enum MacAction: Equatable, Sendable {
    case shortcut(MacShortcut)
    case click(x: Double, y: Double, button: MouseButton = .left, clickCount: Int = 1, modifiers: [KeyModifier] = [])
    case clickAndType(x: Double, y: Double, text: String, pressReturn: Bool = true, replaceExisting: Bool = false)
    case move(x: Double, y: Double)
    case drag(fromX: Double, fromY: Double, toX: Double, toY: Double)
    case scroll(x: Double, y: Double, deltaX: Int, deltaY: Int)
    case typeText(text: String, replaceExisting: Bool = false)
    case keyPress(key: String, modifiers: [KeyModifier] = [])
    case openApp(name: String)
    case openURL(url: String)
    case runAppleScript(script: String)
    case wait(seconds: Double)
    case done(summary: String)
    case fail(reason: String)

    public var isTerminal: Bool {
        switch self {
        case .done, .fail:
            return true
        default:
            return false
        }
    }

    /// CoreGraphics global screen coordinates touched by pointer actions (click, clickAndType, move, scroll, drag).
    public func pointerScreenPoints(in displayBounds: CGRect) -> [CGPoint] {
        switch self {
        case let .click(x, y, _, _, _),
             let .clickAndType(x, y, _, _, _),
             let .move(x, y),
             let .scroll(x, y, _, _):
            return [NormalizedPoint(x: x, y: y).toScreenPoint(in: displayBounds)]
        case let .drag(fromX, fromY, toX, toY):
            return [
                NormalizedPoint(x: fromX, y: fromY).toScreenPoint(in: displayBounds),
                NormalizedPoint(x: toX, y: toY).toScreenPoint(in: displayBounds)
            ]
        default:
            return []
        }
    }

    /// Builds a visual cursor animation cue for pointer actions so the user can watch the AI cursor glide & click.
    public func cursorCue(in displayBounds: CGRect) -> AgentCursorCue? {
        switch self {
        case let .click(x, y, button, clickCount, modifiers):
            let pt = NormalizedPoint(x: x, y: y).toScreenPoint(in: displayBounds)
            let baseLabel: String = {
                if clickCount >= 3 { return "Triple-click" }
                if clickCount == 2 { return "Double-click" }
                switch button {
                case .right: return "Right-click"
                case .center: return "Middle-click"
                case .left: return "Click"
                }
            }()
            let label = modifiers.isEmpty
                ? baseLabel
                : "\(modifiers.map(\.rawValue.capitalized).joined(separator: "+"))+\(baseLabel)"
            return AgentCursorCue(targetPoint: pt, label: label, style: .click)
        case let .clickAndType(x, y, text, _, replaceExisting):
            let pt = NormalizedPoint(x: x, y: y).toScreenPoint(in: displayBounds)
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = clean.count > 20 ? String(clean.prefix(20)) + "…" : clean
            let verb = replaceExisting ? "Replace with" : "Type"
            return AgentCursorCue(targetPoint: pt, label: "\(verb) \"\(preview)\"", style: .clickAndType)
        case let .drag(fromX, fromY, toX, toY):
            let start = NormalizedPoint(x: fromX, y: fromY).toScreenPoint(in: displayBounds)
            let end = NormalizedPoint(x: toX, y: toY).toScreenPoint(in: displayBounds)
            return AgentCursorCue(targetPoint: start, secondaryPoint: end, label: "Drag", style: .drag)
        case let .scroll(x, y, deltaX, deltaY):
            let pt = NormalizedPoint(x: x, y: y).toScreenPoint(in: displayBounds)
            let label: String = abs(deltaX) > abs(deltaY)
                ? (deltaX < 0 ? "Scroll →" : "Scroll ←")
                : (deltaY < 0 ? "Scroll ↓" : "Scroll ↑")
            return AgentCursorCue(targetPoint: pt, label: label, style: .scroll)
        case let .move(x, y):
            let pt = NormalizedPoint(x: x, y: y).toScreenPoint(in: displayBounds)
            return AgentCursorCue(targetPoint: pt, label: "Move", style: .move)
        default:
            return nil
        }
    }

    public var isPotentiallyDestructive: Bool {
        switch self {
        case .shortcut(let shortcut):
            return shortcut.isPotentiallyDestructive
        case .runAppleScript(let script):
            let lowered = script.lowercased()
            return lowered.contains("do shell script")
                || lowered.contains("delete ")
                || lowered.contains("empty trash")
                || lowered.contains("shut down")
                || lowered.contains("restart")
        case .keyPress(let key, let modifiers):
            let lowered = key.lowercased()
            return modifiers.contains(.command) && (lowered == "backspace" || lowered == "delete" || lowered == "q")
        default:
            return false
        }
    }

    public var symbolName: String {
        switch self {
        case .shortcut(let shortcut): return shortcut.symbolName
        case .click: return "cursorarrow.click"
        case .clickAndType: return "character.cursor.ibeam"
        case .move: return "cursorarrow"
        case .drag: return "hand.draw"
        case .scroll: return "arrow.up.arrow.down"
        case .typeText: return "keyboard"
        case .keyPress: return "command"
        case .openApp: return "app.badge"
        case .openURL: return "safari"
        case .runAppleScript: return "applescript"
        case .wait: return "clock"
        case .done: return "checkmark.circle.fill"
        case .fail: return "exclamationmark.triangle.fill"
        }
    }

    public var humanReadableSummary: String {
        switch self {
        case .shortcut(let shortcut):
            return shortcut.humanReadableSummary
        case let .click(x, y, button, clickCount, modifiers):
            let basePrefix: String = {
                if clickCount >= 3 { return "Triple-click" }
                if clickCount == 2 { return "Double-click" }
                switch button {
                case .right: return "Right-click"
                case .center: return "Middle-click"
                case .left: return "Click"
                }
            }()
            let prefix = modifiers.isEmpty
                ? basePrefix
                : "\(modifiers.map(\.rawValue.capitalized).joined(separator: "+"))+\(basePrefix)"
            return "\(prefix) at (\(Int(x)), \(Int(y)))"
        case let .clickAndType(x, y, text, pressReturn, replaceExisting):
            let preview = text.count > 36 ? String(text.prefix(36)) + "..." : text
            let suffix = pressReturn ? " + Return" : ""
            let verb = replaceExisting ? "replace with" : "type"
            return "Click (\(Int(x)), \(Int(y))) & \(verb) \"\(preview)\"\(suffix)"
        case let .move(x, y):
            return "Move cursor to (\(Int(x)), \(Int(y)))"
        case let .drag(fromX, fromY, toX, toY):
            return "Drag (\(Int(fromX)), \(Int(fromY))) -> (\(Int(toX)), \(Int(toY)))"
        case let .scroll(x, y, deltaX, deltaY):
            return "Scroll (\(deltaX), \(deltaY)) at (\(Int(x)), \(Int(y)))"
        case let .typeText(text, replaceExisting):
            let preview = text.count > 48 ? String(text.prefix(48)) + "..." : text
            return replaceExisting ? "Replace field with \"\(preview)\"" : "Type \"\(preview)\""
        case let .keyPress(key, modifiers):
            if modifiers.isEmpty {
                return "Press \(key)"
            }
            let modText = modifiers.map(\.rawValue.capitalized).joined(separator: "+")
            return "Press \(modText)+\(key)"
        case let .openApp(name):
            return "Open \(name)"
        case let .openURL(url):
            return "Open URL \(url)"
        case let .runAppleScript(script):
            let firstLine = script.split(separator: "\n").first.map(String.init) ?? script
            let preview = firstLine.count > 56 ? String(firstLine.prefix(56)) + "..." : firstLine
            return "AppleScript: \(preview)"
        case let .wait(seconds):
            return String(format: "Wait %.1fs", seconds)
        case let .done(summary):
            return "Done: \(summary)"
        case let .fail(reason):
            return "Stopped: \(reason)"
        }
    }
}

extension MacAction: Codable {
    private enum CodingKeys: String, CodingKey {
        case shortcut
        case type
        case x, y
        case button
        case clickCount = "click_count"
        case fromX = "from_x"
        case fromY = "from_y"
        case toX = "to_x"
        case toY = "to_y"
        case deltaX = "delta_x"
        case deltaY = "delta_y"
        case text
        case pressReturn = "press_return"
        case replaceExisting = "replace_existing"
        case key
        case modifiers
        case name
        case appName = "app_name"
        case url
        case script
        case seconds
        case summary
        case reason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawType = try container.decode(String.self, forKey: .type)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)

        switch rawType {
        case "shortcut":
            let shortcut = try container.decode(MacShortcut.self, forKey: .shortcut)
            self = .shortcut(shortcut)

        case "click", "double_click", "triple_click", "right_click", "middle_click",
             "cmd_click", "command_click", "option_click", "shift_click", "control_click":
            let x = try container.decode(Double.self, forKey: .x)
            let y = try container.decode(Double.self, forKey: .y)
            let defaultButton: MouseButton = switch rawType {
            case "right_click": .right
            case "middle_click": .center
            default: .left
            }
            let defaultCount: Int = switch rawType {
            case "double_click": 2
            case "triple_click": 3
            default: 1
            }
            let defaultModifiers: [KeyModifier] = switch rawType {
            case "cmd_click", "command_click": [.command]
            case "option_click": [.option]
            case "shift_click": [.shift]
            case "control_click": [.control]
            default: []
            }
            let button = try container.decodeIfPresent(MouseButton.self, forKey: .button) ?? defaultButton
            let clickCount = try container.decodeIfPresent(Int.self, forKey: .clickCount) ?? defaultCount
            let modifiers = try container.decodeIfPresent([KeyModifier].self, forKey: .modifiers) ?? defaultModifiers
            self = .click(x: x, y: y, button: button, clickCount: max(1, clickCount), modifiers: modifiers)

        case "click_and_type":
            let x = try container.decode(Double.self, forKey: .x)
            let y = try container.decode(Double.self, forKey: .y)
            let text = try container.decode(String.self, forKey: .text)
            let pressReturn = try container.decodeIfPresent(Bool.self, forKey: .pressReturn) ?? true
            let replaceExisting = try container.decodeIfPresent(Bool.self, forKey: .replaceExisting) ?? false
            self = .clickAndType(x: x, y: y, text: text, pressReturn: pressReturn, replaceExisting: replaceExisting)

        case "move", "move_mouse":
            let x = try container.decode(Double.self, forKey: .x)
            let y = try container.decode(Double.self, forKey: .y)
            self = .move(x: x, y: y)

        case "drag":
            let fromX = try container.decode(Double.self, forKey: .fromX)
            let fromY = try container.decode(Double.self, forKey: .fromY)
            let toX = try container.decode(Double.self, forKey: .toX)
            let toY = try container.decode(Double.self, forKey: .toY)
            self = .drag(fromX: fromX, fromY: fromY, toX: toX, toY: toY)

        case "scroll":
            let x = try container.decodeIfPresent(Double.self, forKey: .x) ?? 500
            let y = try container.decodeIfPresent(Double.self, forKey: .y) ?? 500
            let deltaX = try container.decodeIfPresent(Int.self, forKey: .deltaX) ?? 0
            let deltaY = try container.decodeIfPresent(Int.self, forKey: .deltaY) ?? 0
            self = .scroll(x: x, y: y, deltaX: deltaX, deltaY: deltaY)

        case "type_text", "type":
            let text = try container.decode(String.self, forKey: .text)
            let replaceExisting = try container.decodeIfPresent(Bool.self, forKey: .replaceExisting) ?? false
            self = .typeText(text: text, replaceExisting: replaceExisting)

        case "key_press", "hotkey", "press_key":
            let key = try container.decode(String.self, forKey: .key)
            let modifiers = try container.decodeIfPresent([KeyModifier].self, forKey: .modifiers) ?? []
            self = .keyPress(key: key, modifiers: modifiers)

        case "open_app", "launch_app":
            if let name = try container.decodeIfPresent(String.self, forKey: .name) {
                self = .openApp(name: name)
            } else {
                let appName = try container.decode(String.self, forKey: .appName)
                self = .openApp(name: appName)
            }

        case "open_url":
            let url = try container.decode(String.self, forKey: .url)
            self = .openURL(url: url)

        case "run_applescript", "applescript":
            let script = try container.decode(String.self, forKey: .script)
            self = .runAppleScript(script: script)

        case "wait", "sleep":
            let seconds = try container.decodeIfPresent(Double.self, forKey: .seconds) ?? 1.0
            self = .wait(seconds: min(max(seconds, 0.1), 15.0))

        case "done", "complete", "finish":
            let summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? "Completed."
            self = .done(summary: summary)

        case "fail", "error", "abort":
            let reason = try container.decodeIfPresent(String.self, forKey: .reason)
                ?? container.decodeIfPresent(String.self, forKey: .summary)
                ?? "Unable to complete request."
            self = .fail(reason: reason)

        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unsupported action type: \(rawType)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .shortcut(let shortcut):
            try container.encode("shortcut", forKey: .type)
            try container.encode(shortcut, forKey: .shortcut)
        case let .click(x, y, button, clickCount, modifiers):
            try container.encode("click", forKey: .type)
            try container.encode(x, forKey: .x)
            try container.encode(y, forKey: .y)
            try container.encode(button, forKey: .button)
            try container.encode(clickCount, forKey: .clickCount)
            if !modifiers.isEmpty {
                try container.encode(modifiers, forKey: .modifiers)
            }
        case let .clickAndType(x, y, text, pressReturn, replaceExisting):
            try container.encode("click_and_type", forKey: .type)
            try container.encode(x, forKey: .x)
            try container.encode(y, forKey: .y)
            try container.encode(text, forKey: .text)
            try container.encode(pressReturn, forKey: .pressReturn)
            if replaceExisting {
                try container.encode(replaceExisting, forKey: .replaceExisting)
            }
        case let .move(x, y):
            try container.encode("move", forKey: .type)
            try container.encode(x, forKey: .x)
            try container.encode(y, forKey: .y)
        case let .drag(fromX, fromY, toX, toY):
            try container.encode("drag", forKey: .type)
            try container.encode(fromX, forKey: .fromX)
            try container.encode(fromY, forKey: .fromY)
            try container.encode(toX, forKey: .toX)
            try container.encode(toY, forKey: .toY)
        case let .scroll(x, y, deltaX, deltaY):
            try container.encode("scroll", forKey: .type)
            try container.encode(x, forKey: .x)
            try container.encode(y, forKey: .y)
            try container.encode(deltaX, forKey: .deltaX)
            try container.encode(deltaY, forKey: .deltaY)
        case let .typeText(text, replaceExisting):
            try container.encode("type_text", forKey: .type)
            try container.encode(text, forKey: .text)
            if replaceExisting {
                try container.encode(replaceExisting, forKey: .replaceExisting)
            }
        case let .keyPress(key, modifiers):
            try container.encode("key_press", forKey: .type)
            try container.encode(key, forKey: .key)
            try container.encode(modifiers, forKey: .modifiers)
        case let .openApp(name):
            try container.encode("open_app", forKey: .type)
            try container.encode(name, forKey: .name)
        case let .openURL(url):
            try container.encode("open_url", forKey: .type)
            try container.encode(url, forKey: .url)
        case let .runAppleScript(script):
            try container.encode("run_applescript", forKey: .type)
            try container.encode(script, forKey: .script)
        case let .wait(seconds):
            try container.encode("wait", forKey: .type)
            try container.encode(seconds, forKey: .seconds)
        case let .done(summary):
            try container.encode("done", forKey: .type)
            try container.encode(summary, forKey: .summary)
        case let .fail(reason):
            try container.encode("fail", forKey: .type)
            try container.encode(reason, forKey: .reason)
        }
    }
}
