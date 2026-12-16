import Foundation

/// High-level OS action categories chosen by the text-only Fast OS Lane Decision Model (~250-400ms, zero screenshot!).
public enum FastOSActionKind: String, Codable, Sendable, CaseIterable {
    case openApp = "open_app"
    case closeApp = "close_app"
    case pauseMedia = "pause_media"
    case resumeMedia = "resume_media"
    case switchTab = "switch_tab"
    case closeTab = "close_tab"
    case searchWebOrSite = "search_web_or_site"
    case visualInteract = "visual_interact"
    case answerFromScreen = "answer_from_screen"
    case finderFindApp = "finder_find_app"
    case done = "done"
}

public struct FastOSDecision: Equatable, Sendable {
    public let actionKind: FastOSActionKind
    public let confidence: Double
    public let needsTextPayloadProbability: Double
    public let moreStepsRemainingProbability: Double
    public let targetApp: String?
    public let targetTab: BrowserTabInfo?
    public let latencyMs: Int
    public let costUSD: Double?
    public let modelName: String

    public var needsTextPayload: Bool { needsTextPayloadProbability >= 0.55 }
    public var moreStepsRemaining: Bool { moreStepsRemainingProbability >= 0.50 }

    public init(
        actionKind: FastOSActionKind,
        confidence: Double,
        needsTextPayloadProbability: Double = 0.0,
        moreStepsRemainingProbability: Double = 0.0,
        targetApp: String? = nil,
        targetTab: BrowserTabInfo? = nil,
        latencyMs: Int = 0,
        costUSD: Double? = nil,
        modelName: String = ""
    ) {
        self.actionKind = actionKind
        self.confidence = confidence
        self.needsTextPayloadProbability = needsTextPayloadProbability
        self.moreStepsRemainingProbability = moreStepsRemainingProbability
        self.targetApp = targetApp
        self.targetTab = targetTab
        self.latencyMs = latencyMs
        self.costUSD = costUSD
        self.modelName = modelName
    }
}

public struct FastOSRequest: Sendable {
    public let transcript: String
    public let snapshot: MacSystemSnapshot
    public let history: [AgentStepRecord]
    public let conversationHistory: [ConversationTurn]

    public init(
        transcript: String,
        snapshot: MacSystemSnapshot,
        history: [AgentStepRecord] = [],
        conversationHistory: [ConversationTurn] = []
    ) {
        self.transcript = transcript
        self.snapshot = snapshot
        self.history = history
        self.conversationHistory = conversationHistory
    }
}

public protocol FastOSDeciding: Sendable {
    var modelName: String { get }
    func decide(_ request: FastOSRequest) async throws -> FastOSDecision
}

/// Text-only factored multi-question Decision Model engine for the Fast OS Lane.
/// Evaluates `action_kind`, `target_app`, `target_tab`, `needs_text_payload`, and `more_steps_remaining`
/// in ONE single `/api/v1/decisions` forward pass without taking a screenshot.
public struct OpenRouterFastOSDecider: FastOSDeciding {
    public let modelName: String
    private let apiKey: String
    private let httpClient: HTTPClientProtocol
    private let baseURL: URL

    public init(
        apiKey: String,
        modelName: String,
        httpClient: HTTPClientProtocol = URLSessionHTTPClient.shared,
        baseURL: URL = URL(string: "https://openrouter.ai/api")!
    ) {
        self.apiKey = apiKey
        self.modelName = modelName
        self.httpClient = httpClient
        self.baseURL = baseURL
    }

    public func decide(_ request: FastOSRequest) async throws -> FastOSDecision {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw DecisionProviderError.missingAPIKey(.openRouter)
        }

        let start = Date()
        let (appKeyMap, appCriteria) = Self.buildAppCriteria(from: request.snapshot, history: request.history)
        let (tabKeyMap, tabCriteria) = Self.buildTabCriteria(from: request.snapshot)
        let actionCriteria = Self.buildActionKindCriteria(
            hasHistory: !request.history.isEmpty,
            hasAudio: !request.snapshot.mediaStatus.isEmpty || request.snapshot.browserTabs.contains(where: { $0.mediaStatus == .playing }),
            hasTabs: !request.snapshot.browserTabs.isEmpty
        )

        var questions: [String: DecisionQuestionPayload] = [
            "action_kind": .choice(
                instructions: "Select the single best next action category for the user's voice command, checking ACTIONS ALREADY TAKEN so you never repeat finished steps. Pick visual_interact when we need to see the screen to click/type inside an already-open app.",
                criteria: actionCriteria
            ),
            "needs_text_payload": .noul(
                instructions: "Does the next step (or upcoming step in the user's request) require typing or searching a specific query, song/music/video name, URL, or message spoken by the user?"
            ),
            "more_steps_remaining": .noul(
                instructions: "After executing this single next action, will there still be another unfinished part of the user's request remaining?"
            )
        ]

        if !appCriteria.isEmpty {
            questions["target_app"] = .choice(
                instructions: "If action_kind is open_app or close_app, pick the exact macOS app the user means from this list (otherwise pick none).",
                criteria: appCriteria
            )
        }

        if !tabCriteria.isEmpty {
            questions["target_tab"] = .choice(
                instructions: "If action_kind is switch_tab, pick the exact open browser tab the user means (otherwise pick none).",
                criteria: tabCriteria
            )
        }

        let stateText = Self.buildStateText(for: request)
        let payload = OpenRouterDecisionsRequest(
            model: modelName,
            state: [.text(stateText)],
            questions: questions
        )

        var urlRequest = URLRequest(url: baseURL.appendingPathComponent("v1/decisions"), timeoutInterval: 15.0)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("https://github.com/automac-app/automac", forHTTPHeaderField: "HTTP-Referer")
        urlRequest.setValue("AutoMac", forHTTPHeaderField: "X-Title")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        urlRequest.httpBody = try encoder.encode(payload)

        let (data, response) = try await CommandTiming.$role.withValue(.decision) {
            try await httpClient.data(for: urlRequest)
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? "<binary>"
            throw DecisionProviderError.httpError(statusCode: http.statusCode, body: body)
        }

        let decoded = try JSONDecoder().decode(OpenRouterDecisionsResponse.self, from: data)
        let latencyMs = Int(Date().timeIntervalSince(start) * 1000)

        let rawKind = decoded.answers["action_kind"]?.winningChoice ?? FastOSActionKind.visualInteract.rawValue
        let actionKind = FastOSActionKind(rawValue: rawKind) ?? .visualInteract
        let kindConf = decoded.answers["action_kind"]?.confidence ?? 0.5
        let needsTextProb = decoded.answers["needs_text_payload"]?.noul ?? 0.0
        let moreStepsProb = decoded.answers["more_steps_remaining"]?.noul ?? 0.0

        let chosenAppKey = decoded.answers["target_app"]?.winningChoice
        let targetApp = chosenAppKey.flatMap { appKeyMap[$0] }

        let chosenTabKey = decoded.answers["target_tab"]?.winningChoice
        let targetTab = chosenTabKey.flatMap { tabKeyMap[$0] }

        return FastOSDecision(
            actionKind: actionKind,
            confidence: kindConf,
            needsTextPayloadProbability: needsTextProb,
            moreStepsRemainingProbability: moreStepsProb,
            targetApp: targetApp,
            targetTab: targetTab,
            latencyMs: latencyMs,
            costUSD: decoded.usage?.cost,
            modelName: modelName
        )
    }

    /// Maps a FastOSDecision into a deterministic native `MacAction` (nil if visual/search/terminal).
    public static func resolveAction(from decision: FastOSDecision, fallbackAppQuery: String?) -> MacAction? {
        switch decision.actionKind {
        case .openApp:
            guard let app = decision.targetApp, !app.isEmpty else { return nil }
            return .openApp(name: app)
        case .closeApp:
            guard let app = decision.targetApp, !app.isEmpty else { return nil }
            return .shortcut(.quitApp(name: app))
        case .pauseMedia:
            return .shortcut(.youtubePlayback(YouTubeIntent(pause: true, explicit: true)))
        case .resumeMedia:
            return .shortcut(.youtubePlayback(YouTubeIntent(pause: false, explicit: true)))
        case .switchTab:
            guard let tab = decision.targetTab else { return nil }
            return .shortcut(.switchTab(
                browser: tab.browserName,
                query: tab.title,
                tabIndex: tab.tabIndex,
                onlyPlaying: tab.mediaStatus == .playing
            ))
        case .closeTab:
            return .shortcut(.browserTab(operation: .close))
        case .finderFindApp:
            let q = decision.targetApp ?? fallbackAppQuery ?? ""
            guard !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return .shortcut(.finderFindApp(query: q))
        case .searchWebOrSite, .visualInteract, .answerFromScreen, .done:
            return nil
        }
    }

    // MARK: - Factored Criteria Builders (Unit-Testable)

    public static func buildStateText(for request: FastOSRequest) -> String {
        var lines: [String] = []
        lines.append("USER VOICE GOAL: \"\(request.transcript)\"")
        if let convBlock = ConversationMemory.formattedContextBlock(from: request.conversationHistory, maxTurns: 6) {
            lines.append(convBlock)
        }
        lines.append(request.snapshot.decisionModelContextBlock)

        if request.history.isEmpty {
            lines.append("ACTIONS ALREADY TAKEN: None yet.")
        } else {
            let summary = request.history.suffix(6).map { step -> String in
                let status = step.status == .succeeded ? "OK" : "FAILED"
                let detail = step.verificationNote ?? step.result?.message ?? ""
                return "#\(step.stepNumber) \(step.action.humanReadableSummary) [\(status): \(detail)]"
            }.joined(separator: " || ")
            lines.append("ACTIONS ALREADY TAKEN: \(summary)")
        }
        return lines.joined(separator: "\n")
    }

    public static func buildActionKindCriteria(
        hasHistory: Bool,
        hasAudio: Bool,
        hasTabs: Bool
    ) -> [String: String] {
        var map: [String: String] = [
            FastOSActionKind.openApp.rawValue: "Launch or switch to a macOS app (pick the app in target_app).",
            FastOSActionKind.closeApp.rawValue: "Quit/close a running macOS app (pick the app in target_app).",
            FastOSActionKind.pauseMedia.rawValue: hasAudio
                ? "Pause the currently playing audio/music/video natively right now."
                : "Pause media playback via native macOS media controls.",
            FastOSActionKind.resumeMedia.rawValue: "Resume paused audio/music/video natively.",
            FastOSActionKind.searchWebOrSite.rawValue: "Open a website or run a direct web/YouTube/Amazon/site search in the browser.",
            FastOSActionKind.visualInteract.rawValue: "Capture the screen and interact visually (click a video/song/button, type into an app search bar like Apple Music/Spotify, scroll, or read the screen).",
            FastOSActionKind.finderFindApp.rawValue: "The user named an app that is NOT in the target_app list — open Finder/Applications to search for it.",
            FastOSActionKind.answerFromScreen.rawValue: "The user is asking a question (e.g. 'what is this genre about?', 'what is on this page?', 'anything important here?') and the relevant app/page is ALREADY in front — read the screen and answer concisely right now without clicking or searching."
        ]
        if hasTabs {
            map[FastOSActionKind.switchTab.rawValue] = "Switch directly to a specific open browser tab (pick the tab in target_tab)."
            map[FastOSActionKind.closeTab.rawValue] = "Close the active browser tab (Command+W)."
        }
        if hasHistory {
            map[FastOSActionKind.done.rawValue] = "Every part of the user's goal is already completed in ACTIONS ALREADY TAKEN."
        }
        return map
    }

    public static func buildAppCriteria(
        from snapshot: MacSystemSnapshot,
        history: [AgentStepRecord]
    ) -> (keyToAppName: [String: String], criteria: [String: String]) {
        var keyMap: [String: String] = [:]
        var criteria: [String: String] = ["none": "No app target needed for this action."]
        var seenLower: Set<String> = []

        for app in snapshot.openApps.prefix(14) {
            let lower = app.name.lowercased()
            guard !lower.isEmpty, !seenLower.contains(lower) else { continue }
            seenLower.insert(lower)
            let key = "app_\(sanitizeKey(app.name))"
            keyMap[key] = app.name
            let tag = app.isFrontmost ? "RUNNING, currently focused" : "RUNNING"
            criteria[key] = "\(app.name) (\(tag))"
        }

        let preferredInstalled = ["Safari", "Google Chrome", "Firefox", "Music", "Spotify", "Cursor", "Visual Studio Code", "Notes", "WhatsApp", "Slack", "Messages", "Mail", "Terminal", "Finder", "System Settings", "ChatGPT", "Claude"]
        let orderedInstalled = preferredInstalled.filter { pref in
            snapshot.installedAppsSample.contains { $0.caseInsensitiveCompare(pref) == .orderedSame }
        } + snapshot.installedAppsSample

        for name in orderedInstalled {
            if criteria.count >= 24 { break }
            let lower = name.lowercased()
            guard !lower.isEmpty, !seenLower.contains(lower) else { continue }
            seenLower.insert(lower)
            let key = "app_\(sanitizeKey(name))"
            guard keyMap[key] == nil else { continue }
            keyMap[key] = name
            criteria[key] = "\(name) (installed, not running)"
        }

        return (keyMap, criteria)
    }

    public static func buildTabCriteria(
        from snapshot: MacSystemSnapshot
    ) -> (keyToTab: [String: BrowserTabInfo], criteria: [String: String]) {
        guard !snapshot.browserTabs.isEmpty else { return ([:], [:]) }
        var keyMap: [String: BrowserTabInfo] = [:]
        var criteria: [String: String] = ["none": "No browser tab switch needed."]

        for tab in snapshot.browserTabs.prefix(12) {
            let key = "tab_\(sanitizeKey(tab.browserName))_\(tab.windowIndex)_\(tab.tabIndex)"
            guard keyMap[key] == nil else { continue }
            keyMap[key] = tab
            var tags: [String] = []
            if tab.mediaStatus == .playing { tags.append("PLAYING AUDIO") }
            if tab.isActive { tags.append("active") }
            if tab.onOtherSpace { tags.append("other space") }
            let suffix = tags.isEmpty ? "" : " [\(tags.joined(separator: ", "))]"
            criteria[key] = "\(tab.browserName) Tab \(tab.tabIndex): \"\(tab.title)\"\(suffix)"
        }
        return (keyMap, criteria)
    }

    private static func sanitizeKey(_ raw: String) -> String {
        let mapped = raw.lowercased().map { ($0.isASCII && ($0.isLetter || $0.isNumber)) ? $0 : "_" }
        return String(String(mapped).split(separator: "_").joined(separator: "_").prefix(28))
    }
}
