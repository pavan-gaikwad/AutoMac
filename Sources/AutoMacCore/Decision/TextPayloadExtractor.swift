import Foundation

/// Compact 2-kind step produced by the text-only Micro-Decomposer for multi-step flows.
/// `native` steps run deterministically via macOS APIs ($0 Decision Model cost);
/// `visual` steps scope the Vision Decision Model to one focused sub-goal (`visualFocusHint`).
public enum MicroPlanStep: Equatable, Sendable, Codable {
    case native(NativeOp)
    case visual(focus: String, textToType: String? = nil, pressReturn: Bool = true, replaceExisting: Bool = false)

    public enum NativeOp: Equatable, Sendable, Codable {
        case openApp(name: String)
        case quitApp(name: String)
        case openURL(url: String)
        case siteSearch(site: String, query: String)
        case switchTab(browser: String? = nil, query: String? = nil, tabIndex: Int? = nil, onlyPlaying: Bool = false)
        case closeTab
        case mediaPause
        case mediaResume
        case gesture(MacShortcut.MacGestureOp)
        case windowControl(MacShortcut.WindowControlOp)
        case openFolder(folder: String)
        case openSettingsPane(pane: String)
        case menuBarAction(path: [String], appName: String? = nil)
        case nativeTool(NativeMacTool)

        public func toMacAction() -> MacAction {
            switch self {
            case .openApp(let name):
                return .openApp(name: name)
            case .quitApp(let name):
                return .shortcut(.quitApp(name: name))
            case .openURL(let url):
                return .openURL(url: url)
            case let .siteSearch(site, query):
                return .shortcut(.siteSearch(site: site, query: query))
            case let .switchTab(browser, query, tabIndex, onlyPlaying):
                return .shortcut(.switchTab(browser: browser, query: query, tabIndex: tabIndex, onlyPlaying: onlyPlaying))
            case .closeTab:
                return .shortcut(.browserTab(operation: .close))
            case .mediaPause:
                return .shortcut(.youtubePlayback(YouTubeIntent(pause: true, explicit: true)))
            case .mediaResume:
                return .shortcut(.youtubePlayback(YouTubeIntent(pause: false, explicit: true)))
            case .gesture(let op):
                return .shortcut(.gesture(op))
            case .windowControl(let op):
                return .shortcut(.windowControl(operation: op))
            case .openFolder(let folder):
                return .shortcut(.openFolder(folder: folder))
            case .openSettingsPane(let pane):
                return .shortcut(.openSettingsPane(pane: pane))
            case let .menuBarAction(path, appName):
                return .shortcut(.menuBarAction(path: path, appName: appName))
            case .nativeTool(let tool):
                return .shortcut(.nativeTool(tool))
            }
        }

        /// True if this native step launches/navigates UI and benefits from a brief settle before a following visual step.
        public var needsSettleBeforeVisual: Bool {
            switch self {
            case .openApp, .openURL, .siteSearch, .switchTab, .openFolder, .openSettingsPane, .menuBarAction:
                return true
            case .nativeTool(let tool):
                return !tool.isInformationalQuery
            default:
                return false
            }
        }
    }

    public var summary: String {
        switch self {
        case .native(let op):
            return op.toMacAction().humanReadableSummary
        case .visual(let focus, let text, _, let replace):
            if let text, !text.isEmpty {
                return replace ? "Visual: \(focus) (replace with \"\(text)\")" : "Visual: \(focus) (type \"\(text)\")"
            }
            return "Visual: \(focus)"
        }
    }
}

/// Structured text payload + optional multi-step micro-plan extracted by the text-only micro-LLM
/// (`google/gemini-2.5-flash-lite`, ~200ms, zero screenshot).
public struct ExtractedTextPayload: Equatable, Sendable, Codable {
    public let textToType: String?
    public let site: String?
    public let url: String?
    public let appQuery: String?
    /// Self-contained rewritten goal when a follow-up utterance uses pronouns/references
    /// (e.g. "find another set similar to this and play it" -> "Search YouTube for Afro House DJ set and play it").
    public let resolvedGoal: String?
    /// Compact ordered sub-goal plan (2-5 steps) populated only for multi-step commands or follow-ups.
    public let steps: [MicroPlanStep]
    /// Optional override for whether typing `textToType` should press Return afterward (defaults to true).
    public let pressReturn: Bool?
    /// True when editing/renaming an existing field (select-all + clear before typing new text).
    public let replaceExisting: Bool?

    public init(
        textToType: String? = nil,
        site: String? = nil,
        url: String? = nil,
        appQuery: String? = nil,
        resolvedGoal: String? = nil,
        steps: [MicroPlanStep] = [],
        pressReturn: Bool? = nil,
        replaceExisting: Bool? = nil
    ) {
        self.textToType = textToType
        self.site = site
        self.url = url
        self.appQuery = appQuery
        self.resolvedGoal = resolvedGoal
        self.steps = steps
        self.pressReturn = pressReturn
        self.replaceExisting = replaceExisting
    }

    public var isEmpty: Bool {
        (textToType?.isEmpty ?? true)
            && (site?.isEmpty ?? true)
            && (url?.isEmpty ?? true)
            && (appQuery?.isEmpty ?? true)
            && (resolvedGoal?.isEmpty ?? true)
            && steps.isEmpty
    }
}

public protocol TextPayloadExtracting: Sendable {
    func extract(transcript: String, activeAppName: String?, activeWindowTitle: String?) async -> ExtractedTextPayload
    func extract(
        transcript: String,
        activeAppName: String?,
        activeWindowTitle: String?,
        conversationHistory: [ConversationTurn]
    ) async -> ExtractedTextPayload
    func extract(
        transcript: String,
        snapshot: MacSystemSnapshot?,
        conversationHistory: [ConversationTurn],
        includePlan: Bool
    ) async -> ExtractedTextPayload
}

public extension TextPayloadExtracting {
    func extract(
        transcript: String,
        activeAppName: String?,
        activeWindowTitle: String?,
        conversationHistory: [ConversationTurn]
    ) async -> ExtractedTextPayload {
        await extract(transcript: transcript, activeAppName: activeAppName, activeWindowTitle: activeWindowTitle)
    }

    func extract(
        transcript: String,
        snapshot: MacSystemSnapshot?,
        conversationHistory: [ConversationTurn],
        includePlan: Bool
    ) async -> ExtractedTextPayload {
        await extract(
            transcript: transcript,
            activeAppName: snapshot?.frontmostAppName,
            activeWindowTitle: snapshot?.activeWindowTitle,
            conversationHistory: conversationHistory
        )
    }
}

/// Ultra-fast parallel text payload & follow-up resolver (~150-350ms).
/// Fires lazily when the Decision Model needs a free-form query/song/URL/message string,
/// or eagerly when the user speaks a conversational follow-up ("another set similar to this", "play one like that").
/// Falls back gracefully to local extraction if offline.
public struct OpenRouterTextPayloadExtractor: TextPayloadExtracting {
    public static let defaultModel = "google/gemini-2.5-flash-lite"
    public static let defaultPlannerModel = "google/gemini-2.5-flash-lite"

    private let apiKey: String
    private let modelName: String
    private let plannerModelName: String
    private let httpClient: HTTPClientProtocol
    private let baseURL: URL

    public init(
        apiKey: String,
        modelName: String = OpenRouterTextPayloadExtractor.defaultModel,
        plannerModelName: String? = nil,
        httpClient: HTTPClientProtocol = URLSessionHTTPClient.shared,
        baseURL: URL = URL(string: "https://openrouter.ai/api")!
    ) {
        self.apiKey = apiKey
        let cleanModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelName = cleanModel.isEmpty ? Self.defaultModel : cleanModel
        let cleanPlanner = (plannerModelName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.plannerModelName = cleanPlanner.isEmpty ? self.modelName : cleanPlanner
        self.httpClient = httpClient
        self.baseURL = baseURL
    }

    public func extract(transcript: String, activeAppName: String?, activeWindowTitle: String?) async -> ExtractedTextPayload {
        await extract(
            transcript: transcript,
            activeAppName: activeAppName,
            activeWindowTitle: activeWindowTitle,
            conversationHistory: []
        )
    }

    /// Returns true ONLY when a command is likely multi-step OR directly served by a 1-step Native Mac Tool
    /// (Calendar date/events, Notes create/open/append, Reminders, Mail draft/read, Messages, Finder tools, Contacts).
    /// Simple single-step visual commands (e.g. "Make the video full screen", "Right click the PDF", "Click Submit")
    /// return false so they pay 0ms planner overhead.
    public static func shouldDecompose(_ goal: String, activeAppName: String? = nil) -> Bool {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        let activeAppLower = (activeAppName ?? "").lowercased()

        // 0. Native built-in Apple app intents (Calendar, Notes, Reminders, Mail, Messages, Finder, Contacts)
        //    -> 1-step native tool (<150ms, 0 screenshots) instead of multi-step clicking!
        let nativeAppPatterns = [
            // Calendar date navigation, view switch, event creation, or schedule query
            #"\bcalendar\b.*\b(?:date|today|tomorrow|yesterday|sunday|monday|tuesday|wednesday|thursday|friday|saturday|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|\d{1,2}|week|month|day|year|event|meeting|schedule|appointments?)\b"#,
            #"\b(?:schedule|events?|meetings?|appointments?)\b.*\b(?:calendar|today|tomorrow|sunday|monday|tuesday|wednesday|thursday|friday|saturday|this week|next week|on\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec))\b"#,
            #"\b(?:remind me|add a? ?reminder|create a? ?reminder|what are my reminders|my reminders|list reminders)\b"#,
            #"\b(?:create|make|add|write|start|open|find|append to|add to)\s+(?:a\s+)?(?:new\s+)?(?:note|notes)\b"#,
            #"\b(?:draft|compose|write|send)\s+(?:an?\s+)?(?:email|mail|message|text)\b"#,
            #"\b(?:unread\s+(?:emails?|mail|messages?)|recent\s+emails?|check\s+(?:my\s+)?(?:mail|email|inbox)|emails?\s+from)\b"#,
            #"\b(?:latest\s+download|most\s+recent\s+download|new\s+folder\s+(?:called|named))\b"#,
            #"\b(?:phone\s+number|email\s+address|contact\s+info|in\s+contacts|look\s+up\s+.+\s+in\s+contacts)\b"#
        ]
        for pattern in nativeAppPatterns {
            if LocalCommand.groups(pattern, lower) != nil {
                return true
            }
        }
        // When Calendar is already frontmost, date-change commands like "change the date to Jan 15" or "go to Sunday"
        // should jump natively via calendarViewDate instead of clicking headers!
        if activeAppLower == "calendar",
           LocalCommand.groups(#"\b(?:date|tomorrow|yesterday|sunday|monday|tuesday|wednesday|thursday|friday|saturday|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|next week|last week|next month|last month|event|meeting|schedule|day view|week view|month view|year view|\d{1,2})\b"#, lower) != nil {
            return true
        }

        // Pure standalone screen questions without action clauses don't need a multi-step plan
        if DoneSignalBuilder.goalExpectsSpokenResponse(trimmed) && !DoneSignalBuilder.isCompoundGoal(trimmed) {
            let actionHints = ["open ", "switch ", "go to ", "click ", "scroll ", "search ", "find "]
            if !actionHints.contains(where: { lower.contains($0) }) {
                return false
            }
        }

        // 1. Explicit compound / multi-clause commands ("Close Cursor and play...", "Open Safari, go to..., then...")
        if DoneSignalBuilder.isCompoundGoal(trimmed) {
            return true
        }

        // 2. Implicit multi-step flows that look like 1 clause in English but require 2+ concrete steps on macOS:
        let multiStepPatterns = [
            // Messaging/emailing someone with content: open/focus chat -> type -> send
            #"\b(?:send|message|text|dm|email|reply to)\s+.+?\s+(?:saying|that|with|about|to)\b"#,
            // Playing a specific video/song/podcast (search -> click result)
            #"\b(?:play|watch)\s+(?:(?:the|a|an|some|me|us)\s+)*(?:latest|newest|recent|first|top)?\s*(?:[a-z0-9][a-z0-9 .+'-]{1,40})\s+(?:video|song|track|music|podcast|episode|mix|set)\b"#,
            #"\b(?:play|watch)\s+(?:the\s+)?(?:latest|newest|recent)\s+(?:video|song|episode|podcast)\s+(?:by|from|of|about)\b"#,
            #"\b(?:play|watch)\s+.+?\s+on\s+(?:youtube|you tube|spotify|apple music|music|netflix)\b"#,
            // Opening/switching to an app or site to perform an inner action
            #"\b(?:in|on)\s+(?:safari|chrome|google chrome|firefox|arc|brave|notes|mail|messages|slack|whatsapp|spotify|apple music|music|finder|terminal|cursor|vs code|figma|notion|youtube|github|amazon|reddit|gmail|calendar)\s+(?:search|find|click|type|write|create|compose|reply|open|play|delete|send|go|switch)\b"#,
            // Creating a note/email/document with content
            #"\b(?:create|write|compose|draft|make)\s+(?:a\s+)?(?:new\s+)?(?:note|email|message|document|file|reminder|event)\s+(?:about|saying|with|titled|called|for|to)\b"#
        ]
        for pattern in multiStepPatterns {
            if LocalCommand.groups(pattern, lower) != nil {
                return true
            }
        }
        return false
    }

    public func extract(
        transcript: String,
        activeAppName: String?,
        activeWindowTitle: String?,
        conversationHistory: [ConversationTurn]
    ) async -> ExtractedTextPayload {
        await extract(
            transcript: transcript,
            snapshot: nil,
            conversationHistory: conversationHistory,
            includePlan: false,
            fallbackAppName: activeAppName,
            fallbackWindowTitle: activeWindowTitle
        )
    }

    public func extract(
        transcript: String,
        snapshot: MacSystemSnapshot?,
        conversationHistory: [ConversationTurn],
        includePlan: Bool
    ) async -> ExtractedTextPayload {
        await extract(
            transcript: transcript,
            snapshot: snapshot,
            conversationHistory: conversationHistory,
            includePlan: includePlan,
            fallbackAppName: snapshot?.frontmostAppName,
            fallbackWindowTitle: snapshot?.activeWindowTitle
        )
    }

    private func extract(
        transcript: String,
        snapshot: MacSystemSnapshot?,
        conversationHistory: [ConversationTurn],
        includePlan: Bool,
        fallbackAppName: String?,
        fallbackWindowTitle: String?
    ) async -> ExtractedTextPayload {
        let localFallback = Self.localExtract(from: transcript)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return localFallback }

        var req = URLRequest(url: baseURL.appendingPathComponent("v1/chat/completions"), timeoutInterval: 12.0)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("https://github.com/automac-app/automac", forHTTPHeaderField: "HTTP-Referer")
        req.setValue("AutoMac", forHTTPHeaderField: "X-Title")

        var contextParts: [String] = []
        if includePlan {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "EEEE, yyyy-MM-dd HH:mm"
            contextParts.append("Current Local Date & Time: \(df.string(from: Date()))")
        }
        if let convBlock = ConversationMemory.formattedContextBlock(from: conversationHistory, maxTurns: 6) {
            contextParts.append(convBlock)
        }
        contextParts.append("Current User Voice Command: \(transcript)")
        let activeAppName = snapshot?.frontmostAppName ?? fallbackAppName
        let activeWindowTitle = snapshot?.activeWindowTitle ?? fallbackWindowTitle
        if let activeAppName, !activeAppName.isEmpty {
            contextParts.append("Active Mac App: \(activeAppName)")
        }
        if let activeWindowTitle, !activeWindowTitle.isEmpty {
            contextParts.append("Active Window: \(activeWindowTitle)")
        }
        if includePlan, let snapshot {
            let openApps = snapshot.openApps.prefix(12).map { $0.isFrontmost ? "\($0.name)[active]" : $0.name }.joined(separator: ", ")
            if !openApps.isEmpty {
                contextParts.append("Open Mac Apps: \(openApps)")
            }
            if !snapshot.mediaStatus.activeAudioApps.isEmpty {
                contextParts.append("Audio Playing In: \(snapshot.mediaStatus.activeAudioApps.joined(separator: ", "))")
            }
            if !snapshot.browserTabs.isEmpty {
                let tabs = snapshot.browserTabs.prefix(8).map { tab -> String in
                    let tag = tab.mediaStatus == .playing ? " [PLAYING]" : ""
                    return "\(tab.browserName)#\(tab.tabIndex): \(tab.title)\(tag)"
                }.joined(separator: " | ")
                contextParts.append("Open Browser Tabs: \(tabs)")
            }
        }
        if includePlan {
            let menuHints: [MenuBarItem] = await MainActor.run {
                guard let pid = TargetAppTracker.shared.resolveTargetPID() else { return [] }
                let all = MenuBarService.menuItems(forPID: pid, bundleID: snapshot?.frontmostAppBundleID)
                return MenuBarService.relevantItems(for: transcript, in: all, maxCount: 6)
            }
            if !menuHints.isEmpty {
                let formatted = menuHints.map(\.displayPath).joined(separator: " | ")
                contextParts.append("Relevant Active App Menu Commands: \(formatted)")
            }
        }
        let context = contextParts.joined(separator: "\n")

        let systemPrompt: String
        if includePlan {
            systemPrompt = """
            Extract the clean text/query payload, resolve any follow-up references, AND decompose macOS voice commands into a compact 1-5 step plan as JSON:
            {"text_to_type": string|null, "site": string|null, "url": string|null, "app_query": string|null, "resolved_goal": string|null, "steps": [...]}
            Step schema (use ONLY these two step kinds):
            1. Native OS / Built-In Apple App Tool step (executes in ~80ms, $0 vision cost — ALWAYS prefer over clicking UI!):
               {"kind":"native","op":"...","target":string|null,"site":string|null,"query":string|null,"browser":string|null,"tab_index":int|null,"only_playing":bool|null,"date":string|null,"view":string|null,"title":string|null,"body":string|null,"to":string[]|null,"subject":string|null,"duration_minutes":int|null,"days":int|null,"folder":string|null,"list_name":string|null,"only_unread":bool|null,"menu_path":string[]|null}
               Core OS ops:
               - open_app / quit_app (target=app name) | open_url (target=https://...) | site_search (site=youtube|google|amazon|github|reddit|wikipedia|maps|linkedin|x|gmail, query=...)
               - switch_tab (browser/query/tab_index/only_playing) | close_tab | media_pause | media_resume
               - gesture (target=mission_control|app_expose|show_desktop|space_left|space_right|switch_app|cycle_window|zoom_in|zoom_out|zoom_reset|scroll_down|scroll_up|scroll_left|scroll_right|page_down|page_up|scroll_to_top|scroll_to_bottom|copy|paste|cut|undo|redo|select_all|save|quick_look|look_up|screenshot_full|screenshot_selection|exit_full_screen)
               - window_control (target=minimize|close_window|new_window|hide_app|quit_app|fullscreen|tile_left|tile_right|maximize)
               - open_folder (target=Home|Desktop|Downloads|Documents|Applications) | open_settings (target=wifi|bluetooth|sound|displays|battery|appearance|privacy|accessibility|keyboard|network|general)
               - menu_bar_action (menu_path=["View","Go to Date…"], target=optional app name) — triggers ANY menu command listed in Relevant Active App Menu Commands directly!
               Built-in Apple App 1-step Tools (use Current Local Date & Time to resolve relative dates like "tomorrow", "next Sunday", "Jan 15" into YYYY-MM-DD or YYYY-MM-DDTHH:MM!):
               - calendar_view_date (date="YYYY-MM-DD", view="day|week|month|year"|null) — opens Calendar directly to that exact date!
               - calendar_switch_view (view="day|week|month|year")
               - calendar_create_event (title=..., date="YYYY-MM-DDTHH:MM", duration_minutes=60, body=notes)
               - calendar_update_event (target=existing event title e.g. "New Event", title=new event title, date="YYYY-MM-DD"|null, new_date="YYYY-MM-DDTHH:MM"|null) — renames/reschedules a Calendar event in 1 step!
               - calendar_read_events (date="YYYY-MM-DD", days=1) — answers "what's on my calendar..." natively with 0 screenshots!
               - notes_create (title=..., body=..., folder=null) | notes_open (query=...) | notes_append (title=..., body=text to append)
               - reminders_create (title=..., date="YYYY-MM-DD" or "YYYY-MM-DDTHH:MM"|null, list_name=null, body=notes) | reminders_list (list_name=null)
               - mail_compose (to=["email"], subject=..., body=...) | mail_read_recent (query=null, only_unread=bool)
               - messages_compose (target=recipient name/phone/email, body=optional text)
               - finder_reveal_latest_download | finder_new_folder (title=folder name, folder=optional Desktop/Documents/Downloads) | finder_get_info
               - contacts_find (query=person name)
            2. Visual UI step (hands ONE focused sub-goal to the Vision Decision Model):
               {"kind":"visual","focus":"short concrete visual action on screen","text_to_type":string|null,"press_return":bool|null,"replace_existing":bool|null}
               - When renaming or editing an existing text field visually, ALWAYS set "text_to_type" to the new value AND "replace_existing":true (so it selects all & replaces the old text)!
            Rules:
            - ALWAYS prefer a single Built-in Apple App Tool (e.g. calendar_view_date, notes_create, reminders_create, mail_compose) or menu_bar_action over visual clicking!
            - STOP as soon as the user's exact request is satisfied. NEVER invent extra unrequested follow-up steps (e.g., if the user asks for 1 thing like opening a date, renaming an event, or creating a note, emit ONLY 1 step!).
            - For making a VIDEO full screen, ALWAYS emit a visual step with focus "double-click the video player to make it full screen".
            - Use RECENT CONVERSATION and Active Window to resolve pronouns/follow-ups ("this", "that", "it", "another set similar to this").
            - If the user is asking a pure question about what's on screen (not Calendar/Reminders/Mail/Contacts data), set steps=[] and text_to_type=null.
            Return ONLY valid JSON, no markdown fences.
            """
        } else {
            systemPrompt = """
            Extract the clean text/query payload AND resolve any conversational follow-up references from a macOS voice command as compact JSON:
            {"text_to_type": string|null, "site": string|null, "url": string|null, "app_query": string|null, "resolved_goal": string|null}
            Rules:
            - Use RECENT CONVERSATION and Active Window to resolve pronouns/follow-ups like "this", "that", "it", "another set similar to this", "same genre", "play one like that", "by them".
            - Also fix obvious voice-recognition slips using context (e.g. "find another set similar to this and late" -> "play it").
            - text_to_type: concrete, ready-to-type query, song/music/video query, new field/rename value, or message to type ONLY when the user wants to search, find, play, type, rename, edit a field, or send text. Strip ALL conversational filler ("for me", "for us", "please", "right now", "rename it to", "change title to", "play me some", "search for", "on Apple Music", "on Spotify", "on YouTube") — e.g. "rename it to Team Sync" -> "Team Sync", "play jazz for me on Apple Music" -> "jazz". NEVER output vague placeholders like "another", "similar", "this", "that", "it" — replace them with the concrete genre/artist/topic from conversation or window context (e.g. "Afro House DJ set" or "Melodic Techno live DJ set"). If the user is simply asking an informational question (e.g. "what is this genre about", "who are famous artists in this genre", "tell me more about it"), return text_to_type=null!
            - site: lowercase site key if searching/finding media on a website (youtube, google, amazon, github, reddit, wikipedia, maps, linkedin, x). If the user is currently on YouTube or continuing a YouTube/DJ-set/video conversation and asks to find/play another video or set, return site="youtube". Otherwise null.
            - url: full https:// URL only if user named a specific domain/website to open else null.
            - app_query: app name user wants to find/open if non-standard else null.
            - resolved_goal: If the command relies on prior conversation or active window references (or had a clear ASR slip), write a short, self-contained rewritten goal (e.g. "Search YouTube for Melodic Techno DJ set and play one", or "Explain who the top artists in Afro House are"). Otherwise null.
            Return ONLY valid JSON, no markdown fences.
            """
        }

        let body = PayloadChatRequest(
            model: includePlan ? plannerModelName : modelName,
            temperature: 0.0,
            maxTokens: includePlan ? 320 : 150,
            messages: [
                .init(role: "system", content: systemPrompt),
                .init(role: "user", content: context)
            ]
        )

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            req.httpBody = try encoder.encode(body)
            let (data, response) = try await httpClient.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return localFallback
            }
            let decoded = try JSONDecoder().decode(PayloadChatResponse.self, from: data)
            guard let rawContent = decoded.choices.first?.message.content else {
                return localFallback
            }
            if let parsed = Self.parseJSONPayload(rawContent) {
                return parsed
            }
            return localFallback
        } catch {
            return localFallback
        }
    }

    public static func parseJSONPayload(_ raw: String) -> ExtractedTextPayload? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            cleaned = cleaned.replacingOccurrences(of: "```json", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") else {
            return nil
        }
        let slice = String(cleaned[start...end])
        guard let data = slice.data(using: .utf8),
              let wire = try? JSONDecoder().decode(WirePayload.self, from: data) else {
            return nil
        }
        func cleanField(_ s: String?) -> String? {
            guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s.lowercased() != "null", s.lowercased() != "none" else {
                return nil
            }
            return s
        }
        let rawText = cleanField(wire.textToType)
        let safeText = rawText.flatMap { CandidateActionPlanner.isVagueAnaphoricQuery($0) ? nil : $0 }
        let parsedSteps: [MicroPlanStep] = (wire.steps ?? []).prefix(6).compactMap { step -> MicroPlanStep? in
            let kind = (step.kind ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if kind == "native" {
                let op = (step.op ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                switch op {
                case "open_app":
                    guard let target = cleanField(step.target) else { return nil }
                    return .native(.openApp(name: target))
                case "quit_app", "close_app":
                    guard let target = cleanField(step.target) else { return nil }
                    return .native(.quitApp(name: target))
                case "open_url":
                    guard let target = cleanField(step.target) else { return nil }
                    return .native(.openURL(url: target))
                case "site_search":
                    guard let site = cleanField(step.site)?.lowercased(),
                          let query = cleanField(step.query ?? step.target),
                          !CandidateActionPlanner.isVagueAnaphoricQuery(query) else { return nil }
                    return .native(.siteSearch(site: site, query: query))
                case "switch_tab":
                    return .native(.switchTab(
                        browser: cleanField(step.browser),
                        query: cleanField(step.query ?? step.target),
                        tabIndex: step.tabIndex,
                        onlyPlaying: step.onlyPlaying ?? false
                    ))
                case "close_tab":
                    return .native(.closeTab)
                case "media_pause", "pause_media":
                    return .native(.mediaPause)
                case "media_resume", "resume_media":
                    return .native(.mediaResume)
                case "gesture":
                    guard let rawTarget = cleanField(step.target)?.lowercased(),
                          let gestureOp = MacShortcut.MacGestureOp(rawValue: rawTarget) else { return nil }
                    return .native(.gesture(gestureOp))
                case "window_control":
                    guard let rawTarget = cleanField(step.target)?.lowercased(),
                          let winOp = MacShortcut.WindowControlOp(rawValue: rawTarget) else { return nil }
                    return .native(.windowControl(winOp))
                case "open_folder":
                    guard let target = cleanField(step.target) else { return nil }
                    return .native(.openFolder(folder: target))
                case "open_settings", "open_settings_pane":
                    guard let target = cleanField(step.target)?.lowercased() else { return nil }
                    return .native(.openSettingsPane(pane: target))
                case "menu_bar_action", "menu_action":
                    let path = (step.menuPath ?? []).compactMap(cleanField)
                    guard path.count >= 2 else { return nil }
                    return .native(.menuBarAction(path: path, appName: cleanField(step.target)))
                case "calendar_view_date":
                    guard let date = cleanField(step.date ?? step.target) else { return nil }
                    return .native(.nativeTool(.calendarViewDate(dateISO: date, view: cleanField(step.view))))
                case "calendar_switch_view":
                    guard let view = cleanField(step.view ?? step.target) else { return nil }
                    return .native(.nativeTool(.calendarSwitchView(view: view)))
                case "calendar_create_event":
                    guard let title = cleanField(step.title ?? step.target),
                          let date = cleanField(step.date) else { return nil }
                    return .native(.nativeTool(.calendarCreateEvent(
                        title: title,
                        startISO: date,
                        durationMinutes: step.durationMinutes,
                        calendarName: cleanField(step.listName),
                        notes: cleanField(step.body)
                    )))
                case "calendar_update_event", "calendar_rename_event":
                    guard let oldTitle = cleanField(step.target ?? step.query) else { return nil }
                    return .native(.nativeTool(.calendarUpdateEvent(
                        oldTitle: oldTitle,
                        newTitle: cleanField(step.title),
                        dateISO: cleanField(step.date),
                        newStartISO: cleanField(step.newDate)
                    )))
                case "calendar_read_events":
                    guard let date = cleanField(step.date ?? step.target) else { return nil }
                    return .native(.nativeTool(.calendarReadEvents(dateISO: date, days: step.days)))
                case "notes_create":
                    let title = cleanField(step.title ?? step.target) ?? "New Note"
                    let body = cleanField(step.body) ?? ""
                    return .native(.nativeTool(.notesCreate(title: title, body: body, folder: cleanField(step.folder))))
                case "notes_open":
                    guard let q = cleanField(step.query ?? step.title ?? step.target) else { return nil }
                    return .native(.nativeTool(.notesOpen(query: q)))
                case "notes_append":
                    guard let title = cleanField(step.title ?? step.target),
                          let body = cleanField(step.body ?? step.textToType) else { return nil }
                    return .native(.nativeTool(.notesAppend(title: title, text: body)))
                case "reminders_create":
                    guard let title = cleanField(step.title ?? step.target) else { return nil }
                    return .native(.nativeTool(.remindersCreate(
                        title: title,
                        dueISO: cleanField(step.date),
                        listName: cleanField(step.listName),
                        notes: cleanField(step.body)
                    )))
                case "reminders_list":
                    return .native(.nativeTool(.remindersList(listName: cleanField(step.listName ?? step.target))))
                case "mail_compose":
                    let recipients = (step.to ?? []).compactMap(cleanField)
                    let subject = cleanField(step.subject ?? step.title) ?? ""
                    let body = cleanField(step.body) ?? ""
                    return .native(.nativeTool(.mailCompose(to: recipients, subject: subject, body: body)))
                case "mail_read_recent":
                    return .native(.nativeTool(.mailReadRecent(
                        query: cleanField(step.query ?? step.target),
                        onlyUnread: step.onlyUnread ?? false,
                        limit: nil
                    )))
                case "messages_compose":
                    guard let recipient = cleanField(step.target ?? step.to?.first) else { return nil }
                    return .native(.nativeTool(.messagesCompose(recipient: recipient, body: cleanField(step.body))))
                case "finder_reveal_latest_download":
                    return .native(.nativeTool(.finderRevealLatestDownload))
                case "finder_new_folder":
                    guard let name = cleanField(step.title ?? step.target) else { return nil }
                    return .native(.nativeTool(.finderNewFolder(name: name, inFolder: cleanField(step.folder))))
                case "finder_get_info":
                    return .native(.nativeTool(.finderGetSelectionInfo))
                case "contacts_find":
                    guard let q = cleanField(step.query ?? step.target) else { return nil }
                    return .native(.nativeTool(.contactsFind(query: q)))
                default:
                    return nil
                }
            } else if kind == "visual" {
                guard let focus = cleanField(step.focus ?? step.target) else { return nil }
                let stepText = cleanField(step.textToType).flatMap {
                    CandidateActionPlanner.isVagueAnaphoricQuery($0) ? nil : $0
                }
                return .visual(
                    focus: focus,
                    textToType: stepText,
                    pressReturn: step.pressReturn ?? true,
                    replaceExisting: step.replaceExisting ?? false
                )
            }
            return nil
        }

        return ExtractedTextPayload(
            textToType: safeText,
            site: cleanField(wire.site)?.lowercased(),
            url: cleanField(wire.url),
            appQuery: cleanField(wire.appQuery),
            resolvedGoal: cleanField(wire.resolvedGoal),
            steps: parsedSteps
        )
    }

    public static func localExtract(from transcript: String) -> ExtractedTextPayload {
        let directSearch = CandidateActionPlanner.extractDirectSearchCandidate(from: transcript, snapshot: nil)
        let textToType = directSearch?.query ?? CandidateActionPlanner.extractTextToType(from: transcript)
        let url = CandidateActionPlanner.extractURL(from: transcript)
        return ExtractedTextPayload(
            textToType: textToType,
            site: directSearch?.site,
            url: url,
            appQuery: nil,
            resolvedGoal: nil
        )
    }

    private struct PayloadChatRequest: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }
        let model: String
        let temperature: Double
        let maxTokens: Int
        let messages: [Message]

        enum CodingKeys: String, CodingKey {
            case model, temperature, messages
            case maxTokens = "max_tokens"
        }
    }

    private struct PayloadChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }
            let message: Message
        }
        let choices: [Choice]
    }

    private struct WirePlanStep: Decodable {
        let kind: String?
        let op: String?
        let target: String?
        let site: String?
        let query: String?
        let browser: String?
        let tabIndex: Int?
        let onlyPlaying: Bool?
        let focus: String?
        let textToType: String?
        let pressReturn: Bool?
        let replaceExisting: Bool?
        let date: String?
        let newDate: String?
        let view: String?
        let title: String?
        let body: String?
        let to: [String]?
        let subject: String?
        let durationMinutes: Int?
        let days: Int?
        let folder: String?
        let listName: String?
        let onlyUnread: Bool?
        let menuPath: [String]?

        enum CodingKeys: String, CodingKey {
            case kind, op, target, site, query, browser, focus
            case date, view, title, body, to, subject, days, folder
            case newDate = "new_date"
            case tabIndex = "tab_index"
            case onlyPlaying = "only_playing"
            case textToType = "text_to_type"
            case pressReturn = "press_return"
            case replaceExisting = "replace_existing"
            case durationMinutes = "duration_minutes"
            case listName = "list_name"
            case onlyUnread = "only_unread"
            case menuPath = "menu_path"
        }
    }

    private struct WirePayload: Decodable {
        let textToType: String?
        let site: String?
        let url: String?
        let appQuery: String?
        let resolvedGoal: String?
        let steps: [WirePlanStep]?

        enum CodingKeys: String, CodingKey {
            case textToType = "text_to_type"
            case site
            case url
            case appQuery = "app_query"
            case resolvedGoal = "resolved_goal"
            case steps
        }
    }
}
