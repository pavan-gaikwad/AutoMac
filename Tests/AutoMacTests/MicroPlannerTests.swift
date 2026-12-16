import CoreGraphics
import Foundation
import XCTest
@testable import AutoMacCore

@MainActor
final class MicroPlannerTests: XCTestCase {
    private final class MockHTTPClient: HTTPClientProtocol, @unchecked Sendable {
        var lastRequest: URLRequest?
        let responseJSON: String

        init(responseJSON: String) {
            self.responseJSON = responseJSON
        }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            lastRequest = request
            let http = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (Data(responseJSON.utf8), http)
        }
    }

    private final class PlanSpyExtractor: TextPayloadExtracting, @unchecked Sendable {
        let payload: ExtractedTextPayload
        private(set) var includePlanCalls: [Bool] = []
        private(set) var receivedTranscripts: [String] = []

        init(payload: ExtractedTextPayload) {
            self.payload = payload
        }

        func extract(transcript: String, activeAppName: String?, activeWindowTitle: String?) async -> ExtractedTextPayload {
            receivedTranscripts.append(transcript)
            includePlanCalls.append(false)
            return payload
        }

        func extract(
            transcript: String,
            snapshot: MacSystemSnapshot?,
            conversationHistory: [ConversationTurn],
            includePlan: Bool
        ) async -> ExtractedTextPayload {
            receivedTranscripts.append(transcript)
            includePlanCalls.append(includePlan)
            return payload
        }
    }

    private final class FailingFastOSDecider: FastOSDeciding, @unchecked Sendable {
        let modelName = "test/should-not-run"
        private(set) var callCount = 0

        func decide(_ request: FastOSRequest) async throws -> FastOSDecision {
            callCount += 1
            return FastOSDecision(actionKind: .visualInteract, confidence: 0.9, modelName: modelName)
        }
    }

    private final class CountingCapture: ScreenCapturing, @unchecked Sendable {
        private(set) var captureCount = 0

        func captureActiveScreen(goal: String?) async throws -> ScreenContext {
            captureCount += 1
            return ScreenContext(
                imageData: Data([0xFF, 0xD8, 0xFF, UInt8(captureCount & 0xFF)]),
                cleanImageData: Data([0xFF, 0xD8, 0xFF, UInt8(captureCount & 0xFF)]),
                displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                imageWidth: 1280,
                imageHeight: 720,
                frontmostAppName: "Safari",
                visibleWindows: ["Safari: YouTube"]
            )
        }
    }

    private final class RecordingExecutor: ActionExecuting, @unchecked Sendable {
        private(set) var executed: [MacAction] = []

        func execute(_ action: MacAction, displayBounds: CGRect) async -> ActionExecutionResult {
            executed.append(action)
            return ActionExecutionResult(succeeded: true, message: "Executed \(action.humanReadableSummary)")
        }
    }

    private final class ScriptedVisualProvider: DecisionModelProvider, @unchecked Sendable {
        let kind: ModelProviderKind = .openRouter
        let modelName = "test/visual-jev"
        private var queue: [AgentDecision]
        private(set) var receivedRequests: [DecisionRequest] = []

        init(decisions: [AgentDecision]) {
            self.queue = decisions
        }

        func decideNextAction(request: DecisionRequest) async throws -> AgentDecision {
            receivedRequests.append(request)
            if !queue.isEmpty {
                return queue.removeFirst()
            }
            return AgentDecision(thought: "Done", status: .done, action: .done(summary: "Finished"))
        }
    }

    private final class ScriptedVerifier: ActionVerifying, @unchecked Sendable {
        private var results: [Bool]

        init(results: [Bool]) {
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
            let ok = results.isEmpty ? true : results.removeFirst()
            return VerificationResult(
                verified: ok,
                goalAchieved: false,
                summary: ok ? "Verified via screen change" : "No visible change"
            )
        }
    }

    func testShouldDecomposeGatesSingleStepAndDetectsMultiStepGoals() {
        // Single-step commands: 0ms planner overhead!
        XCTAssertFalse(OpenRouterTextPayloadExtractor.shouldDecompose("Make the video full screen"))
        XCTAssertFalse(OpenRouterTextPayloadExtractor.shouldDecompose("Right click the PDF"))
        XCTAssertFalse(OpenRouterTextPayloadExtractor.shouldDecompose("Close Slack"))
        XCTAssertFalse(OpenRouterTextPayloadExtractor.shouldDecompose("Click the blue button"))
        XCTAssertFalse(OpenRouterTextPayloadExtractor.shouldDecompose("What is on my screen?"))

        // Multi-step & implicit compound commands: trigger Micro-Decomposer!
        XCTAssertTrue(OpenRouterTextPayloadExtractor.shouldDecompose("Close Cursor, search YouTube for MKBHD, play the latest video, and make it full screen"))
        XCTAssertTrue(OpenRouterTextPayloadExtractor.shouldDecompose("Play the latest MKBHD video"))
        XCTAssertTrue(OpenRouterTextPayloadExtractor.shouldDecompose("Message Sarah saying I am on my way"))
        XCTAssertTrue(OpenRouterTextPayloadExtractor.shouldDecompose("Create a new note about weekend groceries"))
        XCTAssertTrue(OpenRouterTextPayloadExtractor.shouldDecompose("In Notes write hello world"))
    }

    func testTextPayloadExtractorParsesHybridNativeAndVisualMicroPlanSteps() async {
        let jsonResp = #"""
        {
          "choices": [
            {
              "message": {
                "content": "{\"text_to_type\":\"MKBHD\",\"site\":\"youtube\",\"url\":null,\"app_query\":null,\"resolved_goal\":null,\"steps\":[{\"kind\":\"native\",\"op\":\"quit_app\",\"target\":\"Cursor\"},{\"kind\":\"native\",\"op\":\"site_search\",\"site\":\"youtube\",\"query\":\"MKBHD\"},{\"kind\":\"visual\",\"focus\":\"click the latest MKBHD video\"},{\"kind\":\"visual\",\"focus\":\"double-click the video player to make it full screen\"},{\"kind\":\"native\",\"op\":\"gesture\",\"target\":\"zoom_in\"}]}"
              }
            }
          ]
        }
        """#
        let client = MockHTTPClient(responseJSON: jsonResp)
        let extractor = OpenRouterTextPayloadExtractor(apiKey: "sk-test", httpClient: client)
        let snapshot = MacSystemSnapshot(
            hardwareModel: "Mac",
            architecture: "arm64",
            macOSVersion: "15",
            frontmostAppName: "Safari",
            activeWindowTitle: "New Tab",
            openApps: [OpenAppState(name: "Cursor", isFrontmost: false), OpenAppState(name: "Safari", isFrontmost: true)]
        )

        let payload = await extractor.extract(
            transcript: "Close Cursor, search YouTube for MKBHD, play the latest video, and make it full screen",
            snapshot: snapshot,
            conversationHistory: [],
            includePlan: true
        )

        XCTAssertEqual(payload.steps, [
            .native(.quitApp(name: "Cursor")),
            .native(.siteSearch(site: "youtube", query: "MKBHD")),
            .visual(focus: "click the latest MKBHD video"),
            .visual(focus: "double-click the video player to make it full screen"),
            .native(.gesture(.zoomIn))
        ])

        let sentBody = String(data: client.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(sentBody.contains("Open Mac Apps: Cursor, Safari[active]"))
        XCTAssertTrue(sentBody.contains("Step schema"))
    }

    func testOrchestratorExecutes4StepHybridPlanSkippingFastOSAndScopingVisualHints() async throws {
        let plan = ExtractedTextPayload(
            textToType: "MKBHD",
            site: "youtube",
            steps: [
                .native(.quitApp(name: "Cursor")),
                .native(.siteSearch(site: "youtube", query: "MKBHD")),
                .visual(focus: "click the latest MKBHD video"),
                .visual(focus: "double-click the video player to make it full screen")
            ]
        )
        let extractor = PlanSpyExtractor(payload: plan)
        let fastDecider = FailingFastOSDecider()
        let executor = RecordingExecutor()
        let capture = CountingCapture()
        let verifier = ScriptedVerifier(results: [true, true])
        let visualProvider = ScriptedVisualProvider(decisions: [
            AgentDecision(thought: "Picked click_box_primary", status: .continue, action: .click(x: 340, y: 420)),
            AgentDecision(thought: "Picked double_click_box_primary", status: .continue, action: .click(x: 500, y: 450, button: .left, clickCount: 2))
        ])

        let orchestrator = AgentOrchestrator(
            screenCapture: capture,
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 8, postActionDelaySeconds: 0, verifyActions: true) },
            decisionProviderBuilder: { visualProvider },
            actionVerifierBuilder: { verifier },
            fastOSDeciderBuilder: { fastDecider },
            textPayloadExtractorBuilder: { extractor },
            snapshotProvider: { MacSystemSnapshot(hardwareModel: "Mac", architecture: "arm64", macOSVersion: "15", frontmostAppName: "Safari") }
        )

        orchestrator.run(goal: "Close Cursor, search YouTube for MKBHD, play the latest video, and make it full screen")

        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && orchestrator.phase.isActive {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        guard case .completed = orchestrator.phase else {
            return XCTFail("Expected completed phase, got \(orchestrator.phase)")
        }

        // FastOSDecider must be completely bypassed!
        XCTAssertEqual(fastDecider.callCount, 0)
        XCTAssertEqual(extractor.includePlanCalls, [true])

        // All 4 actions executed in exact planned order: 2 native ($0) + 2 laser-focused visual!
        XCTAssertEqual(executor.executed, [
            .shortcut(.quitApp(name: "Cursor")),
            .shortcut(.siteSearch(site: "youtube", query: "MKBHD")),
            .click(x: 340, y: 420),
            .click(x: 500, y: 450, button: .left, clickCount: 2)
        ])

        // Exactly 2 visual Decision Model calls (no wasted 3rd confirmation call!) with crisp scoped visualFocusHint
        XCTAssertEqual(visualProvider.receivedRequests.count, 2)
        XCTAssertEqual(visualProvider.receivedRequests[0].visualFocusHint, "click the latest MKBHD video")
        XCTAssertNil(visualProvider.receivedRequests[0].extractedPayload, "Click step must not inherit unrelated search text")
        XCTAssertEqual(visualProvider.receivedRequests[1].visualFocusHint, "double-click the video player to make it full screen")
        // Step 3 capture + Step 3 verify (reused for Step 4!) + Step 4 verify = 3 captures total (not 4)
        XCTAssertEqual(capture.captureCount, 3)
    }

    func testPreparatoryScrollDoesNotPrematurelyAdvanceVisualPlanStep() async throws {
        let plan = ExtractedTextPayload(steps: [
            .visual(focus: "click Submit button"),
            .visual(focus: "click Confirm")
        ])
        let extractor = PlanSpyExtractor(payload: plan)
        let executor = RecordingExecutor()
        let capture = CountingCapture()
        let verifier = ScriptedVerifier(results: [true, true, true])
        let visualProvider = ScriptedVisualProvider(decisions: [
            // Attempt 1 on Step 1: scroll down to reveal Submit button -> should stay on Step 1!
            AgentDecision(thought: "Picked scroll_down", status: .continue, action: .scroll(x: 500, y: 500, deltaX: 0, deltaY: -6)),
            // Attempt 2 on Step 1: click Submit -> advances to Step 2!
            AgentDecision(thought: "Picked click_box_primary", status: .continue, action: .click(x: 400, y: 700)),
            // Step 2: click Confirm -> completes!
            AgentDecision(thought: "Picked click_box_primary", status: .continue, action: .click(x: 600, y: 500))
        ])

        let orchestrator = AgentOrchestrator(
            screenCapture: capture,
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 8, postActionDelaySeconds: 0, verifyActions: true) },
            decisionProviderBuilder: { visualProvider },
            actionVerifierBuilder: { verifier },
            textPayloadExtractorBuilder: { extractor },
            snapshotProvider: { MacSystemSnapshot(hardwareModel: "Mac", architecture: "arm64", macOSVersion: "15") }
        )

        orchestrator.run(goal: "Click Submit and then click Confirm")

        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && orchestrator.phase.isActive {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        guard case .completed = orchestrator.phase else {
            return XCTFail("Expected completed phase, got \(orchestrator.phase)")
        }

        XCTAssertEqual(visualProvider.receivedRequests.map(\.visualFocusHint), [
            "click Submit button",
            "click Submit button",
            "click Confirm"
        ])
    }

    func testLazyStallRecoveryInvokesMicroPlannerOnlyAfterTwoUnverifiedAttempts() async throws {
        let recoveryPlan = ExtractedTextPayload(steps: [
            .native(.gesture(.zoomReset)),
            .visual(focus: "double-click the video player")
        ])
        let extractor = PlanSpyExtractor(payload: recoveryPlan)
        let executor = RecordingExecutor()
        let capture = CountingCapture()
        // First 2 clicks fail verification -> triggers stall recovery plan -> recovery visual click succeeds!
        let verifier = ScriptedVerifier(results: [false, false, true])
        let visualProvider = ScriptedVisualProvider(decisions: [
            AgentDecision(thought: "Click 1", status: .continue, action: .click(x: 100, y: 100)),
            AgentDecision(thought: "Click 2", status: .continue, action: .click(x: 120, y: 120)),
            AgentDecision(thought: "Double-click video", status: .continue, action: .click(x: 500, y: 450, button: .left, clickCount: 2))
        ])

        let orchestrator = AgentOrchestrator(
            screenCapture: capture,
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 8, postActionDelaySeconds: 0, verifyActions: true) },
            decisionProviderBuilder: { visualProvider },
            actionVerifierBuilder: { verifier },
            textPayloadExtractorBuilder: { extractor },
            snapshotProvider: { MacSystemSnapshot(hardwareModel: "Mac", architecture: "arm64", macOSVersion: "15") }
        )

        // Single-step visual goal -> 0 up-front planner calls; only triggers recovery after 2 unverified steps!
        orchestrator.run(goal: "Make the video full screen")

        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && orchestrator.phase.isActive {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        guard case .completed = orchestrator.phase else {
            return XCTFail("Expected completed phase after stall recovery, got \(orchestrator.phase)")
        }

        XCTAssertEqual(extractor.includePlanCalls.filter { $0 }.count, 1, "Recovery planner should fire exactly once on stall")
        XCTAssertTrue(executor.executed.contains(.shortcut(.gesture(.zoomReset))))
        XCTAssertEqual(executor.executed.last, .click(x: 500, y: 450, button: .left, clickCount: 2))
    }

    func testSettingsStorePersistsPlannerModelAndExtractorRoutesPlanVsExtractModels() async {
        let suiteName = "com.automac.tests.planner.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults, keychain: KeychainService(serviceName: suiteName))
        XCTAssertTrue(store.microPlannerEnabled)
        XCTAssertEqual(store.plannerModelName, OpenRouterTextPayloadExtractor.defaultPlannerModel)

        store.plannerModelName = "google/gemini-2.5-flash"
        store.microPlannerEnabled = false

        let reloaded = SettingsStore(defaults: defaults, keychain: KeychainService(serviceName: suiteName))
        XCTAssertEqual(reloaded.plannerModelName, "google/gemini-2.5-flash")
        XCTAssertFalse(reloaded.microPlannerEnabled)
        XCTAssertFalse(reloaded.agentConfiguration.microPlannerEnabled)

        // Verify OpenRouterTextPayloadExtractor routes to plannerModelName when includePlan == true and modelName when false
        let client = MockHTTPClient(responseJSON: #"{"choices":[{"message":{"content":"{\"text_to_type\":\"jazz\",\"steps\":[]}"}}]}"#)
        let extractor = OpenRouterTextPayloadExtractor(
            apiKey: "sk-test",
            modelName: "google/gemini-2.5-flash-lite",
            plannerModelName: "google/gemini-2.5-flash",
            httpClient: client
        )
        _ = await extractor.extract(transcript: "play jazz", snapshot: nil, conversationHistory: [], includePlan: false)
        let extractBody = String(data: client.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(extractBody.contains("\"google/gemini-2.5-flash-lite\""))

        _ = await extractor.extract(transcript: "open Music and play jazz", snapshot: nil, conversationHistory: [], includePlan: true)
        let planBody = String(data: client.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(planBody.contains("\"google/gemini-2.5-flash\""))
    }
}
