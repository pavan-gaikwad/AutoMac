import Foundation

public struct CompletionResult: Equatable, Sendable {
    /// Concise past-tense summary (or informational answer) displayed in the HUD.
    public let displaySummary: String
    /// Concise text spoken aloud: `"Done."` for routine actions, or the actual answer/info when requested.
    public let spokenText: String
    /// True when the response answers a user question or delivers requested information.
    public let isInformational: Bool

    public init(displaySummary: String, spokenText: String, isInformational: Bool = false) {
        self.displaySummary = displaySummary
        self.spokenText = spokenText
        self.isInformational = isInformational
    }
}

public protocol CompletionSummarizing: Sendable {
    func answerFromScreen(
        goal: String,
        screen: ScreenContext?,
        systemSnapshot: MacSystemSnapshot?,
        steps: [AgentStepRecord]
    ) async -> String?
    func answerFromScreen(
        goal: String,
        screen: ScreenContext?,
        systemSnapshot: MacSystemSnapshot?,
        steps: [AgentStepRecord],
        conversationHistory: [ConversationTurn]
    ) async -> String?
}

public extension CompletionSummarizing {
    func answerFromScreen(
        goal: String,
        screen: ScreenContext?,
        systemSnapshot: MacSystemSnapshot?,
        steps: [AgentStepRecord],
        conversationHistory: [ConversationTurn]
    ) async -> String? {
        await answerFromScreen(goal: goal, screen: screen, systemSnapshot: systemSnapshot, steps: steps)
    }
}

/// Uses the fast multimodal OpenRouter model (e.g. `google/gemini-2.5-flash`) to produce a crisp,
/// conversational 1–2 sentence answer when the user asked a question or requested screen info.
public struct OpenRouterCompletionSummarizer: CompletionSummarizing {
    public static let defaultAnswerModel = "google/gemini-2.5-flash"

    public let modelName: String
    private let apiKey: String
    private let httpClient: HTTPClientProtocol
    private let baseURL: URL

    public init(
        apiKey: String,
        modelName: String = OpenRouterCompletionSummarizer.defaultAnswerModel,
        httpClient: HTTPClientProtocol = URLSessionHTTPClient.shared,
        baseURL: URL = URL(string: "https://openrouter.ai/api")!
    ) {
        self.apiKey = apiKey
        self.modelName = modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultAnswerModel
            : modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.httpClient = httpClient
        self.baseURL = baseURL
    }

    public func answerFromScreen(
        goal: String,
        screen: ScreenContext?,
        systemSnapshot: MacSystemSnapshot?,
        steps: [AgentStepRecord]
    ) async -> String? {
        await answerFromScreen(
            goal: goal,
            screen: screen,
            systemSnapshot: systemSnapshot,
            steps: steps,
            conversationHistory: []
        )
    }

    public func answerFromScreen(
        goal: String,
        screen: ScreenContext?,
        systemSnapshot: MacSystemSnapshot?,
        steps: [AgentStepRecord],
        conversationHistory: [ConversationTurn]
    ) async -> String? {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return nil }

        let endpoint = baseURL.appendingPathComponent("v1/chat/completions")
        var request = URLRequest(url: endpoint, timeoutInterval: 25.0)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.setValue("https://github.com/automac-app/automac", forHTTPHeaderField: "HTTP-Referer")
        request.setValue("AutoMac", forHTTPHeaderField: "X-Title")

        var contextLines: [String] = []
        contextLines.append("CURRENT DATE & TIME: \(MacSystemSnapshot.formattedLocalDate())")
        contextLines.append("USER REQUEST: \(goal)")
        if let snapshot = systemSnapshot ?? screen?.systemSnapshot {
            contextLines.append("MAC STATE:\n\(snapshot.decisionModelContextBlock)")
        }
        if let screen, !screen.uiElements.isEmpty {
            let visibleTexts = screen.uiElements.prefix(20).map(\.label).filter { !$0.isEmpty }
            if !visibleTexts.isEmpty {
                contextLines.append("VISIBLE SCREEN TEXT: \(visibleTexts.joined(separator: " | "))")
            }
        }
        let outputs = steps.compactMap { step -> String? in
            guard let out = step.result?.output?.trimmingCharacters(in: .whitespacesAndNewlines), !out.isEmpty else {
                return nil
            }
            return "\(step.action.humanReadableSummary): \(out)"
        }
        if !outputs.isEmpty {
            contextLines.append("COMMAND OUTPUTS:\n\(outputs.joined(separator: "\n"))")
        }
        contextLines.append("""
        If the requested date, event, message, email, note, or page section is NOT currently visible on screen (for example, Calendar is showing Today instead of Sunday, or another chat/folder is open, or you must scroll to see it), DO NOT just say it isn't visible — instead reply ONLY with:
        NEEDS_NAVIGATION: <short concrete UI action to make it visible, e.g. "Click date 20 (Sunday, December 20, 2026) in the calendar">
        Otherwise (if the requested target IS visible on screen, including when that day/inbox is visible and genuinely empty), answer directly in 1 to 2 concise sentences. Never repeat the user's question. No markdown, no bullet lists, no preamble.
        """)

        var parts: [AnswerChatRequest.ContentPart] = [.text(contextLines.joined(separator: "\n\n"))]
        if let imageData = screen?.cleanImageData ?? screen?.imageData, !imageData.isEmpty {
            let mime = screen?.mimeType ?? "image/jpeg"
            let dataURI = "data:\(mime);base64,\(imageData.base64EncodedString())"
            parts.append(.imageURL(dataURI))
        }

        var messages: [AnswerChatRequest.Message] = [
            .init(
                role: "system",
                content: .string("You are AutoMac's concise voice & HUD assistant. Answer the user's question directly using the prior conversation, Mac screenshot, and context in 1 to 2 concise sentences. If the requested date, item, chat, or section is NOT yet shown on the current screen, output ONLY `NEEDS_NAVIGATION: <concrete UI step to navigate there>` so AutoMac opens it automatically instead of telling the user it isn't visible. If the requested day/inbox IS visible and simply empty, answer directly. No markdown, no URLs, no filler preamble.")
            )
        ]
        for turn in conversationHistory.suffix(6) {
            var priorUserText = turn.userMessage
            if let win = turn.activeWindowTitle, !win.isEmpty {
                priorUserText += " [Window: \(String(win.prefix(70)))]"
            }
            messages.append(.init(role: "user", content: .string(priorUserText)))
            let reply = turn.assistantResponse.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reply.isEmpty {
                messages.append(.init(role: "assistant", content: .string(reply)))
            }
        }
        messages.append(.init(role: "user", content: .parts(parts)))

        let payload = AnswerChatRequest(
            model: modelName,
            temperature: 0.2,
            maxTokens: 240,
            messages: messages
        )

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            request.httpBody = try encoder.encode(payload)
            let (data, response) = try await CommandTiming.$role.withValue(.answer) { try await httpClient.data(for: request) }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            let decoded = try JSONDecoder().decode(AnswerChatResponse.self, from: data)
            let content = decoded.choices.first?.message.content?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let content, !content.isEmpty else { return nil }
            return SpeechFeedbackService.sanitizeForSpeech(content)
        } catch {
            return nil
        }
    }

    private struct AnswerChatRequest: Encodable {
        enum MessageContent: Encodable {
            case string(String)
            case parts([ContentPart])

            func encode(to encoder: Encoder) throws {
                var container = encoder.singleValueContainer()
                switch self {
                case .string(let text):
                    try container.encode(text)
                case .parts(let parts):
                    try container.encode(parts)
                }
            }
        }

        enum ContentPart: Encodable {
            case text(String)
            case imageURL(String)

            private struct TextPart: Encodable {
                let type = "text"
                let text: String
            }

            private struct ImagePart: Encodable {
                let type = "image_url"
                let imageURL: Inner

                struct Inner: Encodable {
                    let url: String
                }

                enum CodingKeys: String, CodingKey {
                    case type
                    case imageURL = "image_url"
                }
            }

            func encode(to encoder: Encoder) throws {
                var container = encoder.singleValueContainer()
                switch self {
                case .text(let t):
                    try container.encode(TextPart(text: t))
                case .imageURL(let url):
                    try container.encode(ImagePart(imageURL: .init(url: url)))
                }
            }
        }

        struct Message: Encodable {
            let role: String
            let content: MessageContent
        }

        let model: String
        let temperature: Double
        let maxTokens: Int
        let messages: [Message]

        enum CodingKeys: String, CodingKey {
            case model
            case temperature
            case maxTokens = "max_tokens"
            case messages
        }
    }

    private struct AnswerChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }
            let message: Message
        }
        let choices: [Choice]
    }
}

/// Builds clean, non-repetitive HUD summaries and crisp spoken "done" signals.
public enum DoneSignalBuilder {
    /// Detects when the screen-reading summarizer indicates that the requested date, item, chat, or section
    /// is not yet visible on the current screen and returns a concise navigation instruction so the orchestrator
    /// can navigate there automatically before answering.
    public static func parseNavigationNeed(from answer: String) -> String? {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let upper = trimmed.uppercased()
        if upper.hasPrefix("NEEDS_NAVIGATION:") {
            let hint = String(trimmed.dropFirst("NEEDS_NAVIGATION:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return hint.isEmpty ? "Navigate to the requested date or item on screen" : hint
        }

        // Fallback detection if a custom LLM writes natural prose instead of the NEEDS_NAVIGATION prefix
        // (e.g. "Sunday is December 20, 2026. The current calendar view doesn't show that day's events.")
        let lowered = trimmed.lowercased()
            .replacingOccurrences(of: "’", with: "'")
        let missingViewSignals = [
            "doesn't show that day",
            "does not show that day",
            "doesn't display that day",
            "does not display that day",
            "current calendar view doesn't show",
            "current calendar view does not show",
            "current view doesn't show",
            "current view does not show",
            "not visible on the current",
            "not shown on the current",
            "not currently visible on",
            "isn't visible on the current",
            "is not visible on the current",
            "isn't visible on screen",
            "is not visible on screen",
            "cannot see that day",
            "can't see that day",
            "doesn't show events for",
            "does not show events for"
        ]
        if missingViewSignals.contains(where: { lowered.contains($0) }) {
            return "Navigate to the requested date or item (\(trimmed))"
        }
        return nil
    }

    /// Removes any internal `NEEDS_NAVIGATION:` prefix if navigation retries are exhausted.
    public static func stripNavigationPrefix(_ answer: String) -> String {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.uppercased().hasPrefix("NEEDS_NAVIGATION:") {
            let remainder = String(trimmed.dropFirst("NEEDS_NAVIGATION:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return remainder.isEmpty
                ? "I couldn't find that view on the current screen."
                : "I couldn't reach that view yet (\(remainder))."
        }
        return trimmed
    }

    /// True when the user's command contains multiple sequential instructions (e.g. "Pause the audio and play the latest MKBHD video").
    public static func isCompoundGoal(_ goal: String) -> Bool {
        let lowered = goal.lowercased()
        let connectors = [" and ", " then ", "; ", " after that ", " followed by "]
        return connectors.contains(where: { lowered.contains($0) })
    }

    /// Determines whether a voice command is asking a question or requesting information to be spoken back.
    public static func goalExpectsSpokenResponse(_ goal: String) -> Bool {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        var lowered = trimmed.lowercased()
        guard !lowered.isEmpty else { return false }

        // Strip conversational lead-ins ("hey", "just", "please", "can you", "could you", "go ahead and")
        let leadIns = ["hey automac ", "hey ", "just ", "please ", "can you ", "could you ", "would you ", "go ahead and ", "quickly "]
        var stripped = true
        while stripped {
            stripped = false
            for prefix in leadIns where lowered.hasPrefix(prefix) {
                lowered = String(lowered.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                stripped = true
            }
        }

        // Exclude app-name false positives like "open whatsapp" or "what's app"
        if lowered.hasPrefix("open ") || lowered.hasPrefix("launch ") || lowered.hasPrefix("close ") || lowered.hasPrefix("switch to ") {
            if !lowered.contains(" and tell") && !lowered.contains(" and read") && !lowered.contains(" and check")
                && !lowered.contains(" and summarize") && !lowered.contains(" and see if") && !lowered.contains(" let me know") {
                return false
            }
        }

        if trimmed.hasSuffix("?") {
            return true
        }

        let questionPrefixes = [
            "what ", "what's ", "whats ", "who ", "who's ", "where ", "when ", "why ",
            "how many ", "how much ", "is there ", "are there ", "do i have ", "did i ",
            "tell me ", "read ", "read me ", "summarize ", "summarise ",
            "explain ", "describe ", "check what ", "check if ", "check my ", "find out ",
            "list what ", "what does ", "which apps ", "which tab ", "see if ", "look at my "
        ]
        if questionPrefixes.contains(where: { lowered.hasPrefix($0) }) {
            return true
        }

        let embeddedInfoPhrases = [
            " tell me ", " read it ", " read the ", " read my ", " summarize ", " summarise ",
            " what is on ", " what's on ", " how many ", " see if ", " check if ", " check my ",
            " anything important", " anything urgent", " let me know", " any new ", " any unread "
        ]
        return embeddedInfoPhrases.contains(where: { lowered.contains($0) })
    }

    /// Detects whether a candidate completion string just repeats the user's raw prompt
    /// (e.g., `"Completed: Open YouTube and..."` or `"Done: Close the tab"`).
    public static func isPromptEcho(_ candidate: String, goal: String) -> Bool {
        let cleanedCandidate = normalizeForEchoCheck(stripCompletionPrefix(candidate))
        let cleanedGoal = normalizeForEchoCheck(goal)
        guard !cleanedCandidate.isEmpty, !cleanedGoal.isEmpty else { return false }

        if cleanedCandidate == cleanedGoal {
            return true
        }

        let hadPrefix = candidate.lowercased().hasPrefix("completed:")
            || candidate.lowercased().hasPrefix("done:")
            || candidate.lowercased().hasPrefix("finished:")
        if hadPrefix && (cleanedCandidate.contains(cleanedGoal) || cleanedGoal.contains(cleanedCandidate)) {
            return true
        }

        let goalWords = Set(cleanedGoal.split(separator: " ").map(String.init)).filter { $0.count >= 3 }
        let candWords = Set(cleanedCandidate.split(separator: " ").map(String.init)).filter { $0.count >= 3 }
        if goalWords.count >= 4, candWords.count >= 4 {
            let overlap = goalWords.intersection(candWords).count
            let ratio = Double(overlap) / Double(max(goalWords.count, candWords.count))
            if ratio >= 0.85 {
                return true
            }
        }

        return false
    }

    /// Produces the final HUD summary and spoken response for a completed run.
    public static func buildCompletion(
        goal: String,
        steps: [AgentStepRecord],
        planDoneSummary: String? = nil,
        explicitSpokenResponse: String? = nil,
        explicitDoneSummary: String? = nil,
        informationalAnswer: String? = nil,
        expectsSpokenResponse: Bool = false
    ) -> CompletionResult {
        // 1. Direct informational answer (user asked a question / requested screen info)
        if let rawAnswer = informationalAnswer?.trimmingCharacters(in: .whitespacesAndNewlines), !rawAnswer.isEmpty {
            return CompletionResult(
                displaySummary: rawAnswer,
                spokenText: rawAnswer,
                isInformational: true
            )
        }

        // 2. Check if any executed action produced notable output meant for the user (e.g. script/shell return value)
        let notableOutput = extractNotableOutput(from: steps)

        // 3. Filter out any prompt-echo strings from decision providers or planner
        let cleanExplicitSpoken: String? = {
            guard let raw = explicitSpokenResponse?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  !isPromptEcho(raw, goal: goal) else {
                return nil
            }
            return raw
        }()

        let cleanExplicitSummary: String? = {
            guard let raw = explicitDoneSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  !isPromptEcho(raw, goal: goal) else {
                return nil
            }
            return raw
        }()

        let cleanPlanSummary: String? = {
            guard let raw = planDoneSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  !isPromptEcho(raw, goal: goal) else {
                return nil
            }
            return raw
        }()

        // 4. Build concise past-tense HUD summary of what was actually done
        let actionSummary = summarizeExecutedSteps(steps)
        let displaySummary: String
        if let notableOutput, expectsSpokenResponse {
            displaySummary = notableOutput
        } else if let cleanExplicitSpoken {
            displaySummary = cleanExplicitSpoken
        } else if let cleanExplicitSummary {
            displaySummary = cleanExplicitSummary
        } else if let cleanPlanSummary {
            displaySummary = cleanPlanSummary
        } else if let actionSummary {
            displaySummary = actionSummary
        } else {
            displaySummary = "Done."
        }

        // 5. Build crisp spoken done signal:
        //    - If there's notable output to tell the user -> speak it.
        //    - If a chat model supplied a genuine, non-echo spoken response -> speak it.
        //    - If the user asked for a response -> speak the best summary we have.
        //    - Otherwise (standard action command) -> simply say "Done."
        let spokenText: String
        let isInformational: Bool
        if let notableOutput {
            spokenText = notableOutput
            isInformational = true
        } else if let cleanExplicitSpoken {
            spokenText = cleanExplicitSpoken
            isInformational = expectsSpokenResponse
        } else if expectsSpokenResponse {
            spokenText = displaySummary
            isInformational = true
        } else {
            spokenText = "Done."
            isInformational = false
        }

        return CompletionResult(
            displaySummary: displaySummary,
            spokenText: spokenText,
            isInformational: isInformational
        )
    }

    /// Converts technical error strings into a concise, natural spoken message without raw JSON or stack traces.
    public static func spokenFailureMessage(for errorMessage: String) -> String {
        let trimmed = errorMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()

        if lowered.contains("api key") || lowered.contains("unauthorized") || lowered.contains("401") {
            return "API key is missing or invalid. Check Settings."
        }
        if lowered.contains("network") || lowered.contains("timed out") || lowered.contains("offline") || lowered.contains("connection") {
            return "Network error. Please try again."
        }
        if lowered.contains("maximum step limit") {
            return "I couldn't finish that within the step limit."
        }
        if lowered.contains("failed verification") {
            return "That action didn't seem to take effect."
        }
        if lowered.contains("declined") || lowered.contains("cancelled") {
            return "Cancelled."
        }
        if trimmed.count > 120 || trimmed.contains("{") || trimmed.contains("http://") || trimmed.contains("https://") {
            return "I couldn't complete that. Check the window for details."
        }
        return trimmed
    }

    /// Builds a clean past-tense human summary from executed step records (never echoing raw user prompts).
    public static func summarizeExecutedSteps(_ steps: [AgentStepRecord]) -> String? {
        let succeeded = steps.filter { $0.status == .succeeded && !$0.action.isTerminal }
        guard !succeeded.isEmpty else { return nil }

        var phrases: [String] = []
        for step in succeeded {
            if let phrase = pastTensePhrase(for: step.action), !phrases.contains(phrase) {
                phrases.append(phrase)
            }
        }

        guard !phrases.isEmpty else { return nil }
        if phrases.count == 1 {
            return phrases[0]
        }
        if phrases.count == 2 {
            return "\(phrases[0]) and \(lowercasedFirst(phrases[1]))"
        }
        let firstTwo = phrases.prefix(2).joined(separator: ", ")
        let last = lowercasedFirst(phrases.last!)
        return "\(firstTwo), and \(last)"
    }

    private static func pastTensePhrase(for action: MacAction) -> String? {
        switch action {
        case .shortcut(let shortcut):
            return pastTensePhrase(for: shortcut)
        case .openApp(let name):
            return "Opened \(name)"
        case .openURL(let url):
            let host = URL(string: url)?.host?.replacingOccurrences(of: "www.", with: "") ?? url
            return "Opened \(host)"
        case .clickAndType(_, _, let text, _, let replace):
            return replace ? "Replaced field with \"\(text.prefix(40))\"" : "Typed \"\(text.prefix(40))\""
        case .typeText(let text, let replace):
            return replace ? "Replaced field with \"\(text.prefix(40))\"" : "Typed \"\(text.prefix(40))\""
        case let .click(_, _, button, clickCount, modifiers):
            if clickCount >= 3 { return "Triple-clicked the target" }
            if clickCount == 2 { return "Double-clicked the target" }
            if button == .right { return "Right-clicked the target" }
            if modifiers.contains(.command) { return "Command-clicked the target" }
            return "Clicked the target item"
        case .keyPress(let key, let mods):
            if mods == [.command] && key.lowercased() == "w" {
                return "Closed the tab"
            }
            if mods == [.command] && key.lowercased() == "t" {
                return "Opened a new tab"
            }
            if mods == [.command] && key.lowercased() == "q" {
                return "Quit the app"
            }
            if key.lowercased() == "return" {
                return "Submitted"
            }
            return "Pressed \(action.humanReadableSummary.replacingOccurrences(of: "Press ", with: ""))"
        case .scroll(_, _, let dx, let dy):
            if abs(dx) > abs(dy) {
                return dx < 0 ? "Scrolled right" : "Scrolled left"
            }
            return dy < 0 ? "Scrolled down" : "Scrolled up"
        case .move:
            return "Hovered over the target"
        case .drag:
            return "Dragged the item"
        case .runAppleScript:
            return "Ran the Mac action"
        case .wait, .done, .fail:
            return nil
        }
    }

    private static func pastTensePhrase(for shortcut: MacShortcut) -> String {
        switch shortcut {
        case .activate(let target):
            return "Opened \(target.name)"
        case .navigate(let url, let target, let search):
            let host = URL(string: url)?.host ?? "website"
            return search ? "Searched \(host) in \(target.name)" : "Opened \(host) in \(target.name)"
        case .openApp(let name):
            return "Opened \(name)"
        case .quitApp(let name):
            return "Quit \(name)"
        case .finderFindApp(let query):
            return "Searched Finder for \(query)"
        case .openURL(let url):
            let host = URL(string: url)?.host?.replacingOccurrences(of: "www.", with: "") ?? url
            return "Opened \(host)"
        case .webSearch(let query):
            return "Searched Google for \"\(query)\""
        case .siteSearch(let site, let query):
            let prettySite: String = switch site.lowercased() {
            case "youtube", "yt": "YouTube"
            case "github", "gh": "GitHub"
            case "linkedin": "LinkedIn"
            case "stackoverflow": "Stack Overflow"
            case "chatgpt": "ChatGPT"
            case "maps", "google_maps": "Google Maps"
            case "x", "twitter": "X"
            default: site.capitalized
            }
            return "Searched \(prettySite) for \"\(query)\""
        case .browserTab(let op):
            switch op {
            case .new: return "Opened a new browser tab"
            case .close: return "Closed the browser tab"
            case .reopen: return "Reopened the closed tab"
            case .next: return "Switched to the next tab"
            case .previous: return "Switched to the previous tab"
            case .reload: return "Reloaded the page"
            case .back: return "Went back"
            case .forward: return "Went forward"
            case .focusAddressBar: return "Focused the address bar"
            case .find: return "Opened find on page"
            case .incognito: return "Opened a private window"
            }
        case let .switchTab(browser, query, tabIndex, onlyPlaying):
            let inBrowser = browser.map { " in \($0)" } ?? ""
            if onlyPlaying { return "Switched to the playing tab\(inBrowser)" }
            if let query, !query.isEmpty { return "Switched to the \"\(query)\" tab\(inBrowser)" }
            if let tabIndex { return "Switched to tab \(tabIndex)\(inBrowser)" }
            return "Switched tabs\(inBrowser)"
        case .windowControl(let op):
            switch op {
            case .minimize: return "Minimized the window"
            case .closeWindow: return "Closed the window"
            case .newWindow: return "Opened a new window"
            case .hideApp: return "Hid the app"
            case .quitApp: return "Quit the app"
            case .fullscreen: return "Toggled fullscreen"
            case .tileLeft: return "Tiled the window to the left"
            case .tileRight: return "Tiled the window to the right"
            case .maximize: return "Maximized the window"
            }
        case .systemControl(let op, let value):
            switch op {
            case .volumeUp: return "Turned up the volume"
            case .volumeDown: return "Turned down the volume"
            case .volumeSet: return "Set volume to \(value ?? 50)%"
            case .muteToggle: return "Toggled mute"
            case .darkModeOn: return "Turned on Dark Mode"
            case .darkModeOff: return "Turned off Dark Mode"
            case .darkModeToggle: return "Toggled Dark Mode"
            case .spotlight: return "Opened Spotlight"
            case .lockScreen: return "Locked the screen"
            }
        case .youtubePlayback(let intent): return intent.pause ? "Paused YouTube" : "Resumed YouTube"
        case .mediaControl(let op):
            switch op {
            case .playPause: return "Toggled playback"
            case .nextTrack: return "Skipped to the next track"
            case .previousTrack: return "Went to the previous track"
            }
        case .openSettingsPane(let pane):
            return "Opened \(pane.replacingOccurrences(of: "_", with: " ").capitalized) settings"
        case .openFolder(let folder):
            return "Opened \(folder) in Finder"
        case .gesture(let op):
            switch op {
            case .missionControl: return "Opened Mission Control"
            case .appExpose: return "Opened App Exposé"
            case .showDesktop: return "Showed the desktop"
            case .spaceLeft: return "Switched to the left space"
            case .spaceRight: return "Switched to the right space"
            case .switchApp: return "Switched apps"
            case .cycleWindow: return "Switched to the next window"
            case .zoomIn: return "Zoomed in"
            case .zoomOut: return "Zoomed out"
            case .zoomReset: return "Reset zoom"
            case .scrollDown: return "Scrolled down"
            case .scrollUp: return "Scrolled up"
            case .scrollLeft: return "Scrolled left"
            case .scrollRight: return "Scrolled right"
            case .pageDown: return "Paged down"
            case .pageUp: return "Paged up"
            case .scrollToTop: return "Scrolled to the top"
            case .scrollToBottom: return "Scrolled to the bottom"
            case .copy: return "Copied to clipboard"
            case .paste: return "Pasted from clipboard"
            case .cut: return "Cut to clipboard"
            case .undo: return "Undid the last action"
            case .redo: return "Redid the action"
            case .selectAll: return "Selected all"
            case .save: return "Saved"
            case .quickLook: return "Opened Quick Look"
            case .lookUp: return "Looked up the word"
            case .screenshotFull: return "Took a screenshot"
            case .screenshotSelection: return "Started selection screenshot"
            case .exitFullScreen: return "Exited full screen"
            }
        case let .menuBarAction(path, _):
            return "Ran menu \(path.joined(separator: " > "))"
        case .nativeTool(let tool):
            return tool.pastTenseSummary
        }
    }

    private static func extractNotableOutput(from steps: [AgentStepRecord]) -> String? {
        for step in steps.reversed() {
            guard step.status == .succeeded,
                  let out = step.result?.output?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !out.isEmpty else {
                continue
            }
            let lower = out.lowercased()
            if lower == "ok" || lower == "true" || lower == "false" || lower == "missing value" {
                continue
            }
            return out
        }
        return nil
    }

    private static func stripCompletionPrefix(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["completed:", "done:", "finished:", "completed ", "done "]
        let lower = trimmed.lowercased()
        for prefix in prefixes where lower.hasPrefix(prefix) {
            return String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private static func normalizeForEchoCheck(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func lowercasedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.lowercased() + text.dropFirst()
    }
}
