import CoreGraphics
import Foundation

public enum DecisionStatus: String, Codable, Sendable {
    case `continue`
    case done
    case needConfirmation = "need_confirmation"
    case error
}

public struct AgentDecision: Codable, Equatable, Sendable {
    public let thought: String
    public let status: DecisionStatus
    public let spokenResponse: String?
    public let action: MacAction
    public let confidence: Double?
    public let costUSD: Double?
    public let servingProvider: String?
    public let predictedBox: CGRect?

    enum CodingKeys: String, CodingKey {
        case thought
        case status
        case spokenResponse = "spoken_response"
        case action
        case confidence
        case costUSD = "cost_usd"
        case servingProvider = "serving_provider"
        case predictedBox = "predicted_box"
    }

    public init(
        thought: String,
        status: DecisionStatus,
        spokenResponse: String? = nil,
        action: MacAction,
        confidence: Double? = nil,
        costUSD: Double? = nil,
        servingProvider: String? = nil,
        predictedBox: CGRect? = nil
    ) {
        self.thought = thought
        self.status = status
        self.spokenResponse = spokenResponse
        self.action = action
        self.confidence = confidence
        self.costUSD = costUSD
        self.servingProvider = servingProvider
        self.predictedBox = predictedBox
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.thought = try container.decode(String.self, forKey: .thought)
        self.status = try container.decode(DecisionStatus.self, forKey: .status)
        self.spokenResponse = try container.decodeIfPresent(String.self, forKey: .spokenResponse)
        self.action = try container.decode(MacAction.self, forKey: .action)
        self.confidence = try container.decodeIfPresent(Double.self, forKey: .confidence)
        self.costUSD = try container.decodeIfPresent(Double.self, forKey: .costUSD)
        self.servingProvider = try container.decodeIfPresent(String.self, forKey: .servingProvider)
        self.predictedBox = try container.decodeIfPresent(CGRect.self, forKey: .predictedBox)
    }
}

public enum UIElementSource: String, Equatable, Hashable, Sendable {
    case accessibilityWeb
    case accessibilityNative
    case visionOCR
}

public struct UIElementTarget: Equatable, Hashable, Sendable {
    public let index: Int
    public let role: String
    public let label: String
    public let normalizedCenter: NormalizedPoint
    public let normalizedRect: CGRect
    public let source: UIElementSource
    public let isTextInput: Bool

    public init(
        index: Int,
        role: String,
        label: String,
        normalizedCenter: NormalizedPoint,
        normalizedRect: CGRect = .zero,
        source: UIElementSource = .accessibilityNative,
        isTextInput: Bool = false
    ) {
        self.index = index
        self.role = role
        self.label = label
        self.normalizedCenter = normalizedCenter
        self.normalizedRect = normalizedRect
        self.source = source
        self.isTextInput = isTextInput
    }

    public var shortRoleName: String {
        if source == .visionOCR {
            return "Text"
        }
        return role
            .replacingOccurrences(of: "AX", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var promptDescription: String {
        let pos = Self.regionName(for: normalizedCenter)
        if label.isEmpty {
            return "Click [\(index)] \(shortRoleName) (\(pos))"
        }
        return "Click [\(index)] \(shortRoleName) \"\(label)\" (\(pos))"
    }

    private static func regionName(for point: NormalizedPoint) -> String {
        let vertical = point.y < 333 ? "top" : (point.y > 666 ? "bottom" : "middle")
        let horizontal = point.x < 333 ? "left" : (point.x > 666 ? "right" : "center")
        return "\(vertical)-\(horizontal)"
    }
}

public struct ScreenClickabilityMap: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let role: String
        public let label: String
        public let normalizedCenter: NormalizedPoint
        public let isClickable: Bool

        public init(role: String, label: String, normalizedCenter: NormalizedPoint, isClickable: Bool) {
            self.role = role
            self.label = label
            self.normalizedCenter = normalizedCenter
            self.isClickable = isClickable
        }

        public var shortRole: String {
            role.replacingOccurrences(of: "AX", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public let clickable: [Entry]
    public let nonClickable: [Entry]

    public init(clickable: [Entry] = [], nonClickable: [Entry] = []) {
        self.clickable = clickable
        self.nonClickable = nonClickable
    }

    public var isEmpty: Bool {
        clickable.isEmpty && nonClickable.isEmpty
    }
}

public struct ScreenContext: @unchecked Sendable {
    public let imageData: Data
    public let cleanImageData: Data?
    /// Optional native-resolution (e.g. 2x Retina) CGImage kept in memory for razor-sharp Pass-2 zoom crops
    /// on dense UIs (Calendar grids, toolbars, spreadsheets) without upscaling a compressed JPEG.
    public let nativeImage: CGImage?
    public let mimeType: String
    public let displayBounds: CGRect
    public let imageWidth: Int
    public let imageHeight: Int
    public let frontmostAppName: String?
    public let frontmostAppBundleID: String?
    public let visibleWindows: [String]
    public let uiElements: [UIElementTarget]
    public let systemSnapshot: MacSystemSnapshot?
    public let focusedTextInputLabel: String?
    /// Verified clickable vs. non-clickable static elements from macOS Accessibility (`AXPress` / role inspection).
    public let clickabilityMap: ScreenClickabilityMap?
    /// Goal-relevant native Menu Bar commands (`AXMenuBar`) for the frontmost macOS app.
    public let menuBarItems: [MenuBarItem]

    public init(
        imageData: Data,
        cleanImageData: Data? = nil,
        nativeImage: CGImage? = nil,
        mimeType: String = "image/jpeg",
        displayBounds: CGRect,
        imageWidth: Int,
        imageHeight: Int,
        frontmostAppName: String? = nil,
        frontmostAppBundleID: String? = nil,
        visibleWindows: [String] = [],
        uiElements: [UIElementTarget] = [],
        systemSnapshot: MacSystemSnapshot? = nil,
        focusedTextInputLabel: String? = nil,
        clickabilityMap: ScreenClickabilityMap? = nil,
        menuBarItems: [MenuBarItem] = []
    ) {
        self.imageData = imageData
        self.cleanImageData = cleanImageData
        self.nativeImage = nativeImage
        self.mimeType = mimeType
        self.displayBounds = displayBounds
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.frontmostAppName = frontmostAppName
        self.frontmostAppBundleID = frontmostAppBundleID
        self.visibleWindows = visibleWindows
        self.uiElements = uiElements
        self.systemSnapshot = systemSnapshot
        self.focusedTextInputLabel = focusedTextInputLabel
        self.clickabilityMap = clickabilityMap
        self.menuBarItems = menuBarItems
    }
}

public struct ActionExecutionResult: Equatable, Sendable {
    public let succeeded: Bool
    public let message: String
    public let output: String?

    public init(succeeded: Bool, message: String, output: String? = nil) {
        self.succeeded = succeeded
        self.message = message
        self.output = output
    }
}

public enum StepStatus: String, Equatable, Sendable {
    case awaitingConfirmation
    case executing
    case succeeded
    case denied
    case failed
}

public struct AgentStepRecord: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let stepNumber: Int
    public let timestamp: Date
    public let thought: String
    public let action: MacAction
    public var status: StepStatus
    public var result: ActionExecutionResult?
    public let modelName: String?
    public let decisionLatencyMs: Int?
    public let confidence: Double?
    public let costUSD: Double?
    public var verified: Bool?
    public var verificationNote: String?

    public init(
        id: UUID = UUID(),
        stepNumber: Int,
        timestamp: Date = Date(),
        thought: String,
        action: MacAction,
        status: StepStatus = .executing,
        result: ActionExecutionResult? = nil,
        modelName: String? = nil,
        decisionLatencyMs: Int? = nil,
        confidence: Double? = nil,
        costUSD: Double? = nil,
        verified: Bool? = nil,
        verificationNote: String? = nil
    ) {
        self.id = id
        self.stepNumber = stepNumber
        self.timestamp = timestamp
        self.thought = thought
        self.action = action
        self.status = status
        self.result = result
        self.modelName = modelName
        self.decisionLatencyMs = decisionLatencyMs
        self.confidence = confidence
        self.costUSD = costUSD
        self.verified = verified
        self.verificationNote = verificationNote
    }
}

public struct DecisionRequest: Sendable {
    public let goal: String
    public let stepNumber: Int
    public let maxSteps: Int
    public let screen: ScreenContext
    public let history: [AgentStepRecord]
    /// Optional focused visual sub-goal (e.g. "Click the first non-sponsored search result" after a local search,
    /// or a navigation hint returned by the screen reader).
    public let visualFocusHint: String?
    public let extractedPayload: ExtractedTextPayload?
    public let conversationHistory: [ConversationTurn]

    public init(
        goal: String,
        stepNumber: Int,
        maxSteps: Int,
        screen: ScreenContext,
        history: [AgentStepRecord],
        visualFocusHint: String? = nil,
        extractedPayload: ExtractedTextPayload? = nil,
        conversationHistory: [ConversationTurn] = []
    ) {
        self.goal = goal
        self.stepNumber = stepNumber
        self.maxSteps = maxSteps
        self.screen = screen
        self.history = history
        self.visualFocusHint = visualFocusHint
        self.extractedPayload = extractedPayload
        self.conversationHistory = conversationHistory
    }
}

public enum ModelProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case openRouter = "openrouter"

    public var id: String { rawValue }

    public var displayName: String {
        "OpenRouter Decisions"
    }

    public var defaultModel: String {
        "~typesafe/jev-latest"
    }

    public var suggestedModels: [String] {
        [
            "~typesafe/jev-latest",
            "google/gemini-decision-1",
            "openai/gpt-6-luna-decisions",
            "microsoft/microsoft-decision-1.1",
            "cloudflare/clef-2",
            "liquid/d1.3-ultra",
            "perplexity/pplx-decider-v1.3:free",
            "perplexity/pplx-decider-flash-v1.3:free"
        ]
    }

    public var environmentVariableName: String {
        "OPENROUTER_API_KEY"
    }

    public var keychainAccount: String {
        "api_key_\(rawValue)"
    }
}

public enum VoiceActivationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case alwaysListening
    case pushToTalk
    case toggle

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .alwaysListening: return "Always Listening (Ambient HUD)"
        case .pushToTalk: return "Push-to-Talk (Hold Hotkey)"
        case .toggle: return "Toggle (Press to Start / Stop)"
        }
    }
}

public enum HotkeyPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case optionSpace
    case controlSpace
    case commandShiftSpace

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .optionSpace: return "⌥ Space (Option + Space)"
        case .controlSpace: return "⌃ Space (Control + Space)"
        case .commandShiftSpace: return "⌘⇧ Space (Command + Shift + Space)"
        }
    }
}

public enum AgentRunPhase: Equatable, Sendable {
    case idle
    case listening
    case capturingScreen
    case deciding(step: Int)
    case awaitingConfirmation(action: MacAction, thought: String)
    case executing(action: MacAction)
    case verifying(action: MacAction)
    case completed(summary: String)
    case failed(message: String)

    public var isActive: Bool {
        switch self {
        case .listening, .capturingScreen, .deciding, .awaitingConfirmation, .executing, .verifying:
            return true
        case .idle, .completed, .failed:
            return false
        }
    }

    public var statusLabel: String {
        switch self {
        case .idle: return "Ready"
        case .listening: return "Listening..."
        case .capturingScreen: return "Capturing screen..."
        case .deciding(let step): return "Thinking (Step \(step))..."
        case .awaitingConfirmation: return "Confirmation required"
        case .executing(let action): return action.humanReadableSummary
        case .verifying(let action): return "Verifying: \(action.humanReadableSummary)"
        case .completed(let summary): return summary
        case .failed(let message): return message
        }
    }
}
