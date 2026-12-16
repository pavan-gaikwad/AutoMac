import AppKit
import Foundation

@MainActor
public final class AgentOrchestrator: ObservableObject {
    @Published public private(set) var phase: AgentRunPhase = .idle
    @Published public private(set) var currentGoal: String = ""
    @Published public private(set) var activeRunModelName: String = ""
    @Published public private(set) var steps: [AgentStepRecord] = []
    @Published public private(set) var lastSpokenMessage: String = ""
    @Published public private(set) var lastCompletionResult: CompletionResult?
    @Published public private(set) var recentGoals: [String] = []
    @Published public private(set) var conversationHistory: [ConversationTurn] = []
    @Published public private(set) var decidingStartedAt: Date?
    @Published public private(set) var diagnosticLog: [String] = []
    @Published public private(set) var lastAnnotatedScreenshot: Data?
    @Published public private(set) var lastPredictedBox: CGRect?

    typealias DestinationReader = @MainActor (MacShortcut) -> DestinationEvidence.State
    var makeDestinationReader: () -> DestinationReader = { DestinationEvidence.Observer().read }
    private let screenCapture: ScreenCapturing
    private let actionExecutor: ActionExecuting
    private let configurationProvider: @MainActor () -> AgentConfiguration
    private let decisionProviderBuilder: @MainActor () throws -> DecisionModelProvider
    private let actionVerifierBuilder: (@MainActor () -> ActionVerifying?)?
    private let completionSummarizerBuilder: (@MainActor () -> CompletionSummarizing?)?
    private let fastOSDeciderBuilder: (@MainActor () -> FastOSDeciding?)?
    private let textPayloadExtractorBuilder: (@MainActor () -> TextPayloadExtracting?)?
    private let snapshotProvider: @MainActor () -> MacSystemSnapshot
    private let onSpeak: (@MainActor (String) -> Void)?
    public var onCursorCue: (@MainActor (AgentCursorCue) -> Void)?
    public var onBeginActionExecution: (@MainActor ([CGPoint]) -> Bool)?
    public var onEndActionExecution: (@MainActor () -> Void)?

    public private(set) var runID: UUID?
    private var timing: CommandTiming?
    var stateAnswer: (CommandRouting.Question) -> String? = { $0.answer() }
    var activeContextProvider: @MainActor () -> ActiveScreenContext? = { ActiveScreenContext.current() }
    var playback = YouTubePlayback()
    var frontBundle: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    var clickabilityHitTester: @MainActor (CGPoint) -> AccessibilityInspector.AXHitResult? = { point in
        guard let pid = TargetAppTracker.shared.ownerPID(at: point) else { return nil }
        return AccessibilityInspector.hitTest(at: point, pid: pid)
    }
    private var ownsRun: Bool { !Task.isCancelled && runID == CommandTiming.current?.id }
    private var activeTask: Task<Void, Never>?
    private var confirmationContinuation: CheckedContinuation<Bool, Never>?

    public init(
        screenCapture: ScreenCapturing,
        actionExecutor: ActionExecuting,
        configurationProvider: @escaping @MainActor () -> AgentConfiguration,
        decisionProviderBuilder: @escaping @MainActor () throws -> DecisionModelProvider,
        actionVerifierBuilder: (@MainActor () -> ActionVerifying?)? = nil,
        completionSummarizerBuilder: (@MainActor () -> CompletionSummarizing?)? = nil,
        fastOSDeciderBuilder: (@MainActor () -> FastOSDeciding?)? = nil,
        textPayloadExtractorBuilder: (@MainActor () -> TextPayloadExtracting?)? = nil,
        snapshotProvider: @escaping @MainActor () -> MacSystemSnapshot = { MacSystemContextCollector.collect() },
        onSpeak: (@MainActor (String) -> Void)? = nil,
        onCursorCue: (@MainActor (AgentCursorCue) -> Void)? = nil,
        onBeginActionExecution: (@MainActor ([CGPoint]) -> Bool)? = nil,
        onEndActionExecution: (@MainActor () -> Void)? = nil
    ) {
        self.screenCapture = screenCapture
        self.actionExecutor = actionExecutor
        self.configurationProvider = configurationProvider
        self.decisionProviderBuilder = decisionProviderBuilder
        self.actionVerifierBuilder = actionVerifierBuilder
        self.completionSummarizerBuilder = completionSummarizerBuilder
        self.fastOSDeciderBuilder = fastOSDeciderBuilder
        self.textPayloadExtractorBuilder = textPayloadExtractorBuilder
        self.snapshotProvider = snapshotProvider
        self.onSpeak = onSpeak
        self.onCursorCue = onCursorCue
        self.onBeginActionExecution = onBeginActionExecution
        self.onEndActionExecution = onEndActionExecution
    }

    public func setListeningPhase() {
        stop()
        phase = .listening
    }

    public func resetToIdle() {
        stop()
        phase = .idle
    }

    public func clearConversation() {
        conversationHistory = []
    }

    public func activeConversationTurns(maxTurns: Int = 6) -> [ConversationTurn] {
        ConversationMemory.recentTurns(from: conversationHistory, maxTurns: maxTurns)
    }

    public func run(
        goal: String,
        trace: CommandTiming = CommandTiming(.typed),
        localRouting: Bool = true
    ) {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            phase = .idle
            return
        }

        stop()
        timing = trace
        runID = trace.id
        trace.mark(.release)
        trace.mark(.commit)
        lastAnnotatedScreenshot = nil
        lastPredictedBox = nil
        activeRunModelName = ""
        currentGoal = trimmed
        steps = []
        lastSpokenMessage = ""
        lastCompletionResult = nil
        diagnosticLog = []
        decidingStartedAt = nil
        phase = .capturingScreen

        let config = configurationProvider()

        activeTask = Task { [weak self] in
            guard let self else { return }
            await CommandTiming.$current.withValue(trace) {
                guard self.ownsRun else { return }
                await self.executeLoop(goal: trimmed, config: config, localRouting: localRouting)
            }
        }
    }

    public func stop() {
        if phase.isActive { timing?.mark(.cancelled) }
        timing = nil
        runID = nil
        activeTask?.cancel()
        activeTask = nil
        onEndActionExecution?()
        resolvePendingConfirmation(approved: false)
        if phase.isActive {
            phase = .idle
        }
    }

    public func approvePendingAction(for id: UUID? = nil) {
        guard id == nil || runID == id else { return }
        resolvePendingConfirmation(approved: true)
    }

    public func denyPendingAction(for id: UUID? = nil) {
        guard id == nil || runID == id else { return }
        resolvePendingConfirmation(approved: false)
    }

    // MARK: - Core Two-Tier Loop (Tier 0 Local Native -> Tier 1 Decision Model)

    private func executeLoop(goal rawGoal: String, config: AgentConfiguration, localRouting: Bool) async {
        let trace = CommandTiming.current
        if ConversationMemory.isResetCommand(rawGoal) {
            clearConversation()
            activeRunModelName = "Local"
            await completeRun(
                goal: rawGoal,
                rawUserGoal: rawGoal,
                config: config,
                informationalAnswer: "Started a fresh conversation.",
                expectsSpokenResponse: true,
                recordInConversation: false
            )
            return
        }

        let activeConversation = activeConversationTurns()
        var goal = rawGoal
        let textExtractor = textPayloadExtractorBuilder?()
        var extractedPayload: ExtractedTextPayload?

        if localRouting,
           LocalCommand.groups(#"^(?:(?:please|can you)\s+)?(?:play|watch|start)\b"#, goal) != nil
           || YouTubePlayback.isPlaybackGoal(goal) {
            playback.forget()
        }

        let activeContext = localRouting ? activeContextProvider() : nil
        let (route, summarizeResult) = localRouting ? CommandRouting.local(goal, activeContext: activeContext) : (.fallback, false)
        var routing: CommandRouting.Route = localRouting ? CommandRouting.route(goal) : .fastOS
        var localAction: MacShortcut?
        var localBrowser: AppTarget?
        var visualFocusHint: String?
        var expectsSpokenResponse = DoneSignalBuilder.goalExpectsSpokenResponse(goal)
        var lastCapturedScreen: ScreenContext?
        var reusableScreen: ScreenContext?
        var initialSnapshot: MacSystemSnapshot?
        var providerForRun: DecisionModelProvider?

        switch route {
        case .cancel:
            trace?.mark(.cancelled)
            phase = .idle
            return
        case .review(let message):
            trace?.mark(.review)
            trace?.mark(.hud)
            phase = .failed(message: message)
            return
        case .run(let shortcut, let followUp):
            trace?.mark(.local)
            activeRunModelName = "Local"
            localAction = shortcut
            visualFocusHint = followUp
            expectsSpokenResponse = summarizeResult
            if case .navigate(_, let browser, let search) = shortcut {
                localBrowser = browser
                trace?.mark(search ? .search : .address)
            } else if case .youtubePlayback = shortcut { trace?.mark(.media) }
            else if case .systemControl = shortcut { trace?.mark(.system) }
            else if case .gesture = shortcut { trace?.mark(.system) }
            else if case .openFolder = shortcut { trace?.mark(.folder) }
            else if case .openSettingsPane = shortcut { trace?.mark(.pane) }
            else { trace?.mark(.app) }
        case .fallback:
            if expectsSpokenResponse { trace?.mark(.question) }
        }
        recordRecentGoal(rawGoal)

        // Tier 0 instant state answers & direct screen Q&A
        if localAction == nil {
            switch routing {
            case .state(let question):
                trace?.mark(.local)
                trace?.mark(.question)
                activeRunModelName = "Local"
                guard let answer = stateAnswer(question) else {
                    failRun("I couldn’t identify the active app.", speak: config.speakResponses)
                    return
                }
                await completeRun(
                    goal: goal,
                    rawUserGoal: rawGoal,
                    config: config,
                    informationalAnswer: answer,
                    expectsSpokenResponse: true,
                    conversationHistory: activeConversation
                )
                return
            case .screenAnswer:
                trace?.mark(.question)
                expectsSpokenResponse = true
                await completeRun(
                    goal: goal,
                    rawUserGoal: rawGoal,
                    config: config,
                    expectsSpokenResponse: true,
                    conversationHistory: activeConversation
                )
                return
            case .visual, .fastOS:
                break
            }
        }

        // Gated Micro-Decomposer: fires ONLY for conversational follow-ups or multi-step/compound goals
        // (0ms overhead on Tier-0 and single-step commands). Overlaps with initial screen capture when visual!
        var planSteps: [MicroPlanStep] = []
        var planIndex = 0
        var visualAttemptsOnPlanStep = 0
        var didAttemptStallRecoveryPlan = false
        let maxVisualAttemptsPerPlanStep = 3

        let needsContextFollowUp = ConversationMemory.needsContextualResolution(rawGoal, history: activeConversation)
        let needsMultiStepPlan = config.microPlannerEnabled && OpenRouterTextPayloadExtractor.shouldDecompose(
            rawGoal,
            activeAppName: activeContext?.frontmostAppName
        )

        if localAction == nil,
           let textExtractor,
           (needsContextFollowUp || needsMultiStepPlan) {
            let preSnapshot = snapshotProvider()
            initialSnapshot = preSnapshot
            let resolved: ExtractedTextPayload
            if routing == .visual && !needsContextFollowUp {
                // Hide text-only micro-planner latency (~200ms) behind initial screen capture (~150-250ms)
                let preCleanBox: Bool = {
                    if let cached = providerForRun {
                        return OpenRouterDecisionProvider.supportsBoxQuestion(modelID: cached.modelName)
                    }
                    if let built = try? decisionProviderBuilder() {
                        providerForRun = built
                        return OpenRouterDecisionProvider.supportsBoxQuestion(modelID: built.modelName)
                    }
                    return true
                }()
                phase = .capturingScreen
                async let planFetch = textExtractor.extract(
                    transcript: rawGoal,
                    snapshot: preSnapshot,
                    conversationHistory: activeConversation,
                    includePlan: config.microPlannerEnabled
                )
                async let screenFetch: ScreenContext? = try? await screenCapture.captureActiveScreen(
                    goal: rawGoal,
                    cleanForBoxModel: preCleanBox
                )
                resolved = await planFetch
                if let preCaptured = await screenFetch {
                    reusableScreen = preCaptured
                    lastCapturedScreen = preCaptured
                    lastAnnotatedScreenshot = preCaptured.imageData
                }
            } else {
                resolved = await textExtractor.extract(
                    transcript: rawGoal,
                    snapshot: preSnapshot,
                    conversationHistory: activeConversation,
                    includePlan: config.microPlannerEnabled
                )
            }
            guard ownsRun else { return }
            if !resolved.isEmpty {
                extractedPayload = resolved
            }
            if let rewritten = resolved.resolvedGoal, !rewritten.isEmpty {
                goal = rewritten
                if resolved.textToType == nil && resolved.site == nil && resolved.url == nil && resolved.appQuery == nil {
                    expectsSpokenResponse = expectsSpokenResponse || DoneSignalBuilder.goalExpectsSpokenResponse(goal)
                } else {
                    expectsSpokenResponse = DoneSignalBuilder.goalExpectsSpokenResponse(goal)
                }
                routing = localRouting ? CommandRouting.route(goal) : .fastOS
                let queryTag = resolved.textToType.map { " [query: \($0)]" } ?? ""
                appendLog("Resolved follow-up -> \"\(goal)\"\(queryTag)")
                if routing == .screenAnswer,
                   resolved.textToType == nil, resolved.site == nil, resolved.url == nil, resolved.appQuery == nil,
                   resolved.steps.isEmpty {
                    trace?.mark(.question)
                    expectsSpokenResponse = true
                    await completeRun(
                        goal: goal,
                        rawUserGoal: rawGoal,
                        config: config,
                        expectsSpokenResponse: true,
                        systemSnapshot: initialSnapshot,
                        conversationHistory: activeConversation
                    )
                    return
                }
            }
            if config.microPlannerEnabled, !resolved.steps.isEmpty {
                planSteps = resolved.steps
                let planPreview = planSteps.enumerated().map { "\($0.offset + 1). \($0.element.summary)" }.joined(separator: " -> ")
                appendLog("Micro-plan (\(planSteps.count) steps): \(planPreview)")
            }
        }

        var verifier: ActionVerifying?
        var triedVerifier = false
        func prepareVerifier() {
            guard config.verifyActions, !triedVerifier else { return }
            triedVerifier = true
            verifier = actionVerifierBuilder?()
        }

        let fastOSDecider = (localAction == nil && routing == .fastOS) ? fastOSDeciderBuilder?() : nil
        var payloadTask: Task<ExtractedTextPayload, Never>?
        var executedFastSignatures: Set<String> = []
        var preferVisualNextStep = (routing == .visual)
        var consecutiveUnverifiedCount = 0
        var answerNavigationRetries = 0
        let maxAnswerNavigationRetries = 2

        /// Completes the run, or — if the screen reader reports `NEEDS_NAVIGATION: ...` — focuses the visual loop on that hint.
        func finishOrNavigateForAnswer(
            doneSummary: String? = nil,
            explicitSpokenResponse: String? = nil,
            explicitDoneSummary: String? = nil,
            expectsResponse: Bool,
            latestScreen: ScreenContext?,
            systemSnapshot: MacSystemSnapshot?,
            allowContinuation: Bool = true
        ) async -> Bool {
            var resolvedAnswer: String?

            if expectsResponse,
               (explicitSpokenResponse?.isEmpty ?? true),
               let summarizer = completionSummarizerBuilder?() {
                var screenForAnswer = latestScreen
                if screenForAnswer == nil {
                    if !steps.isEmpty {
                        try? await Task.sleep(nanoseconds: 160_000_000)
                    }
                    phase = .capturingScreen
                    screenForAnswer = try? await screenCapture.captureActiveScreen(goal: goal, cleanForBoxModel: true)
                    guard ownsRun else { return true }
                    if let captured = screenForAnswer {
                        lastAnnotatedScreenshot = captured.imageData
                        lastCapturedScreen = captured
                    }
                }
                guard let screenForAnswer else {
                    failRun("I couldn’t read the current screen.", speak: config.speakResponses)
                    return true
                }
                if !Task.isCancelled {
                    timing?.mark(.answer)
                    let finish = timing?.begin(.answer)
                    defer { finish?() }
                    resolvedAnswer = await summarizer.answerFromScreen(
                        goal: goal,
                        screen: screenForAnswer,
                        systemSnapshot: screenForAnswer.systemSnapshot ?? systemSnapshot,
                        steps: steps,
                        conversationHistory: activeConversation
                    )
                }
                guard ownsRun else { return true }

                if let rawAnswer = resolvedAnswer,
                   let navHint = DoneSignalBuilder.parseNavigationNeed(from: rawAnswer) {
                    if allowContinuation,
                       answerNavigationRetries < maxAnswerNavigationRetries,
                       steps.count < config.maxSteps {
                        answerNavigationRetries += 1
                        appendLog("Requested info not visible yet (\(navHint)); navigating (\(answerNavigationRetries)/\(maxAnswerNavigationRetries))...")
                        visualFocusHint = navHint
                        preferVisualNextStep = true
                        reusableScreen = screenForAnswer
                        return false
                    } else {
                        resolvedAnswer = DoneSignalBuilder.stripNavigationPrefix(rawAnswer)
                    }
                }
            }

            await completeRun(
                goal: goal,
                rawUserGoal: rawGoal,
                config: config,
                doneSummary: doneSummary,
                explicitSpokenResponse: explicitSpokenResponse,
                explicitDoneSummary: explicitDoneSummary,
                informationalAnswer: resolvedAnswer,
                expectsSpokenResponse: expectsResponse,
                latestScreen: latestScreen ?? lastCapturedScreen,
                systemSnapshot: (latestScreen ?? lastCapturedScreen)?.systemSnapshot ?? systemSnapshot,
                conversationHistory: activeConversation
            )
            return true
        }

        // MARK: - Tier 0 Local Shortcut Execution (0ms model overhead)
        if let shortcut = localAction {
            let shortcutAction: MacAction = .shortcut(shortcut)
            appendLog("Step 1: local native \(shortcut.humanReadableSummary)")

            var record = AgentStepRecord(
                stepNumber: 1,
                thought: "Local native Mac shortcut (Tier 0)",
                action: shortcutAction,
                status: .executing,
                modelName: "shortcut"
            )
            let requiresConfirmation = config.confirmEveryAction
                || (config.confirmDestructiveActions && shortcutAction.isPotentiallyDestructive)

            if requiresConfirmation {
                record.status = .awaitingConfirmation
                steps.append(record)
                phase = .awaitingConfirmation(action: shortcutAction, thought: shortcut.humanReadableSummary)
                if config.speakResponses { onSpeak?("Please confirm: \(shortcut.humanReadableSummary)") }
                let approved = await waitForUserConfirmation()
                guard ownsRun else { return }
                if !approved {
                    trace?.mark(.denied)
                    trace?.mark(.hud)
                    steps[0].status = .denied
                    steps[0].result = ActionExecutionResult(succeeded: false, message: "Action denied by user.")
                    phase = .failed(message: "Cancelled: user declined \"\(shortcut.humanReadableSummary)\".")
                    return
                }
                steps[0].status = .executing
            } else {
                steps.append(record)
            }

            phase = .executing(action: shortcutAction)
            guard ownsRun else { return }
            let execution = trace?.begin(.execution)
            let execResult = await executeWithHUDPassThrough(
                action: shortcutAction,
                displayBounds: CGDisplayBounds(CGMainDisplayID()),
                showCursorCue: false
            ) {
                if case .youtubePlayback(let intent) = shortcut {
                    return await playback.perform(intent)
                }
                return await actionExecutor.execute(shortcutAction, displayBounds: CGDisplayBounds(CGMainDisplayID()))
            }
            execution?()
            guard ownsRun, !steps.isEmpty, steps[0].id == record.id else { return }
            steps[0].status = execResult.succeeded ? .succeeded : .failed
            steps[0].result = execResult

            if execResult.succeeded {
                if shortcut.verifiesDuringExecution {
                    steps[0].verified = true
                    steps[0].verificationNote = execResult.message
                    trace?.mark(.effect)
                    await completeRun(
                        goal: goal,
                        rawUserGoal: rawGoal,
                        config: config,
                        doneSummary: execResult.message,
                        conversationHistory: activeConversation
                    )
                    return
                }

                let isActivate: Bool
                if case .activate = shortcut { isActivate = true } else { isActivate = false }
                let usesDestinationEvidence: Bool
                switch shortcut {
                case .navigate, .openFolder, .openSettingsPane: usesDestinationEvidence = true
                default: usesDestinationEvidence = false
                }

                if !isActivate && !config.adaptiveDestinations && config.postActionDelaySeconds > 0 {
                    let settleDelay = shortcut.expectsVisualChange ? max(config.postActionDelaySeconds, 0.35) : 0.12
                    let finish = trace?.begin(.settle)
                    defer { finish?() }
                    try? await Task.sleep(nanoseconds: UInt64(settleDelay * 1_000_000_000))
                }
                guard ownsRun else { return }

                var localDoneSummary: String?
                if isActivate {
                    if case .activate(let app) = shortcut, trace?.report.marks[.satisfied] != nil {
                        localDoneSummary = "\(app.name) was already in front"
                    }
                    steps[0].verified = true
                    steps[0].verificationNote = "Confirmed foreground app and window"
                    trace?.mark(.effect)
                } else if usesDestinationEvidence {
                    let needsNext = visualFocusHint != nil
                    if config.verifyActions || needsNext {
                        phase = .verifying(action: shortcutAction)
                        let finish = trace?.begin(.verification)
                        let result = await checkDestination(shortcut, read: makeDestinationReader(), allowSemantic: config.verifyActions)
                        finish?()
                        guard ownsRun else { return }
                        steps[0].verificationNote = result.note
                        appendLog(result.note)
                        if result.confirmed {
                            if config.verifyActions { steps[0].verified = true }
                            if case .navigate(_, _, let search) = shortcut {
                                trace?.mark(.navigation)
                                if search { trace?.mark(.results) }
                            }
                            trace?.mark(.effect)
                        } else if result.lostFocus {
                            steps[0].verified = false
                            steps[0].status = .failed
                            failRun("Focus switched away while opening the destination.", speak: config.speakResponses)
                            return
                        } else {
                            steps[0].verified = true
                            steps[0].verificationNote = "Opened destination (\(result.note))"
                            trace?.mark(.effect)
                        }
                    }
                } else {
                    steps[0].verified = true
                    steps[0].verificationNote = "Executed natively"
                    trace?.mark(.effect)
                }

                // If no follow-up visual step (e.g. "and play the first video"), complete immediately!
                if visualFocusHint == nil {
                    if await finishOrNavigateForAnswer(
                        doneSummary: localDoneSummary,
                        expectsResponse: expectsSpokenResponse,
                        latestScreen: isActivate ? nil : lastCapturedScreen,
                        systemSnapshot: (isActivate ? nil : lastCapturedScreen)?.systemSnapshot ?? initialSnapshot
                    ) {
                        return
                    }
                } else {
                    preferVisualNextStep = true
                }
            } else {
                // Local shortcut failed -> fall back cleanly into Visual Decision Model!
                appendLog("Local shortcut failed (\(execResult.message)); falling back to visual Decision Model")
                preferVisualNextStep = true
            }
        }

        // MARK: - Tier 1 Reactive Decision Model Loop (Micro-Plan -> Fast OS -> Visual)
        let startOffset = steps.count
        for loopIndex in 1...max(config.maxSteps - startOffset, 1) {
            let stepNumber = startOffset + loopIndex
            guard ownsRun else { return }

            // MICRO-PLAN EXECUTOR: Execute deterministic native steps at $0 / <50ms,
            // and scope visual steps to a single laser-focused `visualFocusHint`!
            var activeVisualPlanPayload: ExtractedTextPayload?
            let hasActivePlan = planIndex < planSteps.count
            if hasActivePlan {
                switch planSteps[planIndex] {
                case .native(let nativeOp):
                    let nativeAction = nativeOp.toMacAction()
                    let planLabel = "Plan \(planIndex + 1)/\(planSteps.count): \(nativeAction.humanReadableSummary)"
                    appendLog("Step \(stepNumber) [Plan Native]: \(planLabel)")

                    let requiresConfirmation = config.confirmEveryAction
                        || (config.confirmDestructiveActions && nativeAction.isPotentiallyDestructive)
                    let record = AgentStepRecord(
                        stepNumber: stepNumber,
                        thought: planLabel,
                        action: nativeAction,
                        status: requiresConfirmation ? .awaitingConfirmation : .executing,
                        modelName: "micro-plan"
                    )
                    steps.append(record)
                    let idx = steps.count - 1

                    if requiresConfirmation {
                        phase = .awaitingConfirmation(action: nativeAction, thought: planLabel)
                        if config.speakResponses { onSpeak?("Please confirm: \(nativeAction.humanReadableSummary)") }
                        let approved = await waitForUserConfirmation()
                        guard ownsRun else { return }
                        if !approved {
                            trace?.mark(.denied)
                            trace?.mark(.hud)
                            steps[idx].status = .denied
                            steps[idx].result = ActionExecutionResult(succeeded: false, message: "Action denied by user.")
                            phase = .failed(message: "Cancelled: user declined \"\(nativeAction.humanReadableSummary)\".")
                            return
                        }
                        steps[idx].status = .executing
                    }

                    phase = .executing(action: nativeAction)
                    let execResult = await executeWithHUDPassThrough(
                        action: nativeAction,
                        displayBounds: CGDisplayBounds(CGMainDisplayID()),
                        showCursorCue: false
                    ) {
                        if case .shortcut(.youtubePlayback(let intent)) = nativeAction {
                            return await playback.perform(intent)
                        }
                        return await actionExecutor.execute(nativeAction, displayBounds: CGDisplayBounds(CGMainDisplayID()))
                    }
                    guard ownsRun, steps.indices.contains(idx) else { return }
                    steps[idx].status = execResult.succeeded ? .succeeded : .failed
                    steps[idx].result = execResult
                    steps[idx].verified = execResult.succeeded
                    steps[idx].verificationNote = execResult.message
                    reusableScreen = nil
                    lastCapturedScreen = nil

                    if execResult.succeeded {
                        consecutiveUnverifiedCount = 0
                        planIndex += 1
                        visualAttemptsOnPlanStep = 0
                        if planIndex >= planSteps.count {
                            // If a native informational tool (Calendar events, Reminders, Mail, Contacts) returned
                            // direct structured output, answer immediately with 0 screenshots & 0 Answer-LLM calls!
                            if case .nativeTool(let tool) = nativeOp,
                               tool.isInformationalQuery,
                               let directOutput = execResult.output?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !directOutput.isEmpty {
                                await completeRun(
                                    goal: goal,
                                    rawUserGoal: rawGoal,
                                    config: config,
                                    doneSummary: execResult.message,
                                    informationalAnswer: directOutput,
                                    expectsSpokenResponse: true,
                                    systemSnapshot: initialSnapshot,
                                    conversationHistory: activeConversation
                                )
                                return
                            }
                            if await finishOrNavigateForAnswer(
                                doneSummary: execResult.message,
                                expectsResponse: expectsSpokenResponse,
                                latestScreen: nil,
                                systemSnapshot: initialSnapshot
                            ) {
                                return
                            }
                            continue
                        }
                        // Give newly opened apps/pages a brief settle before capturing for the next visual step
                        if nativeOp.needsSettleBeforeVisual,
                           case .visual = planSteps[planIndex],
                           config.postActionDelaySeconds > 0 {
                            let settleSeconds = max(config.postActionDelaySeconds, 0.35)
                            try? await Task.sleep(nanoseconds: UInt64(settleSeconds * 1_000_000_000))
                        }
                        continue
                    } else {
                        // Native step failed -> hand over cleanly to the Vision Decision Model
                        appendLog("Plan native step failed (\(execResult.message)); falling back to visual Decision Model")
                        visualFocusHint = nativeAction.humanReadableSummary
                        planSteps = []
                        planIndex = 0
                        preferVisualNextStep = true
                    }

                case let .visual(focus, stepText, stepPressReturn, stepReplaceExisting):
                    visualFocusHint = focus
                    preferVisualNextStep = true
                    if let stepText, !stepText.isEmpty {
                        activeVisualPlanPayload = ExtractedTextPayload(
                            textToType: stepText,
                            pressReturn: stepPressReturn,
                            replaceExisting: stepReplaceExisting
                        )
                    } else {
                        activeVisualPlanPayload = ExtractedTextPayload(replaceExisting: stepReplaceExisting ? true : nil)
                    }
                }
            }

            // FAST OS LANE (text-only /api/v1/decisions, 0 screenshots):
            // Only runs when no micro-plan is active, route was .fastOS, and we aren't already in visual interaction mode.
            if !hasActivePlan, !preferVisualNextStep, visualFocusHint == nil, let fastDecider = fastOSDecider {
                let snapshot = snapshotProvider()
                initialSnapshot = snapshot
                phase = .deciding(step: stepNumber)
                decidingStartedAt = Date()
                activeRunModelName = fastDecider.modelName
                appendLog("Step \(stepNumber) [Fast OS]: \(fastDecider.modelName) (\(snapshot.openApps.count) apps, \(snapshot.browserTabs.count) tabs)")

                if let fastDecision = try? await fastDecider.decide(FastOSRequest(
                    transcript: goal,
                    snapshot: snapshot,
                    history: steps,
                    conversationHistory: activeConversation
                )) {
                    guard ownsRun else { return }
                    decidingStartedAt = nil

                    // Start parallel micro-extractor lazily if Decision Model signaled spoken text is needed
                    if fastDecision.needsTextPayload, extractedPayload == nil, payloadTask == nil, let textExtractor {
                        payloadTask = Task {
                            await textExtractor.extract(
                                transcript: goal,
                                activeAppName: snapshot.frontmostAppName,
                                activeWindowTitle: snapshot.activeWindowTitle,
                                conversationHistory: activeConversation
                            )
                        }
                    }

                    let pendingQuits = CandidateActionPlanner.pendingQuitApps(
                        for: goal,
                        snapshot: snapshot,
                        history: steps
                    )

                    if fastDecision.actionKind == .answerFromScreen, pendingQuits.isEmpty {
                        if await finishOrNavigateForAnswer(
                            expectsResponse: true,
                            latestScreen: lastCapturedScreen,
                            systemSnapshot: snapshot
                        ) {
                            return
                        }
                        continue
                    }

                    if fastDecision.actionKind == .done, !steps.isEmpty, pendingQuits.isEmpty {
                        if await finishOrNavigateForAnswer(
                            expectsResponse: expectsSpokenResponse,
                            latestScreen: lastCapturedScreen,
                            systemSnapshot: snapshot
                        ) {
                            return
                        }
                        continue
                    }

                    var resolvedFastAction: MacAction?
                    if fastDecision.actionKind == .searchWebOrSite {
                        if extractedPayload == nil, let pt = payloadTask {
                            extractedPayload = await pt.value
                        } else if extractedPayload == nil, let textExtractor {
                            extractedPayload = await textExtractor.extract(
                                transcript: goal,
                                activeAppName: snapshot.frontmostAppName,
                                activeWindowTitle: snapshot.activeWindowTitle,
                                conversationHistory: activeConversation
                            )
                        } else if extractedPayload == nil {
                            extractedPayload = OpenRouterTextPayloadExtractor.localExtract(from: goal)
                        }
                        if let site = extractedPayload?.site, let q = extractedPayload?.textToType, !site.isEmpty, !q.isEmpty {
                            resolvedFastAction = .shortcut(.siteSearch(site: site, query: q))
                        } else if let url = extractedPayload?.url, !url.isEmpty {
                            resolvedFastAction = .openURL(url: url)
                        }
                    } else if fastDecision.actionKind != .visualInteract
                                && fastDecision.actionKind != .answerFromScreen,
                              fastDecision.confidence >= 0.58 {
                        let fallbackQuery = fastDecision.actionKind == .finderFindApp
                            ? (extractedPayload?.appQuery ?? fastDecision.targetApp)
                            : nil
                        resolvedFastAction = OpenRouterFastOSDecider.resolveAction(
                            from: fastDecision,
                            fallbackAppQuery: fallbackQuery
                        )
                    }

                    if let fastAction = resolvedFastAction,
                       !executedFastSignatures.contains(fastAction.humanReadableSummary) {
                        executedFastSignatures.insert(fastAction.humanReadableSummary)
                        appendLog("Step \(stepNumber) [Fast]: \(fastAction.humanReadableSummary) (\(Int((fastDecision.confidence * 100).rounded()))%, \(fastDecision.latencyMs)ms)")

                        let requiresConfirmation = config.confirmEveryAction
                            || (config.confirmDestructiveActions && fastAction.isPotentiallyDestructive)
                        let record = AgentStepRecord(
                            stepNumber: stepNumber,
                            thought: "Fast OS Lane (\(fastDecision.actionKind.rawValue))",
                            action: fastAction,
                            status: requiresConfirmation ? .awaitingConfirmation : .executing,
                            modelName: fastDecider.modelName,
                            decisionLatencyMs: fastDecision.latencyMs,
                            confidence: fastDecision.confidence,
                            costUSD: fastDecision.costUSD
                        )
                        steps.append(record)
                        let idx = steps.count - 1

                        if requiresConfirmation {
                            phase = .awaitingConfirmation(action: fastAction, thought: record.thought)
                            if config.speakResponses { onSpeak?("Please confirm: \(fastAction.humanReadableSummary)") }
                            let approved = await waitForUserConfirmation()
                            guard ownsRun else { return }
                            if !approved {
                                trace?.mark(.denied)
                                trace?.mark(.hud)
                                steps[idx].status = .denied
                                steps[idx].result = ActionExecutionResult(succeeded: false, message: "Action denied by user.")
                                phase = .failed(message: "Cancelled: user declined \"\(fastAction.humanReadableSummary)\".")
                                return
                            }
                            steps[idx].status = .executing
                        }

                        phase = .executing(action: fastAction)
                        let execResult = await executeWithHUDPassThrough(
                            action: fastAction,
                            displayBounds: CGDisplayBounds(CGMainDisplayID()),
                            showCursorCue: false
                        ) {
                            if case .shortcut(.youtubePlayback(let intent)) = fastAction {
                                return await playback.perform(intent)
                            }
                            return await actionExecutor.execute(fastAction, displayBounds: CGDisplayBounds(CGMainDisplayID()))
                        }
                        guard ownsRun, steps.indices.contains(idx) else { return }
                        steps[idx].status = execResult.succeeded ? .succeeded : .failed
                        steps[idx].result = execResult
                        steps[idx].verified = execResult.succeeded
                        steps[idx].verificationNote = execResult.message
                        reusableScreen = nil

                        if execResult.succeeded {
                            consecutiveUnverifiedCount = 0
                            if fastDecision.actionKind == .finderFindApp
                                || (fastDecision.actionKind == .searchWebOrSite && fastDecision.moreStepsRemaining) {
                                preferVisualNextStep = true
                            }
                            let remainingQuits = CandidateActionPlanner.pendingQuitApps(
                                for: goal,
                                snapshot: snapshot,
                                history: steps
                            )
                            if !fastDecision.moreStepsRemaining && !DoneSignalBuilder.isCompoundGoal(goal)
                                && remainingQuits.isEmpty && fastDecision.actionKind != .finderFindApp {
                                if await finishOrNavigateForAnswer(
                                    doneSummary: execResult.message,
                                    expectsResponse: expectsSpokenResponse,
                                    latestScreen: nil,
                                    systemSnapshot: snapshot
                                ) {
                                    return
                                }
                                continue
                            }
                            continue
                        } else {
                            preferVisualNextStep = true
                        }
                    } else {
                        // Fast OS deferred to visual interaction; stay in visual mode for subsequent steps
                        preferVisualNextStep = true
                    }
                } else {
                    decidingStartedAt = nil
                    preferVisualNextStep = true
                }
            }

            // VISUAL DECISION LANE:
            prepareVerifier()
            trace?.mark(.visual)
            if let browser = localBrowser, frontBundle() != browser.bundleID {
                _ = await TargetAppTracker.shared.ensureTargetAppFocused(preferredAppName: browser.name)
            }
            let provider: DecisionModelProvider
            do {
                if let cached = providerForRun { provider = cached }
                else { provider = try decisionProviderBuilder(); providerForRun = provider }
                activeRunModelName = provider.modelName
            } catch {
                failRun(error.localizedDescription, speak: config.speakResponses)
                return
            }

            // Overlap micro-extractor with screen capture only when typing/searching/playing is likely (and not already planned)
            let goalLower = goal.lowercased()
            let shouldExtractPayload = !hasActivePlan && (
                !expectsSpokenResponse
                    || goalLower.contains("search")
                    || goalLower.contains("google")
                    || goalLower.contains("type ")
                    || goalLower.contains("write ")
                    || goalLower.contains("play ")
                    || goalLower.contains("rename")
                    || goalLower.contains("replace")
                    || goalLower.contains("change ")
                    || goalLower.contains("edit ")
                    || goalLower.contains("title")
                    || goalLower.contains("call it")
            )
            if shouldExtractPayload, extractedPayload == nil, payloadTask == nil, let textExtractor {
                payloadTask = Task {
                    await textExtractor.extract(
                        transcript: goal,
                        activeAppName: initialSnapshot?.frontmostAppName,
                        activeWindowTitle: initialSnapshot?.activeWindowTitle,
                        conversationHistory: activeConversation
                    )
                }
            }

            let useCleanBoxCapture = OpenRouterDecisionProvider.supportsBoxQuestion(modelID: provider.modelName)

            // Reuse post-action verification frame if fresh; otherwise capture active display once
            let screen: ScreenContext
            if let cachedScreen = reusableScreen {
                reusableScreen = nil
                screen = cachedScreen
            } else {
                phase = .capturingScreen
                do {
                    screen = try await screenCapture.captureActiveScreen(
                        goal: visualFocusHint ?? goal,
                        cleanForBoxModel: useCleanBoxCapture
                    )
                } catch {
                    failRun(error.localizedDescription, speak: config.speakResponses)
                    return
                }
            }
            guard ownsRun else { return }
            if extractedPayload == nil, let pt = payloadTask {
                extractedPayload = await pt.value
            }
            lastAnnotatedScreenshot = screen.imageData
            lastCapturedScreen = screen
            lastPredictedBox = nil

            // DECIDE: Single Vision Decision Model call (choice + noul + box)
            phase = .deciding(step: stepNumber)
            let decisionStart = Date()
            decidingStartedAt = decisionStart
            let focusTag = visualFocusHint.map { " [focus: \($0)]" } ?? ""
            appendLog("Step \(stepNumber): calling \(provider.modelName)\(focusTag) (\(screen.imageWidth)x\(screen.imageHeight), \(screen.imageData.count / 1024) KB, \(screen.uiElements.count) UI targets)")

            let stepPayloadForDecision: ExtractedTextPayload? = {
                if let activeVisualPlanPayload {
                    return activeVisualPlanPayload.isEmpty ? nil : activeVisualPlanPayload
                }
                return extractedPayload
            }()
            let decisionRequest = DecisionRequest(
                goal: goal,
                stepNumber: stepNumber,
                maxSteps: config.maxSteps,
                screen: screen,
                history: steps,
                visualFocusHint: visualFocusHint,
                extractedPayload: stepPayloadForDecision,
                conversationHistory: activeConversation
            )

            let decision: AgentDecision
            do {
                let finish = trace?.begin(.decision)
                defer { finish?() }
                decision = try await CommandTiming.$role.withValue(.decision) {
                    try await provider.decideNextAction(request: decisionRequest)
                }
                guard ownsRun else { return }
            } catch {
                guard ownsRun else { return }
                decidingStartedAt = nil
                appendLog("Step \(stepNumber): ERROR -> \(error.localizedDescription)")
                failRun(error.localizedDescription, speak: config.speakResponses)
                return
            }
            decidingStartedAt = nil
            lastPredictedBox = decision.predictedBox
            let latencyMs = Int(Date().timeIntervalSince(decisionStart) * 1000)
            appendLog("Step \(stepNumber): \(decision.action.humanReadableSummary) in \(latencyMs)ms\(decision.servingProvider.map { " via \($0)" } ?? "")")

            if let spoken = decision.spokenResponse, !spoken.isEmpty {
                lastSpokenMessage = spoken
            }

            // Terminal decisions
            if case .done(let summary) = decision.action {
                // During a multi-step micro-plan, `.done` means the current sub-goal is already satisfied -> advance!
                if hasActivePlan && planIndex + 1 < planSteps.count {
                    appendLog("Plan step \(planIndex + 1)/\(planSteps.count) already satisfied — advancing")
                    planIndex += 1
                    visualAttemptsOnPlanStep = 0
                    visualFocusHint = nil
                    reusableScreen = screen
                    continue
                }
                if summarizeResult && visualFocusHint != nil {
                    failRun("I couldn’t confirm the selected result.", speak: config.speakResponses)
                    return
                }
                let record = AgentStepRecord(
                    stepNumber: stepNumber,
                    thought: decision.thought,
                    action: decision.action,
                    status: .succeeded,
                    result: ActionExecutionResult(succeeded: true, message: summary),
                    modelName: provider.modelName,
                    decisionLatencyMs: latencyMs,
                    confidence: decision.confidence,
                    costUSD: decision.costUSD
                )
                steps.append(record)
                if await finishOrNavigateForAnswer(
                    explicitSpokenResponse: decision.spokenResponse,
                    explicitDoneSummary: summary,
                    expectsResponse: expectsSpokenResponse,
                    latestScreen: screen,
                    systemSnapshot: screen.systemSnapshot ?? initialSnapshot
                ) {
                    return
                }
                continue
            }

            if case .fail(let reason) = decision.action {
                steps.append(AgentStepRecord(
                    stepNumber: stepNumber,
                    thought: decision.thought,
                    action: decision.action,
                    status: .failed,
                    result: ActionExecutionResult(succeeded: false, message: reason),
                    modelName: provider.modelName,
                    decisionLatencyMs: latencyMs,
                    confidence: decision.confidence,
                    costUSD: decision.costUSD
                ))
                failRun(reason, speak: config.speakResponses)
                return
            }

            if decision.status == .error {
                let reason = decision.spokenResponse ?? decision.thought
                steps.append(AgentStepRecord(
                    stepNumber: stepNumber,
                    thought: decision.thought,
                    action: decision.action,
                    status: .failed,
                    result: ActionExecutionResult(succeeded: false, message: reason),
                    modelName: provider.modelName,
                    decisionLatencyMs: latencyMs,
                    confidence: decision.confidence,
                    costUSD: decision.costUSD
                ))
                failRun(reason, speak: config.speakResponses)
                return
            }

            // SAFETY CHECK
            var record = AgentStepRecord(
                stepNumber: stepNumber,
                thought: decision.thought,
                action: decision.action,
                status: .executing,
                modelName: provider.modelName,
                decisionLatencyMs: latencyMs,
                confidence: decision.confidence,
                costUSD: decision.costUSD
            )

            let requiresConfirmation =
                decision.status == .needConfirmation
                || config.confirmEveryAction
                || (config.confirmDestructiveActions && decision.action.isPotentiallyDestructive)

            if requiresConfirmation {
                record.status = .awaitingConfirmation
                steps.append(record)
                let stepIndex = steps.count - 1
                phase = .awaitingConfirmation(action: decision.action, thought: decision.thought)
                if config.speakResponses {
                    let prompt = decision.spokenResponse ?? "Please confirm: \(decision.action.humanReadableSummary)"
                    onSpeak?(prompt)
                }
                let approved = await waitForUserConfirmation()
                guard ownsRun else { return }
                if !approved {
                    trace?.mark(.denied)
                    trace?.mark(.hud)
                    steps[stepIndex].status = .denied
                    steps[stepIndex].result = ActionExecutionResult(succeeded: false, message: "Action denied by user.")
                    phase = .failed(message: "Cancelled: user declined \"\(decision.action.humanReadableSummary)\".")
                    return
                }
                steps[stepIndex].status = .executing
            } else {
                steps.append(record)
            }

            let currentIndex = steps.count - 1

            // O(1) `<1ms` Pre-Click Clickability Guard: if a single left-click targets a definitively
            // non-clickable native macOS static header (e.g. Calendar's "December 2026" or "Sun 20"),
            // skip the dead click immediately and feed the exact AX diagnosis back to the Decision Model!
            if case let .click(cx, cy, .left, 1, mods) = decision.action,
               mods.isEmpty,
               screen.displayBounds.width > 0,
               screen.displayBounds.height > 0 {
                let screenPt = NormalizedPoint(x: cx, y: cy).toScreenPoint(in: screen.displayBounds)
                if let hit = clickabilityHitTester(screenPt), hit.isDefinitivelyNonClickableStaticHeader {
                    let note = "NON-CLICKABLE: \(hit.description) at (\(Int(cx)), \(Int(cy))) is inert static text, NOT a button. Choose a verified clickable control or keyboard shortcut instead."
                    steps[currentIndex].status = .failed
                    steps[currentIndex].verified = false
                    steps[currentIndex].result = ActionExecutionResult(succeeded: false, message: note)
                    steps[currentIndex].verificationNote = note
                    appendLog("Step \(stepNumber): \(note)")
                    consecutiveUnverifiedCount += 1
                    reusableScreen = screen
                    if consecutiveUnverifiedCount >= 3 {
                        failRun("Could not find a clickable control: \(note)", speak: config.speakResponses)
                        return
                    }
                    continue
                }
            }

            // ACT: Non-blocking cursor cue + HUD pass-through + native execution
            phase = .executing(action: decision.action)
            guard ownsRun else { return }
            let finishExecution = trace?.begin(.execution)
            let result = await executeWithHUDPassThrough(
                action: decision.action,
                displayBounds: screen.displayBounds,
                showCursorCue: true
            ) {
                if case .shortcut(.youtubePlayback(let intent)) = decision.action {
                    return await playback.perform(intent)
                }
                return await actionExecutor.execute(decision.action, displayBounds: screen.displayBounds)
            }
            finishExecution?()
            guard ownsRun, steps.indices.contains(currentIndex), steps[currentIndex].id == record.id else { return }
            steps[currentIndex].status = result.succeeded ? .succeeded : .failed
            steps[currentIndex].result = result

            guard result.succeeded else {
                failRun(result.message, speak: config.speakResponses)
                return
            }
            lastCapturedScreen = nil
            reusableScreen = nil

            if config.postActionDelaySeconds > 0 {
                let finish = trace?.begin(.settle)
                defer { finish?() }
                try? await Task.sleep(nanoseconds: UInt64(config.postActionDelaySeconds * 1_000_000_000))
            }
            guard ownsRun else { return }

            // VERIFY: Fast native verification (~2ms RGB pixel + window/AX diff), reusing `afterScreen` for the next step!
            var actionVerified = result.succeeded
            var verifiedGoalAchieved = false

            let isSelfVerifiedShortcut: Bool = {
                switch decision.action {
                case .shortcut(.youtubePlayback), .shortcut(.quitApp): return true
                default: return false
                }
            }()
            if isSelfVerifiedShortcut {
                steps[currentIndex].verified = true
                steps[currentIndex].verificationNote = result.message
                let pendingQuits = CandidateActionPlanner.pendingQuitApps(
                    for: goal,
                    snapshot: screen.systemSnapshot,
                    history: steps
                )
                if !DoneSignalBuilder.isCompoundGoal(goal) && pendingQuits.isEmpty {
                    if await finishOrNavigateForAnswer(
                        doneSummary: result.message,
                        expectsResponse: expectsSpokenResponse,
                        latestScreen: lastCapturedScreen ?? screen,
                        systemSnapshot: (lastCapturedScreen ?? screen).systemSnapshot ?? initialSnapshot
                    ) {
                        return
                    }
                }
                continue
            }

            if verifier != nil, !decision.action.isTerminal, case .wait = decision.action {
                // Skip verification for explicit wait actions
            } else if let verifier, !decision.action.isTerminal {
                phase = .verifying(action: decision.action)
                if let afterScreen = try? await screenCapture.captureActiveScreen(
                    goal: goal,
                    cleanForBoxModel: useCleanBoxCapture
                ) {
                    guard ownsRun else { return }
                    let finish = trace?.begin(.verification)
                    defer { finish?() }
                    lastAnnotatedScreenshot = afterScreen.imageData
                    lastCapturedScreen = afterScreen
                    // Cache this fresh capture so the next visual loop step doesn't recapture & re-OCR!
                    reusableScreen = afterScreen

                    // Auto-follow if a click opened a brand-new background tab
                    if case .click = decision.action,
                       let bgTab = BrowserTabAndMediaCollector.detectNewlyOpenedBackgroundTab(before: screen, after: afterScreen) {
                        appendLog("Click opened new background tab \"\(bgTab.title)\" in \(bgTab.browserName) — switching to it automatically")
                        let switchRes = await BrowserTabAndMediaCollector.switchToMatchingTab(
                            browserName: bgTab.browserName,
                            query: bgTab.title,
                            tabIndex: bgTab.tabIndex,
                            onlyPlaying: false
                        )
                        if switchRes.succeeded {
                            steps[currentIndex].verified = true
                            steps[currentIndex].verificationNote = "Opened & switched to new tab \"\(bgTab.title)\"."
                            consecutiveUnverifiedCount = 0
                            lastCapturedScreen = nil
                            reusableScreen = nil
                            continue
                        }
                    }

                    // Always use fast ~$0 native Layer-1 verification (pixel + app/window/AX focus diff)
                    let verification = await verifier.verify(
                        action: decision.action,
                        goal: goal,
                        stepInstruction: visualFocusHint,
                        before: screen,
                        after: afterScreen,
                        useModelVerification: false
                    )
                    guard ownsRun else { return }
                    if verification.verified && verification.confidence != nil { trace?.mark(.effect) }
                    actionVerified = verification.verified
                    verifiedGoalAchieved = verification.goalAchieved
                    steps[currentIndex].verified = verification.verified
                    steps[currentIndex].verificationNote = verification.summary
                    appendLog("Verify #\(stepNumber): \(verification.summary)")

                    if !verification.verified {
                        steps[currentIndex].status = .failed
                        steps[currentIndex].result = ActionExecutionResult(succeeded: false, message: verification.summary)
                        consecutiveUnverifiedCount += 1
                        _ = await TargetAppTracker.shared.ensureTargetAppFocused()

                        // Lazy stall recovery: if a single-step visual loop stalls twice, invoke the Micro-Decomposer once!
                        if config.microPlannerEnabled, !hasActivePlan, !didAttemptStallRecoveryPlan, consecutiveUnverifiedCount == 2, let textExtractor {
                            didAttemptStallRecoveryPlan = true
                            let recovery = await textExtractor.extract(
                                transcript: goal,
                                snapshot: afterScreen.systemSnapshot ?? initialSnapshot,
                                conversationHistory: activeConversation,
                                includePlan: true
                            )
                            guard ownsRun else { return }
                            if !recovery.steps.isEmpty {
                                planSteps = recovery.steps
                                planIndex = 0
                                visualAttemptsOnPlanStep = 0
                                consecutiveUnverifiedCount = 0
                                appendLog("Stall recovery plan (\(planSteps.count) steps): " + planSteps.enumerated().map { "\($0.offset + 1). \($0.element.summary)" }.joined(separator: " -> "))
                                continue
                            }
                        }

                        if hasActivePlan {
                            visualAttemptsOnPlanStep += 1
                            if visualAttemptsOnPlanStep >= maxVisualAttemptsPerPlanStep {
                                appendLog("Plan step \(planIndex + 1) stalled; falling back to open visual loop")
                                planSteps = []
                                planIndex = 0
                                visualAttemptsOnPlanStep = 0
                                visualFocusHint = nil
                            }
                        }

                        if consecutiveUnverifiedCount >= 3 {
                            failRun(
                                "Action failed verification after 3 attempts: \(verification.summary)",
                                speak: config.speakResponses
                            )
                            return
                        }
                        continue
                    } else {
                        consecutiveUnverifiedCount = 0
                    }
                } else {
                    guard ownsRun else { return }
                    steps[currentIndex].verified = false
                    steps[currentIndex].status = .failed
                    failRun("I couldn’t check the result on screen.", speak: config.speakResponses)
                    return
                }
            }

            guard ownsRun else { return }

            // Advance Micro-Plan cursor after a verified visual sub-goal action!
            if hasActivePlan && actionVerified {
                let isPreparatoryAction: Bool = {
                    switch decision.action {
                    case .wait, .scroll, .move:
                        return true
                    case .click where decision.thought.contains("click_box_dismiss"):
                        return true
                    default:
                        return false
                    }
                }()
                if isPreparatoryAction && visualAttemptsOnPlanStep + 1 < maxVisualAttemptsPerPlanStep {
                    visualAttemptsOnPlanStep += 1
                    continue
                }
                planIndex += 1
                visualAttemptsOnPlanStep = 0
                visualFocusHint = nil
                if planIndex >= planSteps.count {
                    if await finishOrNavigateForAnswer(
                        explicitSpokenResponse: decision.spokenResponse,
                        expectsResponse: expectsSpokenResponse,
                        latestScreen: lastCapturedScreen,
                        systemSnapshot: (lastCapturedScreen ?? screen).systemSnapshot ?? initialSnapshot
                    ) {
                        return
                    }
                }
                continue
            }

            // If we just satisfied a 2-step local follow-up visual target (e.g. "search X and click first result")
            if !hasActivePlan && actionVerified && visualFocusHint != nil {
                visualFocusHint = nil
                if localBrowser != nil {
                    if summarizeResult, let browser = localBrowser {
                        if lastCapturedScreen == nil {
                            lastCapturedScreen = try? await screenCapture.captureActiveScreen(goal: goal, cleanForBoxModel: true)
                        }
                        guard ownsRun else { return }
                        guard lastCapturedScreen?.frontmostAppBundleID == browser.bundleID,
                              frontBundle() == browser.bundleID else {
                            failRun("I couldn’t identify the page to summarize.", speak: config.speakResponses)
                            return
                        }
                    }
                    if await finishOrNavigateForAnswer(
                        explicitSpokenResponse: summarizeResult ? nil : decision.spokenResponse,
                        expectsResponse: expectsSpokenResponse,
                        latestScreen: lastCapturedScreen,
                        systemSnapshot: (lastCapturedScreen ?? screen).systemSnapshot ?? initialSnapshot
                    ) {
                        return
                    }
                    continue
                } else if expectsSpokenResponse {
                    // Navigation retry for a question just succeeded -> attempt to read & answer the newly revealed view
                    if await finishOrNavigateForAnswer(
                        expectsResponse: true,
                        latestScreen: lastCapturedScreen,
                        systemSnapshot: (lastCapturedScreen ?? screen).systemSnapshot ?? initialSnapshot
                    ) {
                        return
                    }
                    continue
                }
            }

            let hasPendingQuits = !CandidateActionPlanner.pendingQuitApps(
                for: goal,
                snapshot: (lastCapturedScreen ?? screen).systemSnapshot,
                history: steps
            ).isEmpty
            let isVerifiedFinalFieldReplace: Bool = {
                guard !DoneSignalBuilder.isCompoundGoal(goal), !expectsSpokenResponse else { return false }
                switch decision.action {
                case .clickAndType(_, _, _, true, true), .typeText(_, true):
                    return true
                default:
                    return false
                }
            }()
            if !summarizeResult && actionVerified && !hasPendingQuits && (decision.status == .done || verifiedGoalAchieved || isVerifiedFinalFieldReplace) {
                if await finishOrNavigateForAnswer(
                    explicitSpokenResponse: decision.spokenResponse,
                    expectsResponse: expectsSpokenResponse,
                    latestScreen: lastCapturedScreen,
                    systemSnapshot: (lastCapturedScreen ?? screen).systemSnapshot ?? initialSnapshot
                ) {
                    return
                }
                continue
            }
        }

        failRun(
            "Reached maximum step limit (\(config.maxSteps)) before completing the goal.",
            speak: config.speakResponses
        )
    }

    private func executeWithHUDPassThrough(
        action: MacAction,
        displayBounds: CGRect,
        showCursorCue: Bool,
        perform: () async -> ActionExecutionResult
    ) async -> ActionExecutionResult {
        let pointerPoints = action.pointerScreenPoints(in: displayBounds)
        let hudOrderedOut = onBeginActionExecution?(pointerPoints) ?? false
        defer { onEndActionExecution?() }

        // Fire cursor cue asynchronously without blocking click dispatch!
        if showCursorCue, let cue = action.cursorCue(in: displayBounds) {
            onCursorCue?(cue)
        }

        if hudOrderedOut {
            // Give WindowServer one frame (~35ms) to commit panel orderOut before posting CGEvents
            try? await Task.sleep(nanoseconds: 35_000_000)
        }

        guard ownsRun else {
            return ActionExecutionResult(succeeded: false, message: "Action cancelled.")
        }
        return await perform()
    }

    // @impl LOW_LATENCY.destination
    private func checkDestination(_ shortcut: MacShortcut, read: DestinationReader, allowSemantic: Bool) async -> (confirmed: Bool, lostFocus: Bool, note: String) {
        let waitingDeadline = ContinuousClock.now + .milliseconds(2500)
        var state = read(shortcut)
        var unknownPolls = 0
        while ownsRun && ContinuousClock.now < waitingDeadline {
            if state == .ready || state == .lostFocus { break }
            if state == .unknown {
                unknownPolls += 1
                if unknownPolls >= 3 { break }
            } else {
                unknownPolls = 0
            }
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return (false, false, "Cancelled") }
            guard ownsRun else { return (false, false, "Cancelled") }
            state = read(shortcut)
        }
        guard ownsRun else { return (false, false, "Cancelled") }
        switch state {
        case .ready: return (true, false, "Confirmed the requested destination in the focused window.")
        case .lostFocus: return (false, true, "The active window changed during verification.")
        case .waiting: return (false, false, "Destination still loading.")
        case .unknown: break
        }
        if allowSemantic, case .navigate(_, let target, _) = shortcut,
           let verifier = actionVerifierBuilder?(), verifier.canVerifyDestination,
           let frame = try? await screenCapture.captureVerificationScreen(), ownsRun,
           frame.frontmostAppBundleID == target.bundleID {
            let confirmed = await verifier.verifyDestination(shortcut, screen: frame)
            guard ownsRun else { return (false, false, "Cancelled") }
            let finalState = read(shortcut)
            if finalState == .lostFocus {
                return (false, true, "Focus switched away during verification.")
            }
            if finalState == .ready || confirmed {
                return (true, false, "Confirmed the active browser page.")
            }
            return (false, false, "Semantic verifier could not confirm page yet.")
        }
        return (false, false, "Native AX evidence unavailable for this browser/pane.")
    }

    private func waitForUserConfirmation() async -> Bool {
        let finish = CommandTiming.current?.begin(.approval)
        defer { finish?() }
        return await withCheckedContinuation { continuation in
            self.confirmationContinuation = continuation
        }
    }

    private func resolvePendingConfirmation(approved: Bool) {
        if let continuation = confirmationContinuation {
            confirmationContinuation = nil
            continuation.resume(returning: approved)
        }
    }

    private func completeRun(
        goal: String,
        rawUserGoal: String? = nil,
        config: AgentConfiguration,
        doneSummary: String? = nil,
        explicitSpokenResponse: String? = nil,
        explicitDoneSummary: String? = nil,
        informationalAnswer: String? = nil,
        expectsSpokenResponse: Bool = false,
        latestScreen: ScreenContext? = nil,
        systemSnapshot: MacSystemSnapshot? = nil,
        conversationHistory priorTurns: [ConversationTurn] = [],
        recordInConversation: Bool = true
    ) async {
        guard ownsRun else { return }
        var resolvedAnswer = informationalAnswer

        if !expectsSpokenResponse, steps.contains(where: { $0.status == .succeeded && !$0.action.isTerminal }),
           YouTubePlayback.isPlaybackGoal(goal) {
            playback.rememberCurrentVideo()
        }

        if expectsSpokenResponse,
           (explicitSpokenResponse?.isEmpty ?? true),
           (resolvedAnswer == nil || resolvedAnswer?.isEmpty == true),
           let summarizer = completionSummarizerBuilder?() {
            var screenForAnswer = latestScreen
            if screenForAnswer == nil {
                if !steps.isEmpty {
                    try? await Task.sleep(nanoseconds: 160_000_000)
                }
                screenForAnswer = try? await screenCapture.captureActiveScreen(goal: goal, cleanForBoxModel: true)
                guard ownsRun else { return }
                if let captured = screenForAnswer {
                    lastAnnotatedScreenshot = captured.imageData
                }
            }
            guard let screenForAnswer else {
                failRun("I couldn’t read the current screen.", speak: config.speakResponses)
                return
            }
            if !Task.isCancelled {
                timing?.mark(.answer)
                let finish = timing?.begin(.answer)
                defer { finish?() }
                resolvedAnswer = await summarizer.answerFromScreen(
                    goal: goal,
                    screen: screenForAnswer,
                    systemSnapshot: screenForAnswer.systemSnapshot ?? systemSnapshot,
                    steps: steps,
                    conversationHistory: priorTurns
                )
            }
        }

        guard ownsRun else { return }
        if expectsSpokenResponse && (resolvedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && (explicitSpokenResponse?.isEmpty ?? true) {
            failRun("I couldn’t get an answer. Check the answer model in Settings.", speak: config.speakResponses)
            return
        }
        let completion = DoneSignalBuilder.buildCompletion(
            goal: goal,
            steps: steps,
            planDoneSummary: doneSummary,
            explicitSpokenResponse: explicitSpokenResponse,
            explicitDoneSummary: explicitDoneSummary,
            informationalAnswer: resolvedAnswer,
            expectsSpokenResponse: expectsSpokenResponse
        )

        if recordInConversation {
            let userMsg = rawUserGoal ?? goal
            let snap = latestScreen?.systemSnapshot ?? systemSnapshot
            let appName = snap?.frontmostAppName ?? latestScreen?.frontmostAppName
            let windowTitle = snap?.activeWindowTitle ?? latestScreen?.visibleWindows.first
            let actionSummaries = steps
                .filter { $0.status == .succeeded && !$0.action.isTerminal }
                .prefix(3)
                .map(\.action.humanReadableSummary)
            let turn = ConversationTurn(
                userMessage: userMsg,
                resolvedGoal: goal != userMsg ? goal : nil,
                assistantResponse: completion.isInformational ? completion.spokenText : completion.displaySummary,
                isInformational: completion.isInformational,
                activeAppName: appName,
                activeWindowTitle: windowTitle,
                actionsTaken: Array(actionSummaries)
            )
            recordConversationTurn(turn)
        }

        lastSpokenMessage = completion.spokenText
        lastCompletionResult = completion
        if steps.last?.verified == true { timing?.mark(.verified) }
        if expectsSpokenResponse && resolvedAnswer != nil { timing?.mark(.effect) }
        timing?.mark(.completed)
        timing?.mark(.hud)
        phase = .completed(summary: completion.displaySummary)
        appendLog("Done: \(completion.displaySummary) (spoken: \"\(completion.spokenText)\")")
        if config.speakResponses {
            onSpeak?(completion.spokenText)
        }
    }

    private func recordConversationTurn(_ turn: ConversationTurn) {
        conversationHistory.append(turn)
        if conversationHistory.count > ConversationMemory.maxStoredTurns {
            conversationHistory = Array(conversationHistory.suffix(ConversationMemory.maxStoredTurns))
        }
    }

    private func failRun(_ message: String, speak: Bool) {
        guard ownsRun else { return }
        timing?.mark(.failed)
        timing?.mark(.hud)
        let spoken = DoneSignalBuilder.spokenFailureMessage(for: message)
        lastSpokenMessage = spoken
        phase = .failed(message: message)
        if speak {
            onSpeak?(spoken)
        }
    }

    private func recordRecentGoal(_ goal: String) {
        recentGoals.removeAll { $0.caseInsensitiveCompare(goal) == .orderedSame }
        recentGoals.insert(goal, at: 0)
        if recentGoals.count > 8 {
            recentGoals = Array(recentGoals.prefix(8))
        }
    }

    private func appendLog(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        diagnosticLog.append("[\(formatter.string(from: Date()))] \(message)")
        if diagnosticLog.count > 30 {
            diagnosticLog = Array(diagnosticLog.suffix(30))
        }
    }
}
