import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Calls OpenRouter's native System One Decisions API (`POST /api/v1/decisions`),
/// compatible with all multimodal `text+image->decisions` models listed at
/// https://openrouter.ai/models?output_modalities=decisions.
public struct OpenRouterDecisionProvider: DecisionModelProvider {
    public let kind: ModelProviderKind = .openRouter
    public let modelName: String
    private let apiKey: String
    private let httpClient: HTTPClientProtocol
    private let baseURL: URL
    private let appReferer: String
    private let appTitle: String

    public init(
        apiKey: String,
        modelName: String = ModelProviderKind.openRouter.defaultModel,
        httpClient: HTTPClientProtocol = URLSessionHTTPClient.shared,
        baseURL: URL = URL(string: "https://openrouter.ai/api")!,
        appReferer: String = "https://github.com/automac-app/automac",
        appTitle: String = "AutoMac"
    ) {
        self.apiKey = apiKey
        self.modelName = modelName
        self.httpClient = httpClient
        self.baseURL = baseURL
        self.appReferer = appReferer
        self.appTitle = appTitle
    }

    public static func supportsBoxQuestion(modelID: String) -> Bool {
        let lowered = modelID.lowercased()
        return lowered == "~typesafe/jev-latest"
            || lowered.hasPrefix("typesafe/jev-1.14")
            || lowered.hasPrefix("typesafe/jev-1.15")
            || lowered.hasPrefix("typesafe/jev-2")
    }

    public func decideNextAction(request: DecisionRequest) async throws -> AgentDecision {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecisionProviderError.missingAPIKey(.openRouter)
        }

        let supportsBox = Self.supportsBoxQuestion(modelID: modelName)
        let candidates = CandidateActionPlanner.buildCandidates(
            for: request,
            supportsBoxQuestion: supportsBox
        )

        var criteriaMap: [String: String] = [:]
        for option in candidates {
            criteriaMap[option.key] = option.description
        }

        let activeFocus = request.visualFocusHint ?? request.goal
        let isFocusedSubStep = !(request.visualFocusHint?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasVerifiedHistory = request.history.contains { $0.verified == true && $0.status == .succeeded && !$0.action.isTerminal }
        let completionQuestion: String = {
            if isFocusedSubStep {
                return "Is the current required step ('\(activeFocus)') already completed in the current macOS screenshot? Answer true ONLY if this step is already done and no action is needed for it."
            }
            if hasVerifiedHistory {
                return "PREVIOUS VERIFIED ACTIONS ALREADY RAN. Is the user's goal ('\(request.goal)') now satisfied in this screenshot? Answer true if the requested action has already been performed — do NOT repeat the action or click extra unrequested things."
            }
            return "Is the user's overall voice goal ('\(request.goal)') already completely satisfied and visible in the current macOS screenshot? Answer true only if no further steps are needed."
        }()
        var questions: [String: DecisionQuestionPayload] = [
            "goal_complete": .noul(instructions: completionQuestion),
            "completes_after_action": .noul(
                instructions: "Assuming the chosen `next_action` succeeds, will '\(activeFocus)' be completely finished with NO further steps needed? Answer true for single-step target actions (clicking the requested item, double-clicking fullscreen, renaming/replacing a field, right-clicking a menu, dragging, or running a shortcut); answer false if this only dismisses a popup, scrolls, opens an app before typing, or is an intermediate step."
            ),
            "needs_confirmation": .noul(
                instructions: "Would executing the next action perform a destructive, sensitive, or irreversible step such as deleting files, sending an email or message, purchasing, or quitting unsaved work?"
            ),
            "next_action": .choice(
                instructions: "Select the single best next native macOS action for: \(activeFocus). Check PREVIOUS ACTIONS first: if the requested action already succeeded, pick goal_done instead of repeating clicks or doing extra unrequested actions.",
                criteria: criteriaMap
            )
        ]

        if supportsBox {
            let focusHint = request.visualFocusHint?.trimmingCharacters(in: .whitespacesAndNewlines)
            let isDragGoal = candidates.contains(where: { $0.secondaryBoxQuestionKey == "box_drag_destination" })
            let primaryNounPhrase: String
            if let focusHint, !focusHint.isEmpty {
                primaryNounPhrase = "\(focusHint) in the macOS screenshot (must be an actually clickable control, never a static non-clickable header)"
            } else if isDragGoal {
                primaryNounPhrase = "the source element, file, slider handle, or item to drag for '\(activeFocus)' in the macOS screenshot"
            } else {
                primaryNounPhrase = "the primary actually clickable button, link, cell, or interactive UI control for '\(activeFocus)' in the macOS screenshot (avoid non-clickable static text headers)"
            }

            questions["box_primary_target"] = .box(instructions: primaryNounPhrase)
            questions["box_dismiss"] = .box(
                instructions: "the popup close button, cookie consent button, or modal dismiss control in the macOS screenshot"
            )
            if candidates.contains(where: { $0.visualBoxQuestionKey == "box_search_input" }) {
                let searchNounPhrase: String
                if let focusHint, !focusHint.isEmpty {
                    searchNounPhrase = "\(focusHint) in the macOS screenshot"
                } else {
                    searchNounPhrase = "the search bar, search field, or main text input field in the macOS screenshot"
                }
                questions["box_search_input"] = .box(instructions: searchNounPhrase)
            }
            if candidates.contains(where: { $0.visualBoxQuestionKey == "box_edit_field" }) {
                questions["box_edit_field"] = .box(
                    instructions: "the editable text field, title input, event name field, or rename field for '\(activeFocus)' in the macOS screenshot (NOT the top search bar)"
                )
            }
            if candidates.contains(where: { $0.visualBoxQuestionKey == "box_double_click_target" }) {
                questions["box_double_click_target"] = .box(
                    instructions: "the video player surface or UI item to double-click for '\(activeFocus)' in the macOS screenshot"
                )
            }
            if isDragGoal {
                questions["box_drag_destination"] = .box(
                    instructions: "the destination drop area, folder, slot, or endpoint position for '\(activeFocus)' in the macOS screenshot"
                )
            }
        }

        let stateText = buildStateText(for: request, candidates: candidates)
        // Always send clean, badge-free pixels to native `box` models so Set-of-Mark overlays never obscure dense UIs!
        let imageForModel = supportsBox ? (request.screen.cleanImageData ?? request.screen.imageData) : request.screen.imageData
        let dataURI = "data:\(request.screen.mimeType);base64,\(imageForModel.base64EncodedString())"

        let payload = OpenRouterDecisionsRequest(
            model: modelName,
            state: [
                .text(stateText),
                .imageURL(dataURI)
            ],
            questions: questions
        )

        let decoded = try await sendDecisionsRequest(payload)
        return try await translateResponse(decoded, candidates: candidates, request: request, boxQuestions: questions)
    }

    private func sendDecisionsRequest(_ payload: OpenRouterDecisionsRequest) async throws -> OpenRouterDecisionsResponse {
        let endpoint = baseURL.appendingPathComponent("v1/decisions")
        var urlRequest = URLRequest(url: endpoint, timeoutInterval: 30.0)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue(appReferer, forHTTPHeaderField: "HTTP-Referer")
        urlRequest.setValue(appTitle, forHTTPHeaderField: "X-Title")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        urlRequest.httpBody = try encoder.encode(payload)

        let (data, response) = try await httpClient.data(for: urlRequest)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? "<binary>"
            throw DecisionProviderError.httpError(statusCode: http.statusCode, body: body)
        }

        do {
            return try JSONDecoder().decode(OpenRouterDecisionsResponse.self, from: data)
        } catch {
            let raw = String(data: data, encoding: .utf8) ?? ""
            throw DecisionProviderError.invalidResponse(
                "Could not parse OpenRouter Decisions response: \(error.localizedDescription)\nRaw: \(String(raw.prefix(400)))"
            )
        }
    }

    // MARK: - Prompt & Translation

    private func buildStateText(for request: DecisionRequest, candidates: [CandidateActionOption]) -> String {
        var lines: [String] = []
        lines.append("OVERALL USER VOICE GOAL: \(request.goal)")
        if let convBlock = ConversationMemory.formattedContextBlock(from: request.conversationHistory, maxTurns: 6) {
            lines.append(convBlock)
        }

        if let focusHint = request.visualFocusHint, !focusHint.isEmpty {
            lines.append("TARGET UI ELEMENT TO FIND: \(focusHint)")
        }

        lines.append("EXECUTION LOOP STEP: \(request.stepNumber) of \(request.maxSteps)")

        if let snapshot = request.screen.systemSnapshot {
            lines.append(snapshot.decisionModelContextBlock)
        } else {
            if let app = request.screen.frontmostAppName {
                lines.append("FOCUSED MAC APP: \(app)")
            }
            if !request.screen.visibleWindows.isEmpty {
                lines.append("VISIBLE WINDOWS: \(request.screen.visibleWindows.prefix(6).joined(separator: "; "))")
            }
        }

        if let focusedInput = request.screen.focusedTextInputLabel, !focusedInput.isEmpty {
            lines.append("ACTIVE FOCUSED TEXT FIELD: \"\(focusedInput)\" (ALREADY FOCUSED — prefer type_goal_text to type directly instead of clicking the search bar again!)")
        }

        if let clickMap = request.screen.clickabilityMap {
            if !clickMap.clickable.isEmpty {
                let clickableList = clickMap.clickable.prefix(24).map {
                    "\($0.shortRole) \"\($0.label)\" @(\(Int($0.normalizedCenter.x)),\(Int($0.normalizedCenter.y)))"
                }.joined(separator: " | ")
                lines.append("VERIFIED CLICKABLE CONTROLS (macOS Accessibility — safe to click): \(clickableList)")
            }
            if !clickMap.nonClickable.isEmpty {
                let staticList = clickMap.nonClickable.prefix(10).map {
                    "\"\($0.label)\" @(\(Int($0.normalizedCenter.x)),\(Int($0.normalizedCenter.y)))"
                }.joined(separator: " | ")
                lines.append("NON-CLICKABLE STATIC TEXT (DO NOT click these — inert headers/labels): \(staticList)")
            }
        }

        if !request.screen.uiElements.isEmpty {
            let markerSummary = request.screen.uiElements.map { el -> String in
                let src: String = switch el.source {
                case .accessibilityWeb: "WebDOM"
                case .accessibilityNative: "Native"
                case .visionOCR: "OCR"
                }
                let inputTag = el.isTextInput ? ",INPUT" : ""
                return "[\(el.index)](\(src)\(inputTag)) \(el.shortRoleName) \"\(el.label)\" @(\(Int(el.normalizedCenter.x)),\(Int(el.normalizedCenter.y)))"
            }
            lines.append("DETECTED SCREEN MARKERS (0..1000 grid): \(markerSummary.joined(separator: " | "))")
        }

        let hasSucceededHistory = request.history.contains { $0.status == .succeeded && !$0.action.isTerminal }
        let priorityCandidates = candidates.filter { opt in
            (hasSucceededHistory && opt.key == "goal_done")
                || opt.key == "answer_from_screen"
                || opt.key.hasPrefix("quit_app_")
                || opt.key == "media_pause_active"
                || opt.key == "media_resume_active"
                || opt.key.hasPrefix("site_search_")
                || opt.key.hasPrefix("switch_tab_")
                || opt.key.hasPrefix("click_and_type_ui_")
                || opt.key == "click_box_edit_and_type"
                || opt.key == "type_goal_text"
                || opt.key == "double_click_box_primary"
                || opt.key == "right_click_box_primary"
                || opt.key == "triple_click_box_primary"
                || opt.key == "cmd_click_box_primary"
                || opt.key == "hover_box_primary"
                || opt.key == "drag_box_to_box"
                || opt.key.hasPrefix("gesture_")
                || opt.key.hasPrefix("calendar_")
                || opt.key.hasPrefix("menu_bar_")
        }
        if !priorityCandidates.isEmpty {
            let summary = priorityCandidates.prefix(6).map { "\($0.key): \($0.description)" }.joined(separator: " | ")
            lines.append("PRIORITY NATIVE ACTIONS AVAILABLE (prefer these over generic keys/clicks): \(summary)")
        }

        if request.history.isEmpty {
            lines.append("PREVIOUS ACTIONS TAKEN: None yet.")
        } else {
            let historyLines = request.history.suffix(6).map { step -> String in
                let outcome: String
                if let verifyNote = step.verificationNote {
                    let tag = step.verified == true ? "VERIFIED" : "UNVERIFIED/FAILED"
                    outcome = "\(tag): \(verifyNote)"
                } else if let res = step.result {
                    outcome = res.succeeded ? "OK: \(res.message)" : "FAILED: \(res.message)"
                } else {
                    outcome = step.status.rawValue
                }
                return "#\(step.stepNumber) \(step.action.humanReadableSummary) [\(outcome)]"
            }
            lines.append("PREVIOUS ACTIONS & VERIFICATION: \(historyLines.joined(separator: " || "))")
        }

        return lines.joined(separator: "\n")
    }

    private func translateResponse(
        _ response: OpenRouterDecisionsResponse,
        candidates: [CandidateActionOption],
        request: DecisionRequest,
        boxQuestions: [String: DecisionQuestionPayload]
    ) async throws -> AgentDecision {
        let goalCompleteAnswer = response.answers["goal_complete"]
        let completesAfterAnswer = response.answers["completes_after_action"]
        let confirmAnswer = response.answers["needs_confirmation"]
        let actionAnswer = response.answers["next_action"]

        let goalCompleteProb = goalCompleteAnswer?.noul ?? 0.0
        let completesAfterProb = completesAfterAnswer?.noul ?? 0.0
        let confirmProb = confirmAnswer?.noul ?? 0.0
        var totalCost = response.usage?.cost
        let providerLabel = response.provider

        // Fail closed on refusal of next_action
        if actionAnswer?.type == "refusal" {
            return AgentDecision(
                thought: "Decision model refused to select an action.",
                status: .error,
                spokenResponse: "The decision model declined to choose an action for this screen.",
                action: .fail(reason: "Decision model refused the request."),
                confidence: nil,
                costUSD: totalCost,
                servingProvider: providerLabel
            )
        }

        guard let chosenKey = actionAnswer?.winningChoice, !chosenKey.isEmpty else {
            throw DecisionProviderError.invalidResponse(
                "OpenRouter decision model \(modelName) did not return a `next_action` choice."
            )
        }

        let choiceConfidence = actionAnswer?.confidence ?? actionAnswer?.probabilities?[chosenKey]
        let runnerUpText = formatRunnerUp(probabilities: actionAnswer?.probabilities, chosenKey: chosenKey)

        // Direct screen answer choice (for questions about what is currently visible on screen!)
        if chosenKey == "answer_from_screen" {
            let pct = Int(((choiceConfidence ?? 0.9) * 100).rounded())
            return AgentDecision(
                thought: "Answering from current screen (\(pct)% conf\(runnerUpText)).",
                status: .done,
                spokenResponse: nil,
                action: .done(summary: ""),
                confidence: choiceConfidence,
                costUSD: totalCost,
                servingProvider: providerLabel
            )
        }

        // If goal_complete is high after at least one verified action (0.68+), or model explicitly chose goal_done
        // (only when goal_done is permitted — i.e. no required quit_app targets are still open!)
        let canCompleteGoal = candidates.contains(where: { $0.key == "goal_done" })
        let hasVerifiedStep = request.history.contains { $0.verified == true && $0.status == .succeeded && !$0.action.isTerminal }
        let completeThreshold = hasVerifiedStep ? 0.68 : 0.90
        if chosenKey == "goal_done" || (canCompleteGoal && goalCompleteProb >= completeThreshold && !request.history.isEmpty) {
            let pct = Int((max(goalCompleteProb, choiceConfidence ?? 0.0) * 100).rounded())
            let actionSummary = DoneSignalBuilder.summarizeExecutedSteps(request.history) ?? "Done."
            return AgentDecision(
                thought: "Goal complete (\(pct)% conf\(runnerUpText)).",
                status: .done,
                spokenResponse: nil,
                action: .done(summary: actionSummary),
                confidence: choiceConfidence ?? goalCompleteProb,
                costUSD: totalCost,
                servingProvider: providerLabel
            )
        }

        guard let matchedCandidate = candidates.first(where: { $0.key == chosenKey }) else {
            throw DecisionProviderError.invalidResponse(
                "Decision model returned unknown action key '\(chosenKey)'."
            )
        }

        let resolvedAction: MacAction
        var predictedBoxNormalized: CGRect?
        var zoomSuffix = ""

        if let boxKey = matchedCandidate.visualBoxQuestionKey {
            let finalBoxRect = try await resolveNormalizedBox(
                for: boxKey,
                chosenKey: chosenKey,
                response: response,
                request: request,
                boxQuestions: boxQuestions,
                totalCost: &totalCost,
                zoomSuffix: &zoomSuffix
            )

            predictedBoxNormalized = CGRect(
                x: finalBoxRect.origin.x * 1000.0,
                y: finalBoxRect.origin.y * 1000.0,
                width: finalBoxRect.width * 1000.0,
                height: finalBoxRect.height * 1000.0
            )
            let centerX = (finalBoxRect.midX * 1000.0).rounded()
            let centerY = (finalBoxRect.midY * 1000.0).rounded()

            switch matchedCandidate.visualBoxGesture ?? .click() {
            case let .click(button, clickCount, modifiers):
                resolvedAction = .click(
                    x: centerX,
                    y: centerY,
                    button: button,
                    clickCount: clickCount,
                    modifiers: modifiers
                )
            case .hover:
                resolvedAction = .move(x: centerX, y: centerY)
            case let .clickAndType(textToType, pressReturn, replaceExisting):
                resolvedAction = .clickAndType(
                    x: centerX,
                    y: centerY,
                    text: textToType,
                    pressReturn: pressReturn,
                    replaceExisting: replaceExisting
                )
            case let .scroll(deltaX, deltaY):
                resolvedAction = .scroll(x: centerX, y: centerY, deltaX: deltaX, deltaY: deltaY)
            case let .dragToBox(destBoxKey):
                let destRect = try await resolveNormalizedBox(
                    for: destBoxKey,
                    chosenKey: chosenKey,
                    response: response,
                    request: request,
                    boxQuestions: boxQuestions,
                    totalCost: &totalCost,
                    zoomSuffix: &zoomSuffix
                )
                let destX = (destRect.midX * 1000.0).rounded()
                let destY = (destRect.midY * 1000.0).rounded()
                resolvedAction = .drag(fromX: centerX, fromY: centerY, toX: destX, toY: destY)
            }
        } else if let action = matchedCandidate.action {
            resolvedAction = action
        } else {
            throw DecisionProviderError.invalidResponse("Candidate '\(chosenKey)' had no executable Mac action.")
        }

        let needsConfirmation = confirmProb >= 0.65 || confirmAnswer?.type == "refusal"
        let isPreparatoryKey = chosenKey == "wait_loading"
            || chosenKey == "click_box_dismiss"
            || chosenKey.hasPrefix("scroll_")
            || chosenKey == "calendar_go_to_date"
        let isSimpleSingleStepGoal = !DoneSignalBuilder.isCompoundGoal(request.goal)
            && !OpenRouterTextPayloadExtractor.shouldDecompose(request.goal)
        let isAtomicFinalGestureKey: Bool = {
            if chosenKey == "click_box_edit_and_type"
                || chosenKey == "double_click_box_primary"
                || chosenKey == "right_click_box_primary"
                || chosenKey == "triple_click_box_primary"
                || chosenKey == "cmd_click_box_primary"
                || chosenKey == "option_click_box_primary"
                || chosenKey == "shift_click_box_primary"
                || chosenKey == "drag_box_to_box"
                || chosenKey == "hover_box_primary"
                || chosenKey.hasPrefix("gesture_")
                || chosenKey.hasPrefix("menu_bar_") {
                return true
            }
            if chosenKey == "type_goal_text", case .typeText(_, true) = resolvedAction {
                return true
            }
            return false
        }()
        let willFinishAfterAction = canCompleteGoal
            && !isPreparatoryKey
            && !needsConfirmation
            && (completesAfterProb >= 0.72 || (isSimpleSingleStepGoal && isAtomicFinalGestureKey))

        let resolvedStatus: DecisionStatus = needsConfirmation
            ? .needConfirmation
            : (willFinishAfterAction ? .done : .continue)
        let confText = choiceConfidence.map { "\(Int(($0 * 100).rounded()))%" } ?? "n/a"
        let completeText = "\(Int((goalCompleteProb * 100).rounded()))%"
        let finalTag = willFinishAfterAction ? " · final" : ""
        let thought = "Picked \(chosenKey)\(zoomSuffix) (\(confText)\(runnerUpText)) · done=\(completeText)\(finalTag)"

        return AgentDecision(
            thought: thought,
            status: resolvedStatus,
            spokenResponse: needsConfirmation ? "Please confirm: \(resolvedAction.humanReadableSummary)" : nil,
            action: resolvedAction,
            confidence: choiceConfidence,
            costUSD: totalCost,
            servingProvider: providerLabel,
            predictedBox: predictedBoxNormalized
        )
    }

    private func resolveNormalizedBox(
        for boxKey: String,
        chosenKey: String,
        response: OpenRouterDecisionsResponse,
        request: DecisionRequest,
        boxQuestions: [String: DecisionQuestionPayload],
        totalCost: inout Double?,
        zoomSuffix: inout String
    ) async throws -> CGRect {
        guard let initialBox = response.answers[boxKey]?.box else {
            throw DecisionProviderError.invalidResponse(
                "Decision model selected '\(chosenKey)', but no `\(boxKey)` box was returned."
            )
        }

        var finalBoxRect = CGRect(
            x: min(max(initialBox.left, 0), 1),
            y: min(max(initialBox.top, 0), 1),
            width: max(0.005, min(1, initialBox.right) - max(0, initialBox.left)),
            height: max(0.005, min(1, initialBox.bottom) - max(0, initialBox.top))
        )

        // 2-pass true-Retina crop zoom refinement for small or dense UI targets (Calendar dates, narrow rows,
        // toolbar icons, buttons < 16%x16% or thin controls < 5% in either axis), while skipping zoom on large
        // targets (video players, large cards >= 0.20x0.20).
        let needsDenseZoom = (finalBoxRect.width < 0.16 && finalBoxRect.height < 0.16)
            || finalBoxRect.width < 0.05
            || finalBoxRect.height < 0.05
        let zoomCrop: (data: Data, cropRect: CGRect)? = {
            guard needsDenseZoom else { return nil }
            if let nativeImg = request.screen.nativeImage {
                return ScreenCaptureService.cropZoomRegion(from: nativeImg, around: finalBoxRect)
            }
            if let cleanData = request.screen.cleanImageData {
                return ScreenCaptureService.cropZoomRegion(from: cleanData, around: finalBoxRect)
            }
            return nil
        }()

        if let boxPrompt = boxQuestions[boxKey]?.instructions,
           let zoom = zoomCrop {
            let finishZoom = CommandTiming.current?.begin(.zoom)
            defer { finishZoom?() }
            let zoomDataURI = "data:image/jpeg;base64,\(zoom.data.base64EncodedString())"
            let focusLabel = request.visualFocusHint ?? request.goal
            let zoomPayload = OpenRouterDecisionsRequest(
                model: modelName,
                state: [
                    .text("High-resolution zoomed crop around the target neighborhood for: \(focusLabel). Locate the EXACT requested element precisely even if it is adjacent to the center of the crop."),
                    .imageURL(zoomDataURI)
                ],
                questions: [
                    "refined_target": .box(instructions: boxPrompt.replacingOccurrences(of: "macOS screenshot", with: "high-resolution zoomed macOS screenshot crop"))
                ]
            )
            if let refinedResp = try? await sendDecisionsRequest(zoomPayload),
               let refined = refinedResp.answers["refined_target"]?.box {
                if let extraCost = refinedResp.usage?.cost {
                    totalCost = (totalCost ?? 0) + extraCost
                }
                let mappedLeft = zoom.cropRect.origin.x + min(max(refined.left, 0), 1) * zoom.cropRect.width
                let mappedRight = zoom.cropRect.origin.x + min(max(refined.right, 0), 1) * zoom.cropRect.width
                let mappedTop = zoom.cropRect.origin.y + min(max(refined.top, 0), 1) * zoom.cropRect.height
                let mappedBottom = zoom.cropRect.origin.y + min(max(refined.bottom, 0), 1) * zoom.cropRect.height
                if mappedRight > mappedLeft && mappedBottom > mappedTop {
                    finalBoxRect = CGRect(
                        x: mappedLeft,
                        y: mappedTop,
                        width: mappedRight - mappedLeft,
                        height: mappedBottom - mappedTop
                    )
                    zoomSuffix = request.screen.nativeImage != nil ? " [Retina zoomed]" : " [2x zoomed]"
                }
            }
        }
        return finalBoxRect
    }

    private func formatRunnerUp(probabilities: [String: Double]?, chosenKey: String) -> String {
        guard let probs = probabilities else { return "" }
        let sorted = probs
            .filter { $0.key != chosenKey }
            .sorted { $0.value > $1.value }
        guard let top = sorted.first, top.value >= 0.05 else { return "" }
        return ", next: \(top.key) \(Int((top.value * 100).rounded()))%"
    }
}

// MARK: - Wire Payloads for POST /api/v1/decisions

struct OpenRouterDecisionsRequest: Encodable {
    let model: String
    let state: [StatePart]
    let questions: [String: DecisionQuestionPayload]
}

enum StatePart: Encodable {
    case text(String)
    case imageURL(String)

    private struct ImageURLObject: Encodable {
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
        case .text(let string):
            try container.encode(string)
        case .imageURL(let url):
            try container.encode(ImageURLObject(imageURL: .init(url: url)))
        }
    }
}

struct DecisionQuestionPayload: Encodable {
    let type: String
    let instructions: String
    let criteria: [String: String]?

    static func noul(instructions: String) -> DecisionQuestionPayload {
        DecisionQuestionPayload(
            type: "noul",
            instructions: instructions,
            criteria: nil
        )
    }

    static func choice(instructions: String, criteria: [String: String]) -> DecisionQuestionPayload {
        DecisionQuestionPayload(type: "choice", instructions: instructions, criteria: criteria)
    }

    static func box(instructions: String) -> DecisionQuestionPayload {
        DecisionQuestionPayload(type: "box", instructions: instructions, criteria: nil)
    }
}

struct OpenRouterDecisionsResponse: Decodable {
    struct Answer: Decodable {
        struct Box: Decodable {
            let top: Double
            let bottom: Double
            let left: Double
            let right: Double
        }

        let type: String
        let noul: Double?
        let choice: String?
        let selected: String?
        let probabilities: [String: Double]?
        let confidence: Double?
        let box: Box?

        var winningChoice: String? {
            choice ?? selected
        }
    }

    struct Usage: Decodable {
        let inputTokens: Int?
        let outputTokens: Int?
        let cost: Double?

        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cost
        }
    }

    let id: String?
    let model: String?
    let provider: String?
    let answers: [String: Answer]
    let usage: Usage?
}
