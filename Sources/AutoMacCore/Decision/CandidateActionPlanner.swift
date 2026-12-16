import Foundation

public enum VisualBoxGesture: Equatable, Sendable {
    case click(button: MouseButton = .left, clickCount: Int = 1, modifiers: [KeyModifier] = [])
    case hover
    case clickAndType(text: String, pressReturn: Bool = true, replaceExisting: Bool = false)
    case dragToBox(destinationBoxQuestionKey: String)
    case scroll(deltaX: Int, deltaY: Int)
}

public struct CandidateActionOption: Sendable {
    public let key: String
    public let description: String
    public let action: MacAction?
    public let visualBoxQuestionKey: String?
    public let visualBoxGesture: VisualBoxGesture?

    public var usesVisualBox: Bool {
        visualBoxQuestionKey != nil
    }

    public var typeTextAfterBoxClick: String? {
        if case let .clickAndType(text, _, _) = visualBoxGesture { return text }
        return nil
    }

    public var pressReturnAfterBoxType: Bool {
        if case let .clickAndType(_, pressReturn, _) = visualBoxGesture { return pressReturn }
        return true
    }

    public var replaceExistingAfterBoxClick: Bool {
        if case let .clickAndType(_, _, replace) = visualBoxGesture { return replace }
        return false
    }

    public var secondaryBoxQuestionKey: String? {
        if case let .dragToBox(destKey) = visualBoxGesture { return destKey }
        return nil
    }

    public init(
        key: String,
        description: String,
        action: MacAction?,
        visualBoxQuestionKey: String? = nil,
        visualBoxGesture: VisualBoxGesture? = nil,
        typeTextAfterBoxClick: String? = nil,
        pressReturnAfterBoxType: Bool = true,
        replaceExistingAfterBoxClick: Bool = false
    ) {
        self.key = key
        self.description = description
        self.action = action
        self.visualBoxQuestionKey = visualBoxQuestionKey
        if let visualBoxGesture {
            self.visualBoxGesture = visualBoxGesture
        } else if let text = typeTextAfterBoxClick {
            self.visualBoxGesture = .clickAndType(
                text: text,
                pressReturn: pressReturnAfterBoxType,
                replaceExisting: replaceExistingAfterBoxClick
            )
        } else if visualBoxQuestionKey != nil {
            self.visualBoxGesture = .click(button: .left, clickCount: 1, modifiers: [])
        } else {
            self.visualBoxGesture = nil
        }
    }
}

/// Builds a compact, goal-aware, history-pruned set of candidate native macOS actions
/// for OpenRouter's `/api/v1/decisions` `choice` question primitive.
public enum CandidateActionPlanner {
    public static func buildCandidates(
        for request: DecisionRequest,
        supportsBoxQuestion: Bool,
        installedAppNames: [String]? = nil,
        maxOptions: Int = 16
    ) -> [CandidateActionOption] {
        var options: [CandidateActionOption] = []
        var usedKeys: Set<String> = []

        let goal = request.goal
        let focusHint = request.visualFocusHint
        let effectiveGoalText = focusHint ?? goal
        let loweredGoal = effectiveGoalText.lowercased()
        let frontAppLower = request.screen.frontmostAppName?.lowercased() ?? ""

        // Track already-succeeded actions so we prune redundant launches/navigations/typing,
        // AND track consecutively failed/unverified actions since the last successful step so
        // System 1 decision models NEVER get stuck repeating ANY failed no-op (e.g. browser_tab_close x3 or press_escape x3)!
        let succeededActions: [MacAction] = request.history.compactMap { step in
            guard step.result?.succeeded == true else { return nil }
            return step.action
        }
        var recentlyFailedActions: [MacAction] = []
        for step in request.history.reversed() {
            let failed = step.status == .failed || step.verified == false || step.result?.succeeded == false
            if failed {
                recentlyFailedActions.append(step.action)
            } else {
                break
            }
        }
        func wasRecentlyFailed(_ action: MacAction?) -> Bool {
            guard let action else { return false }
            switch action {
            case .wait, .done, .fail:
                return false
            default:
                return recentlyFailedActions.contains(action)
            }
        }

        // Anti-stutter guard: if the last 2 consecutive steps ALREADY performed the exact same click gesture
        // within ±28 normalized units of the same (x, y) spot, prune that repeated click (while still allowing
        // a different gesture like double-click or right-click at that spot).
        var stuckClicks: [(x: Double, y: Double, button: MouseButton, clickCount: Int, modifiers: [KeyModifier])] = []
        let recentTwoClicks: [(x: Double, y: Double, button: MouseButton, clickCount: Int, modifiers: [KeyModifier])] = request.history.suffix(2).compactMap { step in
            if case let .click(x, y, button, clickCount, modifiers) = step.action {
                return (x, y, button, clickCount, modifiers)
            }
            return nil
        }
        if recentTwoClicks.count == 2,
           recentTwoClicks[0].button == recentTwoClicks[1].button,
           recentTwoClicks[0].clickCount == recentTwoClicks[1].clickCount,
           recentTwoClicks[0].modifiers == recentTwoClicks[1].modifiers,
           hypot(recentTwoClicks[0].x - recentTwoClicks[1].x, recentTwoClicks[0].y - recentTwoClicks[1].y) <= 28 {
            stuckClicks.append(recentTwoClicks[1])
        }
        func isNearStuckClick(_ action: MacAction?) -> Bool {
            guard !stuckClicks.isEmpty, case let .click(x, y, button, clickCount, modifiers) = action else { return false }
            return stuckClicks.contains {
                $0.button == button && $0.clickCount == clickCount && $0.modifiers == modifiers
                    && hypot($0.x - x, $0.y - y) <= 28
            }
        }

        func add(_ option: CandidateActionOption) {
            guard options.count < maxOptions, !usedKeys.contains(option.key) else { return }
            if wasRecentlyFailed(option.action) || isNearStuckClick(option.action) { return }
            usedKeys.insert(option.key)
            options.append(option)
        }

        func addIfNotRecentlyFailed(_ option: CandidateActionOption) {
            add(option)
        }

        func alreadyOpenedURL(_ url: String) -> Bool {
            let target = url.lowercased()
            return succeededActions.contains { action in
                if case .openURL(let prev) = action {
                    return prev.lowercased() == target
                }
                return false
            }
        }

        func alreadyTyped(_ text: String) -> Bool {
            let target = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return succeededActions.contains { action in
                switch action {
                case .typeText(let prev, _):
                    return prev.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target
                case .clickAndType(_, _, let prev, _, _):
                    return prev.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target
                default:
                    return false
                }
            }
        }

        let alreadyPausedMedia = succeededActions.contains { action in
            if case .shortcut(.youtubePlayback(let intent)) = action, intent.pause { return true }
            return false
        }
        let alreadyResumedMedia = succeededActions.contains { action in
            if case .shortcut(.youtubePlayback(let intent)) = action, !intent.pause { return true }
            return false
        }
        func alreadyPerformedSearch(query: String) -> Bool {
            let target = query.lowercased()
            return succeededActions.contains { action in
                switch action {
                case .shortcut(.siteSearch(_, let q)), .shortcut(.webSearch(let q)):
                    return q.lowercased() == target
                case .shortcut(.navigate(let url, _, true)):
                    return url.removingPercentEncoding?.lowercased().contains(target) == true
                default:
                    return false
                }
            }
        }
        func alreadySwitchedTab(browser: String?, tabIndex: Int?, onlyPlaying: Bool) -> Bool {
            succeededActions.contains { action in
                guard case .shortcut(.switchTab(let b, _, let idx, let playing)) = action else { return false }
                if onlyPlaying && playing { return true }
                if let tabIndex, idx == tabIndex, (browser == nil || b?.caseInsensitiveCompare(browser ?? "") == .orderedSame) {
                    return true
                }
                return false
            }
        }

        let snapshot = request.screen.systemSnapshot
        let openAppNames = snapshot?.openApps.map(\.name) ?? []
        let installedList = installedAppNames ?? snapshot?.installedAppsSample ?? []

        // 0-. Explicit App Close / Quit Actions (highest priority when user asks to close/quit a named app like "Close the cursor app"!)
        let appsToQuit = extractAppsToQuit(from: goal, openApps: openAppNames, installedApps: installedList)
        let pendingQuits = pendingQuitApps(for: goal, snapshot: snapshot, history: request.history, installedApps: installedList)
        for appName in pendingQuits.prefix(3) {
            let slug = sanitizeKey(appName)
            add(CandidateActionOption(
                key: "quit_app_\(slug)",
                description: "Quit/close macOS app \"\(appName)\" cleanly right now (works natively across all Spaces without switching windows).",
                action: .shortcut(.quitApp(name: appName))
            ))
        }

        // 0--. Direct Screen Answer (highest priority for questions about what's ALREADY visible on screen)
        let isQuestionGoal = DoneSignalBuilder.goalExpectsSpokenResponse(goal)
        let explicitlyWantsSearchOrType = loweredGoal.contains("search")
            || loweredGoal.contains("google")
            || loweredGoal.contains("type ")
            || loweredGoal.contains("write ")
            || loweredGoal.contains("look up")
            || loweredGoal.contains("play ")
        if isQuestionGoal && pendingQuits.isEmpty && focusHint == nil {
            add(CandidateActionOption(
                key: "answer_from_screen",
                description: "The relevant content for the user's question (\"\(goal)\") is ALREADY visible on screen — read the screen and answer concisely right now (do NOT type the question into a search bar!).",
                action: .done(summary: "")
            ))
        }

        // 0. Live Media / Playback Controls (highest priority when audio is playing or goal mentions pause/play/audio/video!)
        let activeAudioApps = snapshot?.mediaStatus.activeAudioApps ?? []
        let browserTabs = snapshot?.browserTabs ?? []
        let playingTabs = browserTabs.filter { $0.mediaStatus == .playing }
        let wantsMediaControl = loweredGoal.contains("pause") || loweredGoal.contains("resume")
            || loweredGoal.contains("unpause") || loweredGoal.contains("stop the")
            || loweredGoal.contains("audio") || loweredGoal.contains("sound")
            || loweredGoal.contains("video") || loweredGoal.contains("music")
            || loweredGoal.contains("mute")

        if wantsMediaControl || !activeAudioApps.isEmpty || !playingTabs.isEmpty {
            let wantsPause = loweredGoal.contains("pause") || loweredGoal.contains("stop")
            let wantsResume = loweredGoal.contains("resume") || loweredGoal.contains("unpause")
            let audioDesc = activeAudioApps.isEmpty
                ? "currently active media playback"
                : "currently playing audio in \(activeAudioApps.joined(separator: ", "))"

            if !alreadyPausedMedia && (wantsPause || (!wantsResume && (!activeAudioApps.isEmpty || !playingTabs.isEmpty))) {
                add(CandidateActionOption(
                    key: "media_pause_active",
                    description: "Pause \(audioDesc) directly using native macOS media/player controls (no tab hunting or clicking needed).",
                    action: .shortcut(.youtubePlayback(YouTubeIntent(pause: true, explicit: true)))
                ))
            }
            if !alreadyResumedMedia && wantsResume {
                add(CandidateActionOption(
                    key: "media_resume_active",
                    description: "Resume \(audioDesc) directly using native macOS media/player controls.",
                    action: .shortcut(.youtubePlayback(YouTubeIntent(pause: false, explicit: true)))
                ))
            }
            if !alreadyPausedMedia && !alreadySwitchedTab(browser: nil, tabIndex: nil, onlyPlaying: true)
                && (!playingTabs.isEmpty || (!activeAudioApps.isEmpty && wantsMediaControl)) {
                let tabHint = playingTabs.first.map { "\($0.browserName) Tab \($0.tabIndex): \"\($0.title)\"" }
                    ?? activeAudioApps.joined(separator: ", ")
                add(CandidateActionOption(
                    key: "switch_tab_playing",
                    description: "Switch directly to the browser tab currently playing audio (\(tabHint)).",
                    action: .shortcut(.switchTab(browser: playingTabs.first?.browserName, query: nil, tabIndex: playingTabs.first?.tabIndex, onlyPlaying: true))
                ))
            }
        }

        // 0a. Direct Video / Site Search Shortcut (prefer parallel micro-extractor payload when available;
        //     skip auto-extracting from outer goal when scoped to a focused visual sub-step!)
        let extractedSiteSearch: (site: String, query: String)? = {
            if let site = request.extractedPayload?.site, let q = request.extractedPayload?.textToType, !site.isEmpty, !q.isEmpty {
                return (site, q)
            }
            guard focusHint == nil else { return nil }
            return extractDirectSearchCandidate(from: goal, snapshot: snapshot)
        }()
        if let directSearch = extractedSiteSearch,
           !alreadyPerformedSearch(query: directSearch.query) {
            let key = "site_search_\(sanitizeKey(directSearch.site))"
            let prettySite = directSearch.site == "youtube" ? "YouTube" : directSearch.site.capitalized
            add(CandidateActionOption(
                key: key,
                description: "Search \(prettySite) directly for \"\(directSearch.query)\" in the browser (1 fast step).",
                action: .shortcut(.siteSearch(site: directSearch.site, query: directSearch.query))
            ))
        }

        // 0b. Direct Open Browser Tab Switches (from live cross-Space browserTabs so the model never confuses tabs!)
        if !browserTabs.isEmpty {
            let goalWords = loweredGoal
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 3 && !["the", "and", "for", "tab", "open", "switch", "with", "that", "this", "from"].contains($0) }

            let rankedTabs = browserTabs
                .filter { !$0.isActive || $0.onOtherSpace || ($0.browserName.lowercased() != frontAppLower) }
                .filter { !alreadySwitchedTab(browser: $0.browserName, tabIndex: $0.tabIndex, onlyPlaying: false) }
                .map { tab -> (BrowserTabInfo, Int) in
                    let titleLower = tab.title.lowercased()
                    let urlLower = (tab.url ?? "").lowercased()
                    let browserLower = tab.browserName.lowercased()
                    var score = 0
                    if tab.mediaStatus == .playing && wantsMediaControl && !alreadyPausedMedia { score += 50 }
                    else if tab.mediaStatus == .playing { score += 10 }
                    for w in goalWords {
                        if titleLower.contains(w) { score += 25 }
                        if urlLower.contains(w) { score += 20 }
                        if browserLower.contains(w) { score += 10 }
                    }
                    return (tab, score)
                }
                .filter { $0.1 > 0 }
                .sorted { $0.1 > $1.1 }

            for (tab, _) in rankedTabs.prefix(4) {
                let statusTag: String = {
                    var tags: [String] = []
                    if tab.mediaStatus == .playing { tags.append("PLAYING AUDIO") }
                    else if tab.mediaStatus == .muted { tags.append("MUTED") }
                    if tab.onOtherSpace { tags.append("other space") }
                    return tags.isEmpty ? "" : " [\(tags.joined(separator: ", "))]"
                }()
                let key = "switch_tab_\(sanitizeKey(tab.browserName))_\(tab.windowIndex)_\(tab.tabIndex)"
                add(CandidateActionOption(
                    key: key,
                    description: "Switch to \(tab.browserName) Tab \(tab.tabIndex)\(statusTag): \"\(tab.title)\".",
                    action: .shortcut(.switchTab(browser: tab.browserName, query: tab.title, tabIndex: tab.tabIndex, onlyPlaying: tab.mediaStatus == .playing))
                ))
            }
        }

        // 1. Contextual URL launch (pruned if already opened, OR skipped for pause/resume/close/switch-tab goals!)
        let skipURLLaunchForControlGoal = focusHint == nil && (
            loweredGoal.contains("pause") || loweredGoal.contains("resume") || loweredGoal.contains("unpause")
                || loweredGoal.contains("close") || loweredGoal.contains("switch to") || loweredGoal.contains("mute")
        )
        let candidateURL = request.extractedPayload?.url.flatMap { $0.isEmpty ? nil : $0 }
            ?? (!skipURLLaunchForControlGoal && focusHint == nil ? extractURL(from: goal) : nil)
        if let url = candidateURL, !alreadyOpenedURL(url) {
            let normalizedURL = url.contains("://") ? url : "https://\(url)"
            add(CandidateActionOption(
                key: "open_url",
                description: "Open URL \(normalizedURL) in the default macOS browser.",
                action: .openURL(url: normalizedURL)
            ))
        }

        // 2. Contextual App launches (pruned if already frontmost or requested to be closed!)
        let quitSetLower = Set(appsToQuit.map { $0.lowercased() })
        var candidateApps: [String] = []
        if focusHint == nil {
            for matched in matchApps(in: loweredGoal, installedApps: installedList) {
                if !candidateApps.contains(matched) && !quitSetLower.contains(matched.lowercased()) {
                    candidateApps.append(matched)
                }
            }
        }
        for appName in candidateApps.prefix(3) {
            if quitSetLower.contains(appName.lowercased()) { continue }
            if !frontAppLower.isEmpty && (frontAppLower == appName.lowercased() || frontAppLower.contains(appName.lowercased()) || appName.lowercased().contains(frontAppLower)) {
                continue
            }
            let slug = sanitizeKey(appName)
            add(CandidateActionOption(
                key: "open_app_\(slug)",
                description: "Launch or bring macOS app \"\(appName)\" to the front.",
                action: .openApp(name: appName)
            ))
        }

        // 3. Contextual text to type / field edit & rename (parallel micro-extractor's clean text takes priority!)
        //    Never synthesize text-to-type for pure screen questions unless user asked to search/type/play/edit.
        let isFieldEditGoal = loweredGoal.contains("rename")
            || loweredGoal.contains("replace")
            || loweredGoal.contains("change the name")
            || loweredGoal.contains("change name")
            || loweredGoal.contains("change the title")
            || loweredGoal.contains("change title")
            || loweredGoal.contains("change the subject")
            || loweredGoal.contains("change subject")
            || loweredGoal.contains("set the title")
            || loweredGoal.contains("set title")
            || loweredGoal.contains("set the name")
            || loweredGoal.contains("set name")
            || loweredGoal.contains("edit the ")
            || loweredGoal.contains("edit this ")
            || loweredGoal.contains("update the title")
            || loweredGoal.contains("update the name")
            || loweredGoal.contains("call it ")
            || loweredGoal.contains("name it ")
            || (request.extractedPayload?.replaceExisting == true)

        let allowTextExtraction = !isQuestionGoal || explicitlyWantsSearchOrType || isFieldEditGoal
        let extractedText: String? = allowTextExtraction
            ? (request.extractedPayload?.textToType.flatMap { $0.isEmpty ? nil : $0 }
                ?? extractTextToType(from: effectiveGoalText))
            : nil
        let pendingTextToType: String? = extractedText.flatMap { alreadyTyped($0) ? nil : $0 }
        if let textToType = pendingTextToType {
            let preview = textToType.count > 48 ? String(textToType.prefix(48)) + "..." : textToType
            let shouldPressReturn = request.extractedPayload?.pressReturn ?? true
            let shouldReplace = isFieldEditGoal
            let returnDesc = shouldPressReturn ? " and press Return" : ""
            let typedPayload = shouldPressReturn ? "\(textToType)\n" : textToType
            let actionVerb = shouldReplace ? "select all (⌘A), clear, and replace with" : "type"

            if let focusedInput = request.screen.focusedTextInputLabel, !focusedInput.isEmpty {
                add(CandidateActionOption(
                    key: "type_goal_text",
                    description: "The editable field (\"\(focusedInput)\") is ALREADY focused — \(actionVerb) \"\(preview)\"\(returnDesc) right now (do NOT click the field again).",
                    action: .typeText(text: typedPayload, replaceExisting: shouldReplace)
                ))
            }

            if let inputEl = request.screen.uiElements.first(where: { $0.isTextInput }) {
                add(CandidateActionOption(
                    key: "click_and_type_ui_\(inputEl.index)",
                    description: "Click [\(inputEl.index)] \(inputEl.shortRoleName) \"\(inputEl.label)\", \(actionVerb) \"\(preview)\"\(returnDesc).",
                    action: .clickAndType(
                        x: inputEl.normalizedCenter.x,
                        y: inputEl.normalizedCenter.y,
                        text: textToType,
                        pressReturn: shouldPressReturn,
                        replaceExisting: shouldReplace
                    )
                ))
            }

            if supportsBoxQuestion {
                let boxKey = shouldReplace ? "box_edit_field" : "box_search_input"
                let optionKey = shouldReplace ? "click_box_edit_and_type" : "click_box_search_and_type"
                let targetLabel = focusHint ?? (shouldReplace ? "the editable title/rename field (NOT the search bar)" : "the search bar or text input")
                add(CandidateActionOption(
                    key: optionKey,
                    description: "Click \(targetLabel) located by \(boxKey), \(actionVerb) \"\(preview)\"\(returnDesc).",
                    action: nil,
                    visualBoxQuestionKey: boxKey,
                    typeTextAfterBoxClick: textToType,
                    pressReturnAfterBoxType: shouldPressReturn,
                    replaceExistingAfterBoxClick: shouldReplace
                ))
            }

            add(CandidateActionOption(
                key: "type_goal_text",
                description: shouldReplace
                    ? "Select all (⌘A), clear, and replace the currently focused field with \"\(preview)\"\(returnDesc)."
                    : "Type \"\(preview)\"\(returnDesc) directly into the already-focused text or search field.",
                action: .typeText(text: typedPayload, replaceExisting: shouldReplace)
            ))
        }

        // 4. Contextual native AppleScript / shortcut / Mac gesture system controls (pruned if already executed)
        let activeWindowLower = (snapshot?.activeWindowTitle ?? request.screen.visibleWindows.first ?? "").lowercased()
        let isVideoContext = loweredGoal.contains("video")
            || loweredGoal.contains("player")
            || loweredGoal.contains("movie")
            || loweredGoal.contains("clip")
            || loweredGoal.contains("stream")
            || loweredGoal.contains("youtube")
            || loweredGoal.contains("vlc")
            || loweredGoal.contains("quicktime")
            || loweredGoal.contains("netflix")
            || loweredGoal.contains("twitch")
            || activeWindowLower.contains("youtube")
            || activeWindowLower.contains("vlc")
            || activeWindowLower.contains("quicktime")
            || activeWindowLower.contains("netflix")
            || activeWindowLower.contains("twitch")
            || activeWindowLower.contains("vimeo")
            || frontAppLower.contains("vlc")
            || frontAppLower.contains("quicktime")
            || frontAppLower.contains("iina")

        let wantsFullScreen = loweredGoal.contains("full screen")
            || loweredGoal.contains("fullscreen")
            || loweredGoal.contains("full-screen")
            || (isVideoContext && (loweredGoal.contains("expand") || loweredGoal.contains("maximize")))
        let wantsExitFullScreen = wantsFullScreen && (
            loweredGoal.contains("exit") || loweredGoal.contains("leave") || loweredGoal.contains("out of") || loweredGoal.contains("unfullscreen") || loweredGoal.contains("minimize")
        )
        let wantsVideoFullScreen = wantsFullScreen && isVideoContext && !wantsExitFullScreen

        let explicitDoubleClick = loweredGoal.contains("double click")
            || loweredGoal.contains("double-click")
            || loweredGoal.contains("doubleclick")
            || loweredGoal.contains("double tap")
            || loweredGoal.contains("double-tap")
        let explicitTripleClick = loweredGoal.contains("triple click")
            || loweredGoal.contains("triple-click")
            || loweredGoal.contains("tripleclick")
            || loweredGoal.contains("select paragraph")
            || loweredGoal.contains("select the paragraph")
            || loweredGoal.contains("select the whole line")
            || loweredGoal.contains("select this line")
        let explicitRightClick = loweredGoal.contains("right click")
            || loweredGoal.contains("right-click")
            || loweredGoal.contains("rightclick")
            || loweredGoal.contains("secondary click")
            || loweredGoal.contains("context menu")
            || loweredGoal.contains("two-finger click")
            || loweredGoal.contains("two finger click")
            || loweredGoal.contains("control click")
            || loweredGoal.contains("control-click")
            || loweredGoal.contains("ctrl click")
        let contextualRightClick = loweredGoal.contains("open with")
            || loweredGoal.contains("get info")
            || loweredGoal.contains("inspect element")
            || loweredGoal.contains("copy link")
            || loweredGoal.contains("copy image")
            || loweredGoal.contains("save image")
            || loweredGoal.contains("move to trash")
            || loweredGoal.contains("rename")
            || loweredGoal.contains("show in finder")
        let explicitCmdClick = loweredGoal.contains("command click")
            || loweredGoal.contains("command-click")
            || loweredGoal.contains("cmd click")
            || loweredGoal.contains("cmd-click")
            || loweredGoal.contains("middle click")
            || loweredGoal.contains("middle-click")
            || loweredGoal.contains("in a new tab")
            || loweredGoal.contains("in new tab")
            || loweredGoal.contains("background tab")
        let explicitOptionClick = loweredGoal.contains("option click")
            || loweredGoal.contains("option-click")
            || loweredGoal.contains("alt click")
            || loweredGoal.contains("alt-click")
        let explicitShiftClick = loweredGoal.contains("shift click")
            || loweredGoal.contains("shift-click")
        let explicitHover = loweredGoal.contains("hover")
            || loweredGoal.contains("move cursor")
            || loweredGoal.contains("move mouse")
            || loweredGoal.contains("point at")
            || loweredGoal.contains("point to")
            || loweredGoal.contains("mouse over")
            || loweredGoal.contains("mouseover")
        let explicitDrag = loweredGoal.contains("drag")
            || loweredGoal.contains("drop")
            || loweredGoal.contains("slider")
            || loweredGoal.contains("scrub")
            || loweredGoal.contains("seek ")
            || loweredGoal.contains("reorder")
            || loweredGoal.contains("rearrange")
            || (loweredGoal.contains("slide ") && (loweredGoal.contains(" to ") || loweredGoal.contains("left") || loweredGoal.contains("right")))
        let isFinderOpenContext = frontAppLower == "finder"
            && (loweredGoal.contains("open") || loweredGoal.contains("launch") || loweredGoal.contains("file") || loweredGoal.contains("folder") || loweredGoal.contains("document"))
        let wantsDoubleClick = explicitDoubleClick
            || wantsVideoFullScreen
            || isFinderOpenContext
            || loweredGoal.contains("select word")
            || loweredGoal.contains("highlight word")
        let wantsHover = explicitHover
            || wantsVideoFullScreen
            || loweredGoal.contains("tooltip")
            || loweredGoal.contains("controls")
            || loweredGoal.contains("dropdown")
            || loweredGoal.contains("menu bar")
            || loweredGoal.contains("dock")
            || loweredGoal.contains("scrubber")
            || loweredGoal.contains("timeline")
        let wantsHorizontalScroll = loweredGoal.contains("scroll left")
            || loweredGoal.contains("scroll right")
            || loweredGoal.contains("swipe left")
            || loweredGoal.contains("swipe right")
            || loweredGoal.contains("horizontal")
            || loweredGoal.contains("sideways")
            || loweredGoal.contains("carousel")
            || loweredGoal.contains("timeline")
            || loweredGoal.contains("pan ")
        let wantsTargetedScroll = loweredGoal.contains("scroll") && (
            loweredGoal.contains("sidebar") || loweredGoal.contains("pane") || loweredGoal.contains("panel")
                || loweredGoal.contains("chat") || loweredGoal.contains("drawer") || loweredGoal.contains("modal")
                || loweredGoal.contains("comments") || loweredGoal.contains("feed") || loweredGoal.contains("list")
                || loweredGoal.contains("left side") || loweredGoal.contains("right side")
        )

        for sysOption in contextualSystemActions(
            for: loweredGoal,
            frontAppLower: frontAppLower,
            isVideoContext: isVideoContext,
            wantsVideoFullScreen: wantsVideoFullScreen,
            wantsExitFullScreen: wantsExitFullScreen
        ) {
            if let act = sysOption.action, succeededActions.contains(act) {
                continue
            }
            add(sysOption)
        }

        // 4a. Universal Native macOS Menu Bar actions discovered for the frontmost app (`AXMenuBar` — 1-step `<15ms`!)
        for (idx, item) in request.screen.menuBarItems.prefix(4).enumerated() {
            let menuAction: MacAction = .shortcut(.menuBarAction(path: item.path, appName: request.screen.frontmostAppName))
            guard !succeededActions.contains(menuAction) else { continue }
            add(CandidateActionOption(
                key: "menu_bar_\(idx)",
                description: "Trigger native \(request.screen.frontmostAppName ?? "app") menu command: \(item.displayPath) (1 fast native step).",
                action: menuAction
            ))
        }

        // 5. Semantic multi-box pointer & gesture targets (on TypeSafe Jev models)
        if supportsBoxQuestion {
            let primaryTargetDesc = focusHint ?? "the primary visual button, link, video, or item relevant to the user's goal"

            // Surface explicit or high-signal Mac pointer gestures FIRST so the Decision Model can pick them cleanly.
            if explicitDrag {
                add(CandidateActionOption(
                    key: "drag_box_to_box",
                    description: "Click and drag the source element (box_primary_target) to the destination position (box_drag_destination).",
                    action: nil,
                    visualBoxQuestionKey: "box_primary_target",
                    visualBoxGesture: .dragToBox(destinationBoxQuestionKey: "box_drag_destination")
                ))
            }
            if explicitRightClick {
                add(CandidateActionOption(
                    key: "right_click_box_primary",
                    description: "Right-click (secondary click / open context menu) on \(primaryTargetDesc) (located by box_primary_target).",
                    action: nil,
                    visualBoxQuestionKey: "box_primary_target",
                    visualBoxGesture: .click(button: .right, clickCount: 1)
                ))
            }
            if explicitDoubleClick {
                add(CandidateActionOption(
                    key: "double_click_box_primary",
                    description: "Double-click \(primaryTargetDesc) (located by box_primary_target).",
                    action: nil,
                    visualBoxQuestionKey: "box_primary_target",
                    visualBoxGesture: .click(button: .left, clickCount: 2)
                ))
            } else if wantsVideoFullScreen {
                add(CandidateActionOption(
                    key: "double_click_box_primary",
                    description: "Double-click the video player surface (located by box_double_click_target) — standard macOS/web gesture to toggle video full screen.",
                    action: nil,
                    visualBoxQuestionKey: "box_double_click_target",
                    visualBoxGesture: .click(button: .left, clickCount: 2)
                ))
            } else if wantsDoubleClick {
                add(CandidateActionOption(
                    key: "double_click_box_primary",
                    description: "Double-click \(primaryTargetDesc) (located by box_double_click_target) to open a Finder item or select a word.",
                    action: nil,
                    visualBoxQuestionKey: "box_double_click_target",
                    visualBoxGesture: .click(button: .left, clickCount: 2)
                ))
            }
            if explicitTripleClick {
                add(CandidateActionOption(
                    key: "triple_click_box_primary",
                    description: "Triple-click \(primaryTargetDesc) (located by box_primary_target) to select an entire line or paragraph.",
                    action: nil,
                    visualBoxQuestionKey: "box_primary_target",
                    visualBoxGesture: .click(button: .left, clickCount: 3)
                ))
            }
            if explicitCmdClick {
                add(CandidateActionOption(
                    key: "cmd_click_box_primary",
                    description: "Command-click \(primaryTargetDesc) (located by box_primary_target) to open a link in a new tab or toggle multi-selection.",
                    action: nil,
                    visualBoxQuestionKey: "box_primary_target",
                    visualBoxGesture: .click(button: .left, clickCount: 1, modifiers: [.command])
                ))
            }
            if explicitOptionClick {
                add(CandidateActionOption(
                    key: "option_click_box_primary",
                    description: "Option-click \(primaryTargetDesc) (located by box_primary_target) for macOS alternate action.",
                    action: nil,
                    visualBoxQuestionKey: "box_primary_target",
                    visualBoxGesture: .click(button: .left, clickCount: 1, modifiers: [.option])
                ))
            }
            if explicitShiftClick {
                add(CandidateActionOption(
                    key: "shift_click_box_primary",
                    description: "Shift-click \(primaryTargetDesc) (located by box_primary_target) to extend selection.",
                    action: nil,
                    visualBoxQuestionKey: "box_primary_target",
                    visualBoxGesture: .click(button: .left, clickCount: 1, modifiers: [.shift])
                ))
            }
            if explicitHover {
                add(CandidateActionOption(
                    key: "hover_box_primary",
                    description: "Hover the cursor over \(primaryTargetDesc) (located by box_primary_target) without clicking to reveal controls, menus, or tooltips.",
                    action: nil,
                    visualBoxQuestionKey: "box_primary_target",
                    visualBoxGesture: .hover
                ))
            }

            add(CandidateActionOption(
                key: "click_box_primary",
                description: "Click \(primaryTargetDesc) (located by box_primary_target).",
                action: nil,
                visualBoxQuestionKey: "box_primary_target",
                visualBoxGesture: .click(button: .left, clickCount: 1)
            ))

            if !explicitRightClick && contextualRightClick {
                add(CandidateActionOption(
                    key: "right_click_box_primary",
                    description: "Right-click \(primaryTargetDesc) (located by box_primary_target) to open its macOS context menu.",
                    action: nil,
                    visualBoxQuestionKey: "box_primary_target",
                    visualBoxGesture: .click(button: .right, clickCount: 1)
                ))
            }
            if !explicitHover && wantsHover {
                add(CandidateActionOption(
                    key: "hover_box_primary",
                    description: "Hover over \(primaryTargetDesc) (located by box_primary_target) to reveal hidden video/UI controls or tooltips.",
                    action: nil,
                    visualBoxQuestionKey: "box_primary_target",
                    visualBoxGesture: .hover
                ))
            }
            if wantsTargetedScroll {
                add(CandidateActionOption(
                    key: "scroll_box_down",
                    description: "Scroll down specifically inside \(primaryTargetDesc) (located by box_primary_target).",
                    action: nil,
                    visualBoxQuestionKey: "box_primary_target",
                    visualBoxGesture: .scroll(deltaX: 0, deltaY: -6)
                ))
                add(CandidateActionOption(
                    key: "scroll_box_up",
                    description: "Scroll up specifically inside \(primaryTargetDesc) (located by box_primary_target).",
                    action: nil,
                    visualBoxQuestionKey: "box_primary_target",
                    visualBoxGesture: .scroll(deltaX: 0, deltaY: 6)
                ))
            }

            add(CandidateActionOption(
                key: "click_box_dismiss",
                description: "Dismiss a blocking popup, cookie banner, or modal overlay (located by box_dismiss) before proceeding.",
                action: nil,
                visualBoxQuestionKey: "box_dismiss",
                visualBoxGesture: .click(button: .left, clickCount: 1)
            ))
        }

        // 6. Ranked Accessibility (AXWebArea + Native) & Vision OCR elements
        let maxUIElements = pendingQuits.isEmpty ? 8 : 3
        for element in request.screen.uiElements.prefix(maxUIElements) {
            if element.isTextInput, let textToType = pendingTextToType {
                let preview = textToType.count > 48 ? String(textToType.prefix(48)) + "..." : textToType
                addIfNotRecentlyFailed(CandidateActionOption(
                    key: "click_and_type_ui_\(element.index)",
                    description: "Click [\(element.index)] \(element.shortRoleName) \"\(element.label)\", type \"\(preview)\" and press Return.",
                    action: .clickAndType(
                        x: element.normalizedCenter.x,
                        y: element.normalizedCenter.y,
                        text: textToType,
                        pressReturn: true
                    )
                ))
                continue
            }
            if explicitRightClick {
                addIfNotRecentlyFailed(CandidateActionOption(
                    key: "right_click_ui_\(element.index)",
                    description: "Right-click \(element.promptDescription)",
                    action: .click(
                        x: element.normalizedCenter.x,
                        y: element.normalizedCenter.y,
                        button: .right,
                        clickCount: 1
                    )
                ))
                continue
            }
            if explicitDoubleClick || (!supportsBoxQuestion && wantsDoubleClick) {
                addIfNotRecentlyFailed(CandidateActionOption(
                    key: "double_click_ui_\(element.index)",
                    description: "Double-click \(element.promptDescription)",
                    action: .click(
                        x: element.normalizedCenter.x,
                        y: element.normalizedCenter.y,
                        button: .left,
                        clickCount: 2
                    )
                ))
                continue
            }
            if explicitTripleClick {
                addIfNotRecentlyFailed(CandidateActionOption(
                    key: "triple_click_ui_\(element.index)",
                    description: "Triple-click \(element.promptDescription)",
                    action: .click(
                        x: element.normalizedCenter.x,
                        y: element.normalizedCenter.y,
                        button: .left,
                        clickCount: 3
                    )
                ))
                continue
            }
            if explicitCmdClick {
                addIfNotRecentlyFailed(CandidateActionOption(
                    key: "cmd_click_ui_\(element.index)",
                    description: "Command-click \(element.promptDescription)",
                    action: .click(
                        x: element.normalizedCenter.x,
                        y: element.normalizedCenter.y,
                        button: .left,
                        clickCount: 1,
                        modifiers: [.command]
                    )
                ))
                continue
            }
            if explicitHover {
                addIfNotRecentlyFailed(CandidateActionOption(
                    key: "hover_ui_\(element.index)",
                    description: "Hover over \(element.promptDescription)",
                    action: .move(
                        x: element.normalizedCenter.x,
                        y: element.normalizedCenter.y
                    )
                ))
                continue
            }
            addIfNotRecentlyFailed(CandidateActionOption(
                key: "click_ui_\(element.index)",
                description: element.promptDescription,
                action: .click(
                    x: element.normalizedCenter.x,
                    y: element.normalizedCenter.y,
                    button: .left,
                    clickCount: 1
                )
            ))
        }

        // 7. Focused navigation & submission controls (keep choice list lean so probability mass isn't diluted)
        if pendingQuits.isEmpty {
            var shortcuts: [CandidateActionOption] = [
                CandidateActionOption(
                    key: "scroll_down",
                    description: "Scroll down in the active window to reveal more content.",
                    action: .scroll(x: 500, y: 500, deltaX: 0, deltaY: -6)
                ),
                CandidateActionOption(
                    key: "scroll_up",
                    description: "Scroll up in the active window.",
                    action: .scroll(x: 500, y: 500, deltaX: 0, deltaY: 6)
                )
            ]
            if wantsHorizontalScroll {
                shortcuts.append(CandidateActionOption(
                    key: "scroll_right",
                    description: "Scroll horizontally to the right in the active window.",
                    action: .scroll(x: 500, y: 500, deltaX: -8, deltaY: 0)
                ))
                shortcuts.append(CandidateActionOption(
                    key: "scroll_left",
                    description: "Scroll horizontally to the left in the active window.",
                    action: .scroll(x: 500, y: 500, deltaX: 8, deltaY: 0)
                ))
            }
            if loweredGoal.contains("top") || loweredGoal.contains("beginning") {
                shortcuts.append(CandidateActionOption(
                    key: "scroll_to_top",
                    description: "Jump to the top of the page or document (Command+Up).",
                    action: .shortcut(.gesture(.scrollToTop))
                ))
            }
            if loweredGoal.contains("bottom") || loweredGoal.contains("all the way down") {
                shortcuts.append(CandidateActionOption(
                    key: "scroll_to_bottom",
                    description: "Jump to the bottom of the page or document (Command+Down).",
                    action: .shortcut(.gesture(.scrollToBottom))
                ))
            }
            if request.screen.focusedTextInputLabel != nil || pendingTextToType != nil || loweredGoal.contains("submit") || loweredGoal.contains("enter") || loweredGoal.contains("return") {
                shortcuts.insert(CandidateActionOption(
                    key: "press_return",
                    description: "Press Return / Enter to submit a search, form, or selection.",
                    action: .keyPress(key: "return", modifiers: [])
                ), at: 0)
            }
            if loweredGoal.contains("dismiss") || loweredGoal.contains("escape") || loweredGoal.contains("popup") || loweredGoal.contains("close") || wantsExitFullScreen {
                shortcuts.append(CandidateActionOption(
                    key: "press_escape",
                    description: "Press Escape to exit video full screen or dismiss a popup, dropdown, or dialog.",
                    action: .keyPress(key: "escape", modifiers: [])
                ))
            }

            let reservedTail = 2
            for shortcut in shortcuts where !wasRecentlyFailed(shortcut.action) {
                if options.count >= maxOptions - reservedTail { break }
                add(shortcut)
            }
        }

        // 8. Always include wait_loading and goal_done (withheld while explicitly requested quit_app targets are still running!)
        add(CandidateActionOption(
            key: "wait_loading",
            description: "Wait 1.5 seconds for an app, web page, or UI transition to finish loading.",
            action: .wait(seconds: 1.5)
        ))
        if pendingQuits.isEmpty {
            let doneDesc = focusHint.map {
                "The current step (\"\($0)\") is already completed on screen — proceed to the next step."
            } ?? "The entire user voice goal (\"\(goal)\") is completely finished and visible on screen."
            add(CandidateActionOption(
                key: "goal_done",
                description: doneDesc,
                action: .done(summary: "Completed: \(focusHint ?? goal)")
            ))
        }

        return options
    }

    // MARK: - Goal Parsing Helpers

    /// Extracts app names the user explicitly asked to close/quit (e.g. "Close the cursor app and play an MKBHD video" -> ["Cursor"]).
    public static func extractAppsToQuit(
        from goal: String,
        openApps: [String] = [],
        installedApps: [String] = []
    ) -> [String] {
        let pattern = #"(?i)\b(?:close|quit|exit|shut\s+down|terminate|kill)\s+(?:the\s+)?([a-zA-Z0-9][a-zA-Z0-9 .+-]{1,36}?)(?:\s+(?:app|application))?(?=\s+(?:and|then|first|please|now|before|after)\b|[,;.!?]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let matches = regex.matches(in: goal, range: NSRange(goal.startIndex..., in: goal))

        let ignoredTargets: Set<String> = [
            "tab", "tabs", "this tab", "the tab", "current tab", "active tab", "all tabs", "browser tab",
            "window", "windows", "this window", "the window", "current window", "active window",
            "popup", "modal", "dialog", "banner", "menu", "sidebar", "panel", "notification",
            "it", "this", "that", "everything", "all"
        ]

        var results: [String] = []
        for match in matches {
            guard let range = Range(match.range(at: 1), in: goal) else { continue }
            var candidate = String(goal[range]).trimmingCharacters(in: CharacterSet(charactersIn: " .!?\"',"))
            // Strip trailing " app" / " application" if captured inside group 1
            for suffix in [" application", " app"] {
                if candidate.lowercased().hasSuffix(suffix) {
                    candidate = String(candidate.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            let lower = candidate.lowercased()
            guard !lower.isEmpty, !ignoredTargets.contains(lower), !lower.hasSuffix(" tab"), !lower.hasSuffix(" window") else {
                continue
            }

            let resolved = resolveAppName(lower, openApps: openApps, installedApps: installedApps)
            if let resolved, !results.contains(where: { $0.caseInsensitiveCompare(resolved) == .orderedSame }) {
                results.append(resolved)
            }
        }
        return results
    }

    /// Returns apps the user asked to close/quit that have not yet been quit in `history` and are still open (if snapshot is available).
    public static func pendingQuitApps(
        for goal: String,
        snapshot: MacSystemSnapshot?,
        history: [AgentStepRecord],
        installedApps: [String]? = nil
    ) -> [String] {
        let openApps = snapshot?.openApps.map(\.name) ?? []
        let installed = installedApps ?? snapshot?.installedAppsSample ?? []
        let targets = extractAppsToQuit(from: goal, openApps: openApps, installedApps: installed)
        guard !targets.isEmpty else { return [] }

        let alreadyQuitLower: Set<String> = Set(history.compactMap { step -> String? in
            guard step.result?.succeeded == true else { return nil }
            if case .shortcut(.quitApp(let name)) = step.action {
                return name.lowercased()
            }
            return nil
        })

        return targets.filter { target in
            let lower = target.lowercased()
            if alreadyQuitLower.contains(lower) { return false }
            // If we have a live openApps list, only keep apps that are actually still open!
            if !openApps.isEmpty {
                return openApps.contains { open in
                    let o = open.lowercased()
                    return o == lower || o.contains(lower) || lower.contains(o)
                }
            }
            return true
        }
    }

    private static func resolveAppName(_ loweredCandidate: String, openApps: [String], installedApps: [String]) -> String? {
        // 1. Exact or fuzzy match against currently open apps first (highest accuracy!)
        if let exactOpen = openApps.first(where: { $0.lowercased() == loweredCandidate }) {
            return exactOpen
        }
        // 2. Known aliases (matches both open and closed apps cleanly)
        let aliasMap: [String: String] = [
            "cursor": "Cursor",
            "chrome": "Google Chrome",
            "google chrome": "Google Chrome",
            "firefox": "Firefox",
            "safari": "Safari",
            "arc": "Arc",
            "brave": "Brave Browser",
            "edge": "Microsoft Edge",
            "vscode": "Visual Studio Code",
            "vs code": "Visual Studio Code",
            "code": "Visual Studio Code",
            "slack": "Slack",
            "whatsapp": "WhatsApp",
            "spotify": "Spotify",
            "music": "Music",
            "notes": "Notes",
            "mail": "Mail",
            "messages": "Messages",
            "terminal": "Terminal",
            "finder": "Finder",
            "zoom": "zoom.us",
            "discord": "Discord",
            "figma": "Figma",
            "notion": "Notion",
            "xcode": "Xcode",
            "preview": "Preview",
            "photos": "Photos",
            "calculator": "Calculator",
            "calendar": "Calendar",
            "reminders": "Reminders",
            "settings": "System Settings",
            "system settings": "System Settings"
        ]
        if let mapped = aliasMap[loweredCandidate] {
            return openApps.first(where: { $0.caseInsensitiveCompare(mapped) == .orderedSame }) ?? mapped
        }
        if let fuzzyOpen = openApps.first(where: { $0.lowercased().contains(loweredCandidate) || loweredCandidate.contains($0.lowercased()) }) {
            return fuzzyOpen
        }
        if let exactInstalled = installedApps.first(where: { $0.lowercased() == loweredCandidate }) {
            return exactInstalled
        }
        if let fuzzyInstalled = installedApps.first(where: { $0.lowercased().contains(loweredCandidate) }) {
            return fuzzyInstalled
        }
        return nil
    }

    /// Extracts a fast `site_search` candidate from natural video/search goals (including compound commands like
    /// "Pause the audio and play the latest MKBHD video" or "Switch to Firefox and search Amazon for USB-C").
    public static func extractDirectSearchCandidate(
        from goal: String,
        snapshot: MacSystemSnapshot?
    ) -> (site: String, query: String)? {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Explicit site search anywhere in the goal (e.g. "... and search YouTube for lofi beats")
        let siteNamesPattern = "(youtube|github|reddit|amazon|wikipedia|linkedin|google maps|maps|stack overflow|x|twitter|google)"
        if let parts = LocalCommand.groups(#"\bsearch\s+"# + siteNamesPattern + #"\s+for\s+(.+?)(?:\s+and\s+(?:play|click|open|select).*$|[.!?]?$)"#, trimmed) {
            let site = parts[0].lowercased()
            let query = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " .!?\"'"))
            if !query.isEmpty {
                return (site, query)
            }
        }
        if let parts = LocalCommand.groups(#"\b(?:find|search for)\s+(.+?)\s+on\s+"# + siteNamesPattern + #"(?:\s+and\s+.*$|[.!?]?$)"#, trimmed) {
            let query = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: " .!?\"'"))
            let site = parts[1].lowercased()
            if !query.isEmpty {
                return (site, query)
            }
        }

        // 2. Natural video play/watch requests:
        //    - "play latest video by MKBST" / "play the newest video from MKBHD" / "play a video about Swift"
        //    - "play the latest MKBHD video" / "and playing the latest MKBHD video" / "watch lofi beats on YouTube"
        //    Never match "is playing ..." (present progressive describing active audio) or cross "and" clauses!
        let playVerb = #"(?:(?<!\bis\s)(?<!\bwas\s)\b(?:play|playing|watch|watching))"#
        if let parts = LocalCommand.groups(
            playVerb + #"\s+(?:(?:the|a|an|some|any)\s+)?(?:(latest|newest|most\s+recent|recent)\s+)?(?:video|videos|song|music video|podcast|episode)\s+(?:by|from|of|about|on)\s+((?:(?!\band\b).)+?)(?:\s+(?:on\s+(?:youtube|you tube)|and\s+.*)|[.!?]?$)"#,
            trimmed
        ) {
            let recency = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var subject = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " .!?\"'"))
            for article in ["the ", "an ", "a "] {
                if subject.lowercased().hasPrefix(article) {
                    subject = String(subject.dropFirst(article.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if !subject.isEmpty {
                let query = recency.isEmpty ? subject : "\(subject) latest"
                return ("youtube", query)
            }
        }

        let videoPatterns = [
            playVerb + #"\s+(?:(?:the|a|an|some|any)\s+)?((?:(?!\band\b).)+?)\s+(?:video|videos|song|music video|podcast|episode)(?:\s+(?:the\s+)?(latest|newest|most\s+recent|recent)(?:\s+one)?)?\b"#,
            playVerb + #"\s+(?:(?:the|a|an|some|any)\s+)?((?:(?!\band\b).)+?)\s+on\s+(?:youtube|you tube)\b"#
        ]
        for pattern in videoPatterns {
            if let parts = LocalCommand.groups(pattern, trimmed) {
                var rawQuery = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: " .!?\"'"))
                rawQuery = rawQuery.replacingOccurrences(of: "'s ", with: " ").replacingOccurrences(of: "’s ", with: " ")
                // Strip any residual leading article ("a ", "an ", "the ")
                for article in ["the ", "an ", "a "] {
                    if rawQuery.lowercased().hasPrefix(article) {
                        rawQuery = String(rawQuery.dropFirst(article.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                if parts.count > 1 {
                    let recency = parts[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !recency.isEmpty && !rawQuery.lowercased().contains("latest") && !rawQuery.lowercased().contains("newest") {
                        rawQuery = "\(rawQuery) latest"
                    }
                }
                let lower = rawQuery.lowercased()
                // Ignore generic references like "play the first video" or "play this video" (those are visual clicks!)
                let genericTargets: Set<String> = ["first", "second", "third", "next", "this", "that", "a", "an", "the", "it", "my", "youtube", "latest", "newest", "recent"]
                if !rawQuery.isEmpty && !genericTargets.contains(lower) && !lower.hasPrefix("first ") {
                    return ("youtube", rawQuery)
                }
            }
        }

        return nil
    }

    public static func extractURL(from goal: String) -> String? {
        let pattern = #"(https?://[^\s,]+|[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+\.[a-zA-Z]{2,}(?:/[^\s,]*)?|[a-zA-Z0-9-]+\.(?:com|org|net|io|ai|dev|edu|gov|co|app)(?:/[^\s,]*)?)"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: goal, range: NSRange(goal.startIndex..., in: goal)),
           let range = Range(match.range(at: 1), in: goal) {
            let raw = String(goal[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:"))
            return raw.contains("://") ? raw : "https://\(raw)"
        }

        let lowered = goal.lowercased()
        let wellKnownSites: [(String, String)] = [
            ("youtube", "https://www.youtube.com"),
            ("gmail", "https://mail.google.com"),
            ("github", "https://github.com"),
            ("google docs", "https://docs.google.com"),
            ("google drive", "https://drive.google.com"),
            ("chatgpt", "https://chatgpt.com"),
            ("openrouter", "https://openrouter.ai"),
            ("reddit", "https://www.reddit.com"),
            ("wikipedia", "https://www.wikipedia.org"),
            ("hacker news", "https://news.ycombinator.com")
        ]
        for (keyword, url) in wellKnownSites {
            if lowered.contains(keyword) {
                return url
            }
        }
        return nil
    }

    public static func extractTextToType(from goal: String) -> String? {
        let quotePatterns = [#""([^"]+)""#, #"'([^']+)'"#]
        for pattern in quotePatterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: goal, range: NSRange(goal.startIndex..., in: goal)),
               let range = Range(match.range(at: 1), in: goal) {
                let value = String(goal[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
            }
        }

        let patterns = [
            #"(?i)\b(?:search\s+for|search|google|look\s+up|find)\s+(.+)$"#,
            #"(?i)\b(?:type|write|enter|saying|that\s+says)\s+(.+)$"#,
            #"(?i)(?:(?<!\bis\s)(?<!\bwas\s)\b(?:play|playing))\s+(?:(?:me|us)\s+)?(?:(?:some|a|an|the)\s+)?(.+)$"#,
            #"(?i)\brename\s+(?:(?:it|this|that|the\s+[a-z0-9 ]{1,24}?)\s+)?to\s+(.+)$"#,
            #"(?i)\b(?:change|set|update|edit)\s+(?:the\s+)?(?:name|title|subject|label|text|value|field|event|location|heading|summary)\s+(?:of\s+.+?\s+)?to\s+(.+)$"#,
            #"(?i)\b(?:replace|overwrite)\s+(?:(?:it|this|that|the\s+[a-z0-9 ]{1,24}?)\s+)?(?:with|to)\s+(.+)$"#,
            #"(?i)\b(?:call|name)\s+(?:it|this|that|the\s+event|the\s+file|the\s+folder|the\s+note)\s+(.+)$"#,
            #"(?i)\bfill(?:\s+in)?\s+(?:the\s+[a-z0-9 ]{1,24}?\s+)?with\s+(.+)$"#
        ]
        let ignoredPlayTargets: Set<String> = [
            "it", "that", "this", "music", "song", "songs", "video", "videos", "audio",
            "playback", "pause", "next", "previous", "first video", "second video", "third video", "next video"
        ]
        for (idx, pattern) in patterns.enumerated() {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: goal, range: NSRange(goal.startIndex..., in: goal)),
               let range = Range(match.range(at: 1), in: goal) {
                var value = String(goal[range]).trimmingCharacters(in: CharacterSet(charactersIn: " .!?\"'"))
                // Repeatedly trim trailing clauses/destinations/conversational fillers like
                // "and play the first video", "on Apple Music", "for me", "please", "right now"
                var trimPatterns = [
                    #"(?i)\s+and\s+(?:then\s+)?(?:play|click|open|select|hit|press|send|close|quit).*$"#,
                    #"(?i)\s+(?:in|on)\s+(?:safari|chrome|google\s+chrome|firefox|google|youtube|you\s+tube|apple\s+music|music|spotify|notes|mail|messages|finder|slack|whatsapp|amazon|reddit|github|wikipedia)$"#
                ]
                if idx != 1 {
                    trimPatterns.append(#"(?i)\s+(?:for\s+me|for\s+us|please|right\s+now|real\s+quick|quickly|thanks|thank\s+you|if\s+you\s+can)$"#)
                }
                var changed = true
                while changed {
                    changed = false
                    for trimPattern in trimPatterns {
                        if let stripRegex = try? NSRegularExpression(pattern: trimPattern) {
                            let updated = stripRegex.stringByReplacingMatches(
                                in: value,
                                range: NSRange(value.startIndex..., in: value),
                                withTemplate: ""
                            ).trimmingCharacters(in: CharacterSet(charactersIn: " .!?\"',"))
                            if updated != value {
                                value = updated
                                changed = true
                            }
                        }
                    }
                }
                if idx == 2 {
                    let lower = value.lowercased()
                    if ignoredPlayTargets.contains(lower) || lower.hasPrefix("first ") || lower.hasPrefix("next ") {
                        continue
                    }
                }
                if Self.isVagueAnaphoricQuery(value) {
                    continue
                }
                if !value.isEmpty {
                    return value
                }
            }
        }
        return nil
    }

    /// Rejects unresolved follow-up placeholders like "another", "another set similar to this",
    /// "something like that", or "it" so AutoMac never types literal vague words into a search bar.
    public static func isVagueAnaphoricQuery(_ candidate: String) -> Bool {
        let lower = candidate
            .lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        guard !lower.isEmpty else { return true }

        let exactVague: Set<String> = [
            "another", "another one", "another set", "another video", "another song", "another track", "another mix",
            "similar", "something similar", "something like this", "something like that",
            "something else", "one more", "more like this", "more like that", "the same", "same",
            "this", "that", "it", "one", "this one", "that one", "next one", "other one"
        ]
        if exactVague.contains(lower) {
            return true
        }
        let vaguePrefixes = [
            "another one ", "another set ", "another video ", "another song ", "another mix ",
            "similar to this", "similar to that", "like this", "like that", "something similar"
        ]
        if vaguePrefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        if (lower.contains("similar to this") || lower.contains("similar to that")
            || lower.contains("like this") || lower.contains("like that")),
           lower.split(whereSeparator: \.isWhitespace).count <= 9 {
            return true
        }
        return false
    }

    private static func contextualSystemActions(
        for loweredGoal: String,
        frontAppLower: String = "",
        isVideoContext: Bool = false,
        wantsVideoFullScreen: Bool = false,
        wantsExitFullScreen: Bool = false
    ) -> [CandidateActionOption] {
        var actions: [CandidateActionOption] = []

        // Native Apple Calendar date/view shortcuts (100% deterministic — avoids clicking non-clickable date headers!)
        if frontAppLower == "calendar" {
            let wantsDateChange = loweredGoal.contains("date") || loweredGoal.contains("day")
                || loweredGoal.contains("week") || loweredGoal.contains("month")
                || loweredGoal.contains("year") || loweredGoal.contains("today")
                || loweredGoal.contains("tomorrow") || loweredGoal.contains("yesterday")
                || loweredGoal.contains("next") || loweredGoal.contains("previous")
                || loweredGoal.contains("prev") || loweredGoal.contains("go to")
                || loweredGoal.contains("jump") || loweredGoal.contains("switch to")
                || loweredGoal.contains("change")
                || loweredGoal.range(of: #"\b\d{1,2}\b"#, options: .regularExpression) != nil
            if wantsDateChange {
                actions.append(CandidateActionOption(
                    key: "calendar_go_to_date",
                    description: "Open Calendar's 'Go to Date…' popover (Shift+Command+T) to jump directly to any exact date, month, or year.",
                    action: .keyPress(key: "t", modifiers: [.command, .shift])
                ))
                if loweredGoal.contains("today") {
                    actions.append(CandidateActionOption(
                        key: "calendar_today",
                        description: "Jump directly to Today in Calendar (Command+T).",
                        action: .keyPress(key: "t", modifiers: [.command])
                    ))
                }
                actions.append(CandidateActionOption(
                    key: "calendar_next",
                    description: "Move forward to the next day/week/month in Calendar (Command+Right Arrow).",
                    action: .keyPress(key: "right", modifiers: [.command])
                ))
                actions.append(CandidateActionOption(
                    key: "calendar_prev",
                    description: "Move back to the previous day/week/month in Calendar (Command+Left Arrow).",
                    action: .keyPress(key: "left", modifiers: [.command])
                ))
                if loweredGoal.contains("day view") || loweredGoal.contains("by day") {
                    actions.append(CandidateActionOption(
                        key: "calendar_day_view",
                        description: "Switch Calendar to Day view (Command+1).",
                        action: .keyPress(key: "1", modifiers: [.command])
                    ))
                }
                if loweredGoal.contains("week view") || loweredGoal.contains("by week") {
                    actions.append(CandidateActionOption(
                        key: "calendar_week_view",
                        description: "Switch Calendar to Week view (Command+2).",
                        action: .keyPress(key: "2", modifiers: [.command])
                    ))
                }
                if loweredGoal.contains("month view") || loweredGoal.contains("by month") {
                    actions.append(CandidateActionOption(
                        key: "calendar_month_view",
                        description: "Switch Calendar to Month view (Command+3).",
                        action: .keyPress(key: "3", modifiers: [.command])
                    ))
                }
            }
        }

        if wantsVideoFullScreen {
            actions.append(CandidateActionOption(
                key: "press_f_fullscreen",
                description: "Press 'f' to toggle video full screen (works when a YouTube/VLC/web video player has focus).",
                action: .keyPress(key: "f", modifiers: [])
            ))
        }
        if wantsExitFullScreen {
            actions.append(CandidateActionOption(
                key: "gesture_exit_fullscreen",
                description: "Press Escape to exit video full screen.",
                action: .shortcut(.gesture(.exitFullScreen))
            ))
            actions.append(CandidateActionOption(
                key: "window_fullscreen",
                description: "Toggle macOS app window full screen (Control+Command+F).",
                action: .shortcut(.windowControl(operation: .fullscreen))
            ))
        } else if (loweredGoal.contains("full screen") || loweredGoal.contains("fullscreen") || loweredGoal.contains("full-screen")) && !wantsVideoFullScreen {
            actions.append(CandidateActionOption(
                key: "window_fullscreen",
                description: "Toggle macOS app window full screen (Control+Command+F).",
                action: .shortcut(.windowControl(operation: .fullscreen))
            ))
        }

        // Standard Mac trackpad / workspace gestures
        if loweredGoal.contains("mission control") || loweredGoal.contains("all windows") {
            actions.append(CandidateActionOption(
                key: "gesture_mission_control",
                description: "Open macOS Mission Control to view all windows and Spaces.",
                action: .shortcut(.gesture(.missionControl))
            ))
        }
        if loweredGoal.contains("app expose") || loweredGoal.contains("app exposé") || loweredGoal.contains("expose") {
            actions.append(CandidateActionOption(
                key: "gesture_app_expose",
                description: "Trigger macOS App Exposé (Control+Down) to show all windows of the current app.",
                action: .shortcut(.gesture(.appExpose))
            ))
        }
        if loweredGoal.contains("show desktop") || loweredGoal.contains("show the desktop") || loweredGoal.contains("reveal desktop") {
            actions.append(CandidateActionOption(
                key: "gesture_show_desktop",
                description: "Show the macOS Desktop (F11 gesture).",
                action: .shortcut(.gesture(.showDesktop))
            ))
        }
        if loweredGoal.contains("space") || loweredGoal.contains("desktop") {
            if loweredGoal.contains("left") || loweredGoal.contains("previous") || loweredGoal.contains("prev") {
                actions.append(CandidateActionOption(
                    key: "gesture_space_left",
                    description: "Switch to the macOS Space / Desktop on the left (Control+Left).",
                    action: .shortcut(.gesture(.spaceLeft))
                ))
            }
            if loweredGoal.contains("right") || loweredGoal.contains("next") {
                actions.append(CandidateActionOption(
                    key: "gesture_space_right",
                    description: "Switch to the macOS Space / Desktop on the right (Control+Right).",
                    action: .shortcut(.gesture(.spaceRight))
                ))
            }
        }
        if loweredGoal.contains("switch app") || loweredGoal.contains("previous app") || loweredGoal.contains("last app") || loweredGoal.contains("command tab") {
            actions.append(CandidateActionOption(
                key: "gesture_switch_app",
                description: "Switch to the previous app (Command+Tab).",
                action: .shortcut(.gesture(.switchApp))
            ))
        }
        if loweredGoal.contains("next window") || loweredGoal.contains("switch window") || loweredGoal.contains("cycle window") {
            actions.append(CandidateActionOption(
                key: "gesture_cycle_window",
                description: "Cycle to the next window of the current app (Command+`).",
                action: .shortcut(.gesture(.cycleWindow))
            ))
        }

        // Zoom (pinch-to-zoom equivalents)
        if loweredGoal.contains("zoom in") || loweredGoal.contains("make text bigger") || loweredGoal.contains("enlarge") || loweredGoal.contains("magnify") {
            actions.append(CandidateActionOption(
                key: "gesture_zoom_in",
                description: "Zoom in (Command+=).",
                action: .shortcut(.gesture(.zoomIn))
            ))
        }
        if loweredGoal.contains("zoom out") || loweredGoal.contains("make text smaller") || loweredGoal.contains("shrink") {
            actions.append(CandidateActionOption(
                key: "gesture_zoom_out",
                description: "Zoom out (Command+-).",
                action: .shortcut(.gesture(.zoomOut))
            ))
        }
        if loweredGoal.contains("reset zoom") || loweredGoal.contains("actual size") || loweredGoal.contains("default zoom") {
            actions.append(CandidateActionOption(
                key: "gesture_zoom_reset",
                description: "Reset zoom to actual size (Command+0).",
                action: .shortcut(.gesture(.zoomReset))
            ))
        }

        // Standard Mac editing & quick gestures
        if loweredGoal.contains("copy") && !loweredGoal.contains("copy link") && !loweredGoal.contains("copy image") {
            actions.append(CandidateActionOption(
                key: "gesture_copy",
                description: "Copy the current selection to the clipboard (Command+C).",
                action: .shortcut(.gesture(.copy))
            ))
        }
        if loweredGoal.contains("paste") {
            actions.append(CandidateActionOption(
                key: "gesture_paste",
                description: "Paste from the clipboard (Command+V).",
                action: .shortcut(.gesture(.paste))
            ))
        }
        if loweredGoal.contains("cut ") || loweredGoal == "cut" {
            actions.append(CandidateActionOption(
                key: "gesture_cut",
                description: "Cut the current selection (Command+X).",
                action: .shortcut(.gesture(.cut))
            ))
        }
        if loweredGoal.contains("undo") {
            actions.append(CandidateActionOption(
                key: "gesture_undo",
                description: "Undo the last action (Command+Z).",
                action: .shortcut(.gesture(.undo))
            ))
        }
        if loweredGoal.contains("redo") {
            actions.append(CandidateActionOption(
                key: "gesture_redo",
                description: "Redo the last undone action (Command+Shift+Z).",
                action: .shortcut(.gesture(.redo))
            ))
        }
        if loweredGoal.contains("select all") {
            actions.append(CandidateActionOption(
                key: "gesture_select_all",
                description: "Select all content (Command+A).",
                action: .shortcut(.gesture(.selectAll))
            ))
        }
        if loweredGoal.contains("save ") || loweredGoal == "save" {
            actions.append(CandidateActionOption(
                key: "gesture_save",
                description: "Save the active document (Command+S).",
                action: .shortcut(.gesture(.save))
            ))
        }
        if loweredGoal.contains("quick look") || loweredGoal.contains("quicklook") {
            actions.append(CandidateActionOption(
                key: "gesture_quick_look",
                description: "Open Quick Look preview on the selected Finder item (Space).",
                action: .shortcut(.gesture(.quickLook))
            ))
        }
        if loweredGoal.contains("look up") || loweredGoal.contains("force click") {
            actions.append(CandidateActionOption(
                key: "gesture_look_up",
                description: "Look Up word under cursor (Control+Command+D / Force Touch equivalent).",
                action: .shortcut(.gesture(.lookUp))
            ))
        }
        if loweredGoal.contains("screenshot") || loweredGoal.contains("screen shot") {
            actions.append(CandidateActionOption(
                key: "gesture_screenshot_full",
                description: "Capture a full-screen macOS screenshot (Command+Shift+3).",
                action: .shortcut(.gesture(.screenshotFull))
            ))
            actions.append(CandidateActionOption(
                key: "gesture_screenshot_selection",
                description: "Start a selection macOS screenshot (Command+Shift+4).",
                action: .shortcut(.gesture(.screenshotSelection))
            ))
        }
        if loweredGoal.contains("find on page") || loweredGoal.contains("find in page") {
            actions.append(CandidateActionOption(
                key: "browser_tab_find",
                description: "Open Find in Page (Command+F).",
                action: .shortcut(.browserTab(operation: .find))
            ))
        }
        if loweredGoal.contains("go forward") || loweredGoal.contains("swipe forward") || loweredGoal.contains("next page") {
            actions.append(CandidateActionOption(
                key: "browser_tab_forward",
                description: "Navigate forward in browser/app history (Command+]).",
                action: .shortcut(.browserTab(operation: .forward))
            ))
        }
        if loweredGoal.contains("spotlight") {
            actions.append(CandidateActionOption(
                key: "sys_spotlight",
                description: "Open macOS Spotlight search (Command+Space).",
                action: .shortcut(.systemControl(operation: .spotlight))
            ))
        }
        if loweredGoal.contains("lock screen") || loweredGoal.contains("lock my mac") || loweredGoal.contains("lock mac") {
            actions.append(CandidateActionOption(
                key: "sys_lock_screen",
                description: "Lock the macOS screen (Control+Command+Q).",
                action: .shortcut(.systemControl(operation: .lockScreen))
            ))
        }

        if loweredGoal.contains("volume") || loweredGoal.contains("louder") || loweredGoal.contains("quieter") || loweredGoal.contains("mute") || loweredGoal.contains("sound") {
            actions.append(CandidateActionOption(
                key: "sys_volume_up",
                description: "Increase Mac system output volume by 15% via AppleScript.",
                action: .runAppleScript(script: "set volume output volume ((output volume of (get volume settings)) + 15)")
            ))
            actions.append(CandidateActionOption(
                key: "sys_volume_down",
                description: "Decrease Mac system output volume by 15% via AppleScript.",
                action: .runAppleScript(script: "set volume output volume ((output volume of (get volume settings)) - 15)")
            ))
            actions.append(CandidateActionOption(
                key: "sys_volume_mute",
                description: "Toggle Mac system audio mute via AppleScript.",
                action: .runAppleScript(script: "set volume output muted (not (output muted of (get volume settings)))")
            ))
        }

        if loweredGoal.contains("dark mode") || loweredGoal.contains("light mode") || loweredGoal.contains("appearance") {
            let enableDark = loweredGoal.contains("dark") && !loweredGoal.contains("light")
            actions.append(CandidateActionOption(
                key: "sys_toggle_dark_mode",
                description: enableDark ? "Switch macOS to Dark Mode via AppleScript." : "Toggle macOS Dark/Light appearance via AppleScript.",
                action: .runAppleScript(
                    script: enableDark
                        ? "tell application \"System Events\" to tell appearance preferences to set dark mode to true"
                        : "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode"
                )
            ))
        }

        if !loweredGoal.contains("youtube"), !loweredGoal.contains("video"), !loweredGoal.contains("spotify"),
           loweredGoal.contains("music") || loweredGoal.contains("song") || loweredGoal.contains("next track") {
            actions.append(CandidateActionOption(
                key: "sys_music_playpause",
                description: "Toggle Play/Pause in Apple Music via AppleScript.",
                action: .runAppleScript(script: "tell application \"Music\" to playpause")
            ))
            actions.append(CandidateActionOption(
                key: "sys_music_next",
                description: "Skip to the next track in Apple Music via AppleScript.",
                action: .runAppleScript(script: "tell application \"Music\" to next track")
            ))
        }

        if loweredGoal.contains("close") && loweredGoal.contains("tab") {
            actions.append(CandidateActionOption(
                key: "browser_tab_close",
                description: "Close the active browser tab (Command+W).",
                action: .shortcut(.browserTab(operation: .close))
            ))
        }
        if loweredGoal.contains("go back") || loweredGoal.contains("swipe back") || loweredGoal.contains("previous page") {
            actions.append(CandidateActionOption(
                key: "browser_tab_back",
                description: "Navigate back in the browser.",
                action: .shortcut(.browserTab(operation: .back))
            ))
        }
        if loweredGoal.contains("reload") || loweredGoal.contains("refresh") {
            actions.append(CandidateActionOption(
                key: "browser_tab_reload",
                description: "Reload the current browser page.",
                action: .shortcut(.browserTab(operation: .reload))
            ))
        }
        if !isVideoContext && (loweredGoal.contains("tile") || loweredGoal.contains("left half") || loweredGoal.contains("right half") || loweredGoal.contains("maximize")) {
            if loweredGoal.contains("left") {
                actions.append(CandidateActionOption(
                    key: "window_tile_left",
                    description: "Tile the active window to the left half of the display.",
                    action: .shortcut(.windowControl(operation: .tileLeft))
                ))
            }
            if loweredGoal.contains("right") {
                actions.append(CandidateActionOption(
                    key: "window_tile_right",
                    description: "Tile the active window to the right half of the display.",
                    action: .shortcut(.windowControl(operation: .tileRight))
                ))
            }
            if loweredGoal.contains("maximize") || loweredGoal.contains("full") {
                actions.append(CandidateActionOption(
                    key: "window_maximize",
                    description: "Maximize the active window to fill the display.",
                    action: .shortcut(.windowControl(operation: .maximize))
                ))
            }
        }

        if loweredGoal.contains("hide") || loweredGoal.contains("minimize") {
            actions.append(CandidateActionOption(
                key: "press_cmd_m",
                description: "Press Command+M to minimize the active window.",
                action: .keyPress(key: "m", modifiers: [.command])
            ))
        }

        if loweredGoal.contains("quit") || loweredGoal.contains("exit") {
            actions.append(CandidateActionOption(
                key: "press_cmd_q",
                description: "Press Command+Q to quit the frontmost application.",
                action: .keyPress(key: "q", modifiers: [.command])
            ))
        }

        return actions
    }

    private static func matchApps(in loweredGoal: String, installedApps: [String]) -> [String] {
        var matched: [String] = []
        let aliases: [(String, String)] = [
            ("firefox", "Firefox"),
            ("chrome", "Google Chrome"),
            ("google chrome", "Google Chrome"),
            ("safari", "Safari"),
            ("arc", "Arc"),
            ("brave", "Brave Browser"),
            ("edge", "Microsoft Edge"),
            ("browser", "Safari"),
            ("notes", "Notes"),
            ("mail", "Mail"),
            ("email", "Mail"),
            ("messages", "Messages"),
            ("imessage", "Messages"),
            ("whatsapp", "WhatsApp"),
            ("finder", "Finder"),
            ("terminal", "Terminal"),
            ("settings", "System Settings"),
            ("system preferences", "System Settings"),
            ("calculator", "Calculator"),
            ("calendar", "Calendar"),
            ("reminders", "Reminders"),
            ("music", "Music"),
            ("spotify", "Spotify"),
            ("slack", "Slack"),
            ("vscode", "Visual Studio Code"),
            ("vs code", "Visual Studio Code"),
            ("cursor", "Cursor"),
            ("photos", "Photos"),
            ("preview", "Preview"),
            ("textedit", "TextEdit"),
            ("activity monitor", "Activity Monitor")
        ]

        for (keyword, appName) in aliases {
            if loweredGoal.contains(keyword) && !matched.contains(appName) {
                matched.append(appName)
            }
        }

        for app in installedApps {
            let loweredApp = app.lowercased()
            guard loweredApp.count >= 3 else { continue }
            if loweredGoal.contains(loweredApp) && !matched.contains(app) {
                matched.append(app)
            }
        }

        return matched
    }

    private static func sanitizeKey(_ raw: String) -> String {
        let allowed = raw.lowercased().map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber)) ? ch : "_"
        }
        let collapsed = String(allowed)
            .split(separator: "_")
            .joined(separator: "_")
        return String(collapsed.prefix(32))
    }
}
