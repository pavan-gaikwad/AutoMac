import CoreGraphics
import Foundation
import XCTest
@testable import AutoMacCore

private final class CountingScreenCapture: ScreenCapturing, @unchecked Sendable {
    var captureCount = 0
    func captureActiveScreen(goal: String?) async throws -> ScreenContext {
        captureCount += 1
        return ScreenContext(
            imageData: Data([0xFF, 0xD8, 0xFF, UInt8(captureCount & 0xFF)]),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1440,
            imageHeight: 900,
            frontmostAppName: "Finder"
        )
    }
}

private final class RecordingActionExecutor: ActionExecuting, @unchecked Sendable {
    var executedActions: [MacAction] = []

    func execute(_ action: MacAction, displayBounds: CGRect) async -> ActionExecutionResult {
        executedActions.append(action)
        return ActionExecutionResult(succeeded: true, message: "Executed \(action.humanReadableSummary)")
    }
}

private final class ScriptedDecisionProvider: DecisionModelProvider, @unchecked Sendable {
    let kind: ModelProviderKind = .openRouter
    let modelName: String = "mock-decision-model"
    private var decisions: [AgentDecision]
    private var index = 0

    init(decisions: [AgentDecision]) {
        self.decisions = decisions
    }

    func decideNextAction(request: DecisionRequest) async throws -> AgentDecision {
        guard index < decisions.count else {
            return AgentDecision(thought: "No more scripted steps", status: .done, action: .done(summary: "Finished"))
        }
        let next = decisions[index]
        index += 1
        return next
    }
}

private final class FailingFastOSDecider: FastOSDeciding, @unchecked Sendable {
    let modelName = "test/fast-os"
    var calls = 0
    func decide(_ request: FastOSRequest) async throws -> FastOSDecision {
        calls += 1
        return FastOSDecision(actionKind: .visualInteract, confidence: 0.9, modelName: modelName)
    }
}

private struct StubCompletionSummarizer: CompletionSummarizing {
    let answer: String
    func answerFromScreen(
        goal: String,
        screen: ScreenContext?,
        systemSnapshot: MacSystemSnapshot?,
        steps: [AgentStepRecord]
    ) async -> String? {
        answer
    }
}

private final class ScriptedVerifier: ActionVerifying, @unchecked Sendable {
    private var results: [VerificationResult]
    private var index = 0
    var receivedModelVerificationFlags: [Bool] = []

    init(results: [VerificationResult]) {
        self.results = results
    }

    func verify(
        action: MacAction,
        goal: String,
        stepInstruction: String?,
        before: ScreenContext,
        after: ScreenContext,
        useModelVerification: Bool
    ) async -> VerificationResult {
        receivedModelVerificationFlags.append(useModelVerification)
        guard index < results.count else {
            return VerificationResult(verified: true, goalAchieved: true, summary: "Verified")
        }
        let next = results[index]
        index += 1
        return next
    }
}

@MainActor
final class AgentOrchestratorTests: XCTestCase {
    func testVerificationRetriesWhenFirstCommandWFailsAndCompletesOnceVerified() async throws {
        let executor = RecordingActionExecutor()
        let capture = CountingScreenCapture()
        let provider = ScriptedDecisionProvider(decisions: [
            AgentDecision(thought: "Press Cmd+W", status: .continue, action: .keyPress(key: "w", modifiers: [.command])),
            AgentDecision(thought: "Retry Cmd+W", status: .continue, action: .keyPress(key: "w", modifiers: [.command]))
        ])
        let verifier = ScriptedVerifier(results: [
            VerificationResult(verified: false, goalAchieved: false, summary: "No visible change — window lacked focus."),
            VerificationResult(verified: true, goalAchieved: true, summary: "Verified via native screen diff")
        ])

        let orchestrator = AgentOrchestrator(
            screenCapture: capture,
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 5, postActionDelaySeconds: 0, verifyActions: true) },
            decisionProviderBuilder: { provider },
            actionVerifierBuilder: { verifier }
        )

        orchestrator.run(goal: "Close the tab", localRouting: false)
        try await waitUntil { !orchestrator.phase.isActive }

        XCTAssertEqual(executor.executedActions.count, 2)
        XCTAssertEqual(orchestrator.steps[0].verified, false)
        XCTAssertEqual(orchestrator.steps[0].status, .failed)
        XCTAssertEqual(orchestrator.steps[1].verified, true)
        XCTAssertEqual(orchestrator.steps[1].status, .succeeded)
        // Verifier must use $0 native Layer-1 diff (never paid model verification)
        XCTAssertEqual(verifier.receivedModelVerificationFlags, [false, false])
        // Step 2 reuses Step 1's verification capture (only 3 captures total instead of 4!)
        XCTAssertEqual(capture.captureCount, 3)
        guard case .completed = orchestrator.phase else { return XCTFail("Expected completion after verified retry, got \(orchestrator.phase)") }
    }

    func testVisualCommandSkipsFastOSDeciderAndReusesVerificationFrame() async throws {
        let executor = RecordingActionExecutor()
        let capture = CountingScreenCapture()
        let fastOS = FailingFastOSDecider()
        let provider = ScriptedDecisionProvider(decisions: [
            AgentDecision(thought: "Dismiss banner", status: .continue, action: .click(x: 700, y: 800)),
            AgentDecision(thought: "Click button", status: .done, action: .click(x: 340, y: 380))
        ])
        let verifier = ScriptedVerifier(results: [
            VerificationResult(verified: true, goalAchieved: false, summary: "Banner dismissed"),
            VerificationResult(verified: true, goalAchieved: true, summary: "Clicked button")
        ])

        let orchestrator = AgentOrchestrator(
            screenCapture: capture,
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 5, postActionDelaySeconds: 0, verifyActions: true) },
            decisionProviderBuilder: { provider },
            actionVerifierBuilder: { verifier },
            fastOSDeciderBuilder: { fastOS }
        )

        orchestrator.run(goal: "Click the blue button")
        try await waitUntil { !orchestrator.phase.isActive }

        // Direct visual command MUST skip the text-only FastOSDecider round-trip!
        XCTAssertEqual(fastOS.calls, 0)
        // 2 visual steps: initial capture + after step 1 (reused for step 2!) + after step 2 = 3 captures (not 4)
        XCTAssertEqual(capture.captureCount, 3)
        XCTAssertEqual(executor.executedActions, [
            .click(x: 700, y: 800),
            .click(x: 340, y: 380)
        ])
        guard case .completed = orchestrator.phase else { return XCTFail("Expected completed, got \(orchestrator.phase)") }
    }

    func testMultiStepExecutionCompletesAndSpeaks() async throws {
        let executor = RecordingActionExecutor()
        let provider = ScriptedDecisionProvider(decisions: [
            AgentDecision(thought: "Open Notes", status: .continue, action: .openApp(name: "Notes")),
            AgentDecision(thought: "Type greeting", status: .continue, action: .typeText(text: "Hello Mac")),
            AgentDecision(thought: "Verify typed", status: .done, spokenResponse: "Typed your note.", action: .done(summary: "Typed Hello Mac"))
        ])

        var spokenMessages: [String] = []
        let orchestrator = AgentOrchestrator(
            screenCapture: CountingScreenCapture(),
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 5, postActionDelaySeconds: 0) },
            decisionProviderBuilder: { provider },
            onSpeak: { spokenMessages.append($0) }
        )

        orchestrator.run(goal: "Write Hello Mac in Notes")

        try await waitUntil { !orchestrator.phase.isActive }

        XCTAssertEqual(orchestrator.phase, .completed(summary: "Typed your note."))
        XCTAssertEqual(executor.executedActions, [
            .openApp(name: "Notes"),
            .typeText(text: "Hello Mac")
        ])
        XCTAssertEqual(orchestrator.steps.count, 3)
        XCTAssertEqual(spokenMessages, ["Typed your note."])
    }

    func testConfirmationGateApprovesAndExecutes() async throws {
        let executor = RecordingActionExecutor()
        let provider = ScriptedDecisionProvider(decisions: [
            AgentDecision(
                thought: "Need user confirmation before quitting app",
                status: .needConfirmation,
                spokenResponse: "Should I quit Safari?",
                action: .keyPress(key: "q", modifiers: [.command])
            ),
            AgentDecision(thought: "All done", status: .done, action: .done(summary: "Safari closed"))
        ])

        let orchestrator = AgentOrchestrator(
            screenCapture: CountingScreenCapture(),
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 5, postActionDelaySeconds: 0) },
            decisionProviderBuilder: { provider }
        )

        orchestrator.run(goal: "Quit Safari")

        try await waitUntil {
            if case .awaitingConfirmation = orchestrator.phase { return true }
            return false
        }

        XCTAssertTrue(executor.executedActions.isEmpty)
        orchestrator.approvePendingAction()

        try await waitUntil { !orchestrator.phase.isActive }

        XCTAssertEqual(orchestrator.phase, .completed(summary: "Safari closed"))
        XCTAssertEqual(executor.executedActions, [.keyPress(key: "q", modifiers: [.command])])
    }

    func testConfirmationGateDeniesAndStops() async throws {
        let executor = RecordingActionExecutor()
        let provider = ScriptedDecisionProvider(decisions: [
            AgentDecision(
                thought: "Quit app with Cmd+Q",
                status: .continue,
                action: .keyPress(key: "q", modifiers: [.command])
            )
        ])

        let orchestrator = AgentOrchestrator(
            screenCapture: CountingScreenCapture(),
            actionExecutor: executor,
            configurationProvider: {
                AgentConfiguration(
                    maxSteps: 5,
                    confirmDestructiveActions: true,
                    postActionDelaySeconds: 0
                )
            },
            decisionProviderBuilder: { provider }
        )

        orchestrator.run(goal: "Quit the front app")

        try await waitUntil {
            if case .awaitingConfirmation = orchestrator.phase { return true }
            return false
        }

        orchestrator.denyPendingAction()

        try await waitUntil { !orchestrator.phase.isActive }

        XCTAssertTrue(executor.executedActions.isEmpty)
        if case .failed(let message) = orchestrator.phase {
            XCTAssertTrue(message.contains("declined"))
        } else {
            XCTFail("Expected failed phase after denial, got \(orchestrator.phase)")
        }
    }

    func testRoutineActionSpeaksDoneAndSummarizesWithoutRepeatingPrompt() async throws {
        let executor = RecordingActionExecutor()
        let provider = ScriptedDecisionProvider(decisions: [
            AgentDecision(thought: "Close tab", status: .done, action: .shortcut(.browserTab(operation: .close)))
        ])
        var spokenMessages: [String] = []

        let orchestrator = AgentOrchestrator(
            screenCapture: CountingScreenCapture(),
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 4, postActionDelaySeconds: 0, verifyActions: false) },
            decisionProviderBuilder: { provider },
            onSpeak: { spokenMessages.append($0) }
        )

        let rawPrompt = "Hey can you please close this current tab in my browser right now"
        orchestrator.run(goal: rawPrompt, localRouting: false)
        try await waitUntil { !orchestrator.phase.isActive }

        XCTAssertEqual(orchestrator.phase, .completed(summary: "Closed the browser tab"))
        XCTAssertEqual(spokenMessages, ["Done."])
    }

    func testScreenQuestionUsesCompletionSummarizerAndSpeaksAnswer() async throws {
        let executor = RecordingActionExecutor()
        let provider = ScriptedDecisionProvider(decisions: [])
        let summarizer = StubCompletionSummarizer(answer: "You are viewing the AutoMac pull request with 3 comments.")
        var spokenMessages: [String] = []

        let orchestrator = AgentOrchestrator(
            screenCapture: CountingScreenCapture(),
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 4, postActionDelaySeconds: 0, verifyActions: false) },
            decisionProviderBuilder: { provider },
            completionSummarizerBuilder: { summarizer },
            onSpeak: { spokenMessages.append($0) }
        )

        orchestrator.run(goal: "What is on my screen right now?")
        try await waitUntil { !orchestrator.phase.isActive }

        XCTAssertEqual(orchestrator.phase, .completed(summary: "You are viewing the AutoMac pull request with 3 comments."))
        XCTAssertEqual(spokenMessages, ["You are viewing the AutoMac pull request with 3 comments."])
    }

    func testCompoundMultiInstructionGoalContinuesAfterPauseToExecuteRemainingSteps() async throws {
        let executor = RecordingActionExecutor()
        let provider = ScriptedDecisionProvider(decisions: [
            AgentDecision(thought: "Pause audio first", status: .continue, action: .shortcut(.youtubePlayback(YouTubeIntent(pause: true, explicit: true)))),
            AgentDecision(thought: "Search YouTube for latest MKBHD", status: .continue, action: .shortcut(.siteSearch(site: "youtube", query: "latest MKBHD"))),
            AgentDecision(thought: "Click latest MKBHD video", status: .continue, action: .click(x: 360, y: 380)),
            AgentDecision(thought: "Video playing", status: .done, action: .done(summary: "Paused audio and started latest MKBHD video"))
        ])
        let orchestrator = AgentOrchestrator(
            screenCapture: CountingScreenCapture(),
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 6, postActionDelaySeconds: 0, verifyActions: false) },
            decisionProviderBuilder: { provider }
        )
        @MainActor final class InstantPauseAccess: PlayerAccess {
            func identify(background: Bool) -> PlayerTarget? { nil }
            func state(_ target: PlayerTarget) -> PlayerState { .stale }
            func raise(_ target: PlayerTarget) async -> Bool { false }
            func press(_ target: PlayerTarget, expecting: PlayerState) -> Bool { false }
            func sendSystemMediaPlayPause() -> Bool { true }
        }
        orchestrator.playback = YouTubePlayback(access: InstantPauseAccess())

        orchestrator.run(goal: "Pause the audio and play the latest MKBHD video")
        try await waitUntil { !orchestrator.phase.isActive }

        XCTAssertEqual(orchestrator.steps.count, 4)
        XCTAssertEqual(executor.executedActions, [
            .shortcut(.siteSearch(site: "youtube", query: "latest MKBHD")),
            .click(x: 360, y: 380)
        ])
        guard case .completed = orchestrator.phase else {
            return XCTFail("Expected completed phase for compound goal, got \(orchestrator.phase)")
        }
    }

    func testHUDHitGeometryDetectsCGOverlapWithAppKitPanelFrame() {
        let panelFrame = CGRect(x: 900, y: 660, width: 520, height: 200)
        let mainHeight: CGFloat = 900

        XCTAssertTrue(HUDHitGeometry.cgPoint(CGPoint(x: 1100, y: 120), intersectsAppKitFrame: panelFrame, mainDisplayHeight: mainHeight))
        XCTAssertTrue(HUDHitGeometry.cgPoint(CGPoint(x: 880, y: 120), intersectsAppKitFrame: panelFrame, mainDisplayHeight: mainHeight, margin: 36))
        XCTAssertFalse(HUDHitGeometry.cgPoint(CGPoint(x: 300, y: 500), intersectsAppKitFrame: panelFrame, mainDisplayHeight: mainHeight))
        XCTAssertTrue(HUDHitGeometry.cgPoints(
            [CGPoint(x: 800, y: 100), CGPoint(x: 1200, y: 350)],
            intersectAppKitFrame: panelFrame,
            mainDisplayHeight: mainHeight
        ))
    }

    func testActionExecutionWrapsClicksWithHUDPassThroughAndNonBlockingCursorCue() async throws {
        let executor = RecordingActionExecutor()
        let provider = ScriptedDecisionProvider(decisions: [
            AgentDecision(thought: "Click button", status: .continue, action: .click(x: 500, y: 250)),
            AgentDecision(thought: "Done", status: .done, action: .done(summary: "Clicked button"))
        ])

        var events: [String] = []
        var capturedPointerPoints: [[CGPoint]] = []

        let orchestrator = AgentOrchestrator(
            screenCapture: CountingScreenCapture(),
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 4, postActionDelaySeconds: 0) },
            decisionProviderBuilder: { provider },
            onCursorCue: { _ in events.append("cursorCue") },
            onBeginActionExecution: { points in
                events.append("begin")
                capturedPointerPoints.append(points)
                return false
            },
            onEndActionExecution: {
                events.append("end")
            }
        )

        let start = ContinuousClock.now
        orchestrator.run(goal: "Click the button", localRouting: false)
        try await waitUntil { !orchestrator.phase.isActive }
        let elapsed = ContinuousClock.now - start

        // Must NOT pay the old 185ms blocking ghost-cursor sleep!
        XCTAssertLessThan(elapsed, .milliseconds(160))

        XCTAssertEqual(capturedPointerPoints.count, 1)
        XCTAssertEqual(capturedPointerPoints[0].count, 1)
        XCTAssertEqual(capturedPointerPoints[0][0].x, 720, accuracy: 0.5)
        XCTAssertEqual(capturedPointerPoints[0][0].y, 225, accuracy: 0.5)

        let beginIdx = events.firstIndex(of: "begin")
        let cueIdx = events.firstIndex(of: "cursorCue")
        let endIdx = events.lastIndex(of: "end")
        XCTAssertNotNil(beginIdx)
        XCTAssertNotNil(cueIdx)
        XCTAssertNotNil(endIdx)
        XCTAssertLessThan(beginIdx!, cueIdx!)
        XCTAssertLessThan(cueIdx!, endIdx!)
    }

    func testCompoundCloseAppAndPlayLatestVideoExecutesBothParts() async throws {
        let executor = RecordingActionExecutor()
        let provider = ScriptedDecisionProvider(decisions: [
            AgentDecision(thought: "Quit Cursor first", status: .continue, action: .shortcut(.quitApp(name: "Cursor"))),
            AgentDecision(thought: "Search YouTube for MKBHD latest", status: .continue, action: .shortcut(.siteSearch(site: "youtube", query: "MKBHD latest"))),
            AgentDecision(thought: "Click latest video", status: .continue, action: .click(x: 360, y: 380)),
            AgentDecision(thought: "Done", status: .done, action: .done(summary: "Quit Cursor and played latest MKBHD video"))
        ])

        let orchestrator = AgentOrchestrator(
            screenCapture: CountingScreenCapture(),
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 6, postActionDelaySeconds: 0, verifyActions: false) },
            decisionProviderBuilder: { provider }
        )

        orchestrator.run(goal: "Close the cursor app and play an MKBHD video the latest one", localRouting: true)
        try await waitUntil { !orchestrator.phase.isActive }

        XCTAssertEqual(executor.executedActions, [
            .shortcut(.quitApp(name: "Cursor")),
            .shortcut(.siteSearch(site: "youtube", query: "MKBHD latest")),
            .click(x: 360, y: 380)
        ])
        guard case .completed(let summary) = orchestrator.phase else {
            return XCTFail("Expected completed phase, got \(orchestrator.phase)")
        }
        XCTAssertTrue(summary.contains("Quit Cursor"), "Expected summary to include Quit Cursor, got: \(summary)")
    }

    func testPreClickGuardSkipsNonClickableStaticHeaderAndFeedsDiagnosisToNextStep() async throws {
        let executor = RecordingActionExecutor()
        let capture = CountingScreenCapture()
        let provider = ScriptedDecisionProvider(decisions: [
            // Step 1 tries to click non-clickable "December 2026" header -> guard skips without dispatching!
            AgentDecision(thought: "Click December 2026", status: .continue, action: .click(x: 240, y: 125)),
            // Step 2 uses Calendar's Go to Date shortcut after seeing NON-CLICKABLE feedback!
            AgentDecision(thought: "Use Shift+Cmd+T", status: .done, action: .keyPress(key: "t", modifiers: [.command, .shift]))
        ])

        let orchestrator = AgentOrchestrator(
            screenCapture: capture,
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 6, postActionDelaySeconds: 0, verifyActions: false) },
            decisionProviderBuilder: { provider }
        )
        orchestrator.clickabilityHitTester = { _ in
            AccessibilityInspector.AXHitResult(
                role: "AXStaticText",
                label: "December 2026",
                isClickable: false,
                isInWebContent: false
            )
        }

        orchestrator.run(goal: "Click December 2026 to change date", localRouting: true)
        try await waitUntil { !orchestrator.phase.isActive }

        // The dead click on "December 2026" was NEVER dispatched; only Shift+Cmd+T ran, and capture was reused!
        XCTAssertEqual(executor.executedActions, [.keyPress(key: "t", modifiers: [.command, .shift])])
        XCTAssertEqual(capture.captureCount, 1, "Skipped non-clickable header must reuse existing screen capture")
        XCTAssertEqual(orchestrator.steps.first?.verified, false)
        XCTAssertTrue(orchestrator.steps.first?.verificationNote?.contains("NON-CLICKABLE") ?? false)
        guard case .completed = orchestrator.phase else {
            return XCTFail("Expected completed phase, got \(orchestrator.phase)")
        }
    }

    private func waitUntil(timeoutSeconds: Double = 3.0, condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Timed out waiting for condition")
    }
}
