import AVFoundation
import CoreGraphics
import Foundation
import XCTest
@testable import AutoMacCore

@MainActor
final class StreamingDecisionArchitectureTests: XCTestCase {
    private final class StubHTTPClient: HTTPClientProtocol, @unchecked Sendable {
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

    private final class ScriptedFastOSDecider: FastOSDeciding, @unchecked Sendable {
        let modelName = "test/fast-os-decider"
        private var queue: [FastOSDecision]
        private(set) var receivedRequests: [FastOSRequest] = []

        init(decisions: [FastOSDecision]) {
            self.queue = decisions
        }

        func decide(_ request: FastOSRequest) async throws -> FastOSDecision {
            receivedRequests.append(request)
            if !queue.isEmpty {
                return queue.removeFirst()
            }
            return FastOSDecision(actionKind: .visualInteract, confidence: 0.9, modelName: modelName)
        }
    }

    private final class StubTextPayloadExtractor: TextPayloadExtracting, @unchecked Sendable {
        let payload: ExtractedTextPayload
        private(set) var callCount = 0

        init(payload: ExtractedTextPayload) {
            self.payload = payload
        }

        func extract(transcript: String, activeAppName: String?, activeWindowTitle: String?) async -> ExtractedTextPayload {
            callCount += 1
            return payload
        }
    }

    private final class RecordingExecutor: ActionExecuting, @unchecked Sendable {
        private(set) var executed: [MacAction] = []

        func execute(_ action: MacAction, displayBounds: CGRect) async -> ActionExecutionResult {
            executed.append(action)
            return ActionExecutionResult(succeeded: true, message: "Executed \(action.humanReadableSummary)")
        }
    }

    private final class CountingScreenCapture: ScreenCapturing, @unchecked Sendable {
        private(set) var captureCount = 0

        func captureActiveScreen(goal: String?) async throws -> ScreenContext {
            captureCount += 1
            return ScreenContext(
                imageData: Data([0xFF, 0xD8, 0xFF, UInt8(captureCount & 0xFF)]),
                cleanImageData: Data([0xFF, 0xD8, 0xFF, UInt8(captureCount & 0xFF)]),
                displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                imageWidth: 1280,
                imageHeight: 720,
                frontmostAppName: "Music",
                frontmostAppBundleID: "com.apple.Music",
                visibleWindows: ["Music: Search"],
                uiElements: [
                    UIElementTarget(
                        index: 1,
                        role: "AXSearchField",
                        label: "Apple Music",
                        normalizedCenter: NormalizedPoint(x: 320, y: 140),
                        normalizedRect: CGRect(x: 200, y: 120, width: 240, height: 40),
                        isTextInput: true
                    )
                ]
            )
        }
    }

    private final class ScriptedVisualProvider: DecisionModelProvider, @unchecked Sendable {
        let kind: ModelProviderKind = .openRouter
        let modelName = "test/visual-decider"
        private var decisions: [AgentDecision]
        private(set) var receivedRequests: [DecisionRequest] = []

        init(decisions: [AgentDecision]) {
            self.decisions = decisions
        }

        func decideNextAction(request: DecisionRequest) async throws -> AgentDecision {
            receivedRequests.append(request)
            if !decisions.isEmpty {
                return decisions.removeFirst()
            }
            return AgentDecision(thought: "Done", status: .done, action: .done(summary: "Finished"))
        }
    }

    private final class SpyVerifier: ActionVerifying, @unchecked Sendable {
        private(set) var modelVerificationFlags: [Bool] = []

        func verify(
            action: MacAction,
            goal: String,
            stepInstruction: String?,
            before: ScreenContext,
            after: ScreenContext,
            useModelVerification: Bool
        ) async -> VerificationResult {
            modelVerificationFlags.append(useModelVerification)
            return VerificationResult(verified: true, goalAchieved: false, summary: "Verified natively")
        }
    }

    private func sampleSnapshot() -> MacSystemSnapshot {
        MacSystemSnapshot(
            hardwareModel: "Mac16,1",
            architecture: "arm64",
            macOSVersion: "macOS 15",
            defaultBrowserName: "Firefox",
            displaySummary: "1440x900",
            frontmostAppName: "T3 Code (Beta)",
            frontmostAppBundleID: "com.t3tools.t3code",
            activeWindowTitle: "automac",
            openApps: [
                OpenAppState(name: "T3 Code (Beta)", bundleIdentifier: "com.t3tools.t3code", isFrontmost: true),
                OpenAppState(name: "Cursor", bundleIdentifier: "com.todesktop.230313mzl4w4u92", isFrontmost: false),
                OpenAppState(name: "Firefox", bundleIdentifier: "org.mozilla.firefox", isFrontmost: false)
            ],
            installedAppsSample: ["Music", "Safari", "Google Chrome", "Cursor", "Firefox"],
            browserTabs: [
                BrowserTabInfo(
                    browserName: "Firefox",
                    browserBundleID: "org.mozilla.firefox",
                    windowIndex: 1,
                    tabIndex: 2,
                    title: "MKBHD - YouTube",
                    isActive: false,
                    mediaStatus: .playing
                )
            ]
        )
    }

    func testFastOSDeciderSendsTextOnlyFactoredMultiQuestionPayloadAndDecodes() async throws {
        let json = """
        {
          "id": "dec-fast-1",
          "model": "google/gemini-decision-1",
          "answers": {
            "action_kind": { "type": "choice", "choice": "open_app", "confidence": 0.91 },
            "target_app": { "type": "choice", "choice": "app_music", "confidence": 0.96 },
            "target_tab": { "type": "choice", "choice": "none", "confidence": 0.99 },
            "needs_text_payload": { "type": "noul", "noul": 0.88 },
            "more_steps_remaining": { "type": "noul", "noul": 0.92 }
          },
          "usage": { "cost": 0.00012 }
        }
        """
        let client = StubHTTPClient(responseJSON: json)
        let decider = OpenRouterFastOSDecider(apiKey: "sk-test", modelName: "google/gemini-decision-1", httpClient: client)

        let decision = try await decider.decide(FastOSRequest(
            transcript: "Open Music and play me some chill Hindi music",
            snapshot: sampleSnapshot()
        ))

        XCTAssertEqual(decision.actionKind, .openApp)
        XCTAssertEqual(decision.targetApp, "Music")
        XCTAssertTrue(decision.needsTextPayload)
        XCTAssertTrue(decision.moreStepsRemaining)
        XCTAssertNil(decision.targetTab)

        // Must be strictly text-only (ZERO image_url in Fast OS Lane!)
        let sentBody = String(data: client.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertFalse(sentBody.contains("image_url"), "Fast OS Lane must not upload screenshots")
        XCTAssertTrue(sentBody.contains("target_app"))
        XCTAssertTrue(sentBody.contains("target_tab"))
        XCTAssertTrue(sentBody.contains("needs_text_payload"))
    }

    func testTextPayloadExtractorParsesJSONAndFallsBackLocally() async {
        let jsonResp = """
        {
          "choices": [
            {
              "message": {
                "content": "```json\\n{\\"text_to_type\\": \\"chill Hindi music\\", \\"site\\": null, \\"url\\": null, \\"app_query\\": null}\\n```"
              }
            }
          ]
        }
        """
        let client = StubHTTPClient(responseJSON: jsonResp)
        let extractor = OpenRouterTextPayloadExtractor(apiKey: "sk-test", httpClient: client)
        let extracted = await extractor.extract(
            transcript: "Open Music and play me some chill Hindi music",
            activeAppName: "Music",
            activeWindowTitle: "Search"
        )
        XCTAssertEqual(extracted.textToType, "chill Hindi music")
        XCTAssertNil(extracted.site)

        // Local fallback when API key is blank
        let localExtractor = OpenRouterTextPayloadExtractor(apiKey: "")
        let local = await localExtractor.extract(
            transcript: "Close the cursor app and play latest video by MKBHD",
            activeAppName: nil,
            activeWindowTitle: nil
        )
        XCTAssertEqual(local.site, "youtube")
        XCTAssertEqual(local.textToType, "MKBHD latest")
    }

    func testOrchestratorTwoLaneLoopRunsFastOSWithoutScreenshotsThenVisualWithPreExtractedPayloadAndFastNativeVerification() async throws {
        let snapshot = sampleSnapshot()
        let executor = RecordingExecutor()
        let capture = CountingScreenCapture()
        let verifier = SpyVerifier()
        let extractor = StubTextPayloadExtractor(payload: ExtractedTextPayload(textToType: "chill Hindi music"))

        // Fast OS Lane handles Step 1 (Quit Cursor) and Step 2 (Open Music) with ZERO screenshots,
        // then hands off to Visual Lane (.visualInteract) on Step 3 (and stays in Visual Lane until done)!
        let fastDecider = ScriptedFastOSDecider(decisions: [
            FastOSDecision(
                actionKind: .closeApp,
                confidence: 0.95,
                needsTextPayloadProbability: 0.85,
                moreStepsRemainingProbability: 0.95,
                targetApp: "Cursor",
                modelName: "test/fast"
            ),
            FastOSDecision(
                actionKind: .openApp,
                confidence: 0.93,
                needsTextPayloadProbability: 0.85,
                moreStepsRemainingProbability: 0.90,
                targetApp: "Music",
                modelName: "test/fast"
            ),
            FastOSDecision(
                actionKind: .visualInteract,
                confidence: 0.91,
                needsTextPayloadProbability: 0.85,
                moreStepsRemainingProbability: 0.50,
                modelName: "test/fast"
            )
        ])

        let visualProvider = ScriptedVisualProvider(decisions: [
            AgentDecision(
                thought: "Click Apple Music search and type chill Hindi music",
                status: .continue,
                action: .clickAndType(x: 320, y: 140, text: "chill Hindi music", pressReturn: true)
            ),
            AgentDecision(
                thought: "Music search submitted",
                status: .done,
                action: .done(summary: "Searching chill Hindi music")
            )
        ])

        let orchestrator = AgentOrchestrator(
            screenCapture: capture,
            actionExecutor: executor,
            configurationProvider: {
                AgentConfiguration(maxSteps: 8, postActionDelaySeconds: 0, verifyActions: true)
            },
            decisionProviderBuilder: { visualProvider },
            actionVerifierBuilder: { verifier },
            fastOSDeciderBuilder: { fastDecider },
            textPayloadExtractorBuilder: { extractor },
            snapshotProvider: { snapshot }
        )

        orchestrator.run(goal: "Close Cursor, open Music, and play chill Hindi music", localRouting: false)

        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && orchestrator.phase.isActive {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        // Executed: Quit Cursor (Fast) -> Open Music (Fast) -> Click & Type (Visual)
        XCTAssertEqual(executor.executed, [
            .shortcut(.quitApp(name: "Cursor")),
            .openApp(name: "Music"),
            .clickAndType(x: 320, y: 140, text: "chill Hindi music", pressReturn: true)
        ])

        // Visual provider received the parallel-extracted text payload ("chill Hindi music") and reused verification frame!
        XCTAssertEqual(visualProvider.receivedRequests.count, 2)
        XCTAssertEqual(visualProvider.receivedRequests.first?.extractedPayload?.textToType, "chill Hindi music")
        XCTAssertEqual(capture.captureCount, 2, "Step 4 must reuse post-action verification frame instead of re-capturing")

        // Intermediate visual click used instant native verification (useModelVerification == false -> 0 extra LLM verifier calls)!
        XCTAssertEqual(verifier.modelVerificationFlags, [false])

        guard case .completed = orchestrator.phase else {
            return XCTFail("Expected completed phase, got \(orchestrator.phase)")
        }
    }

    func testFocusedAppleMusicSearchBarVerifiesZeroDiffClickAndUpgradesToTypeOrClickAndType() async {
        let sameBytes = Data([0xFF, 0xD8, 0xFF, 0x01])
        let searchField = UIElementTarget(
            index: 1,
            role: "AXSearchField",
            label: "Apple Music",
            normalizedCenter: NormalizedPoint(x: 358, y: 156),
            normalizedRect: CGRect(x: 240, y: 135, width: 240, height: 42),
            isTextInput: true
        )
        let screen = ScreenContext(
            imageData: sameBytes,
            cleanImageData: sameBytes,
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1280,
            imageHeight: 720,
            frontmostAppName: "Music",
            frontmostAppBundleID: "com.apple.Music",
            visibleWindows: ["Music: Music"],
            uiElements: [searchField],
            focusedTextInputLabel: "Apple Music"
        )

        // 1. Clicking an already-focused search bar produces 0.0% pixel diff, yet MUST verify via AX focus!
        let verifier = OpenRouterActionVerifier(apiKey: "", modelName: "test")
        let result = await verifier.verify(
            action: .click(x: 358, y: 156),
            goal: "Play some Doja Cat music",
            stepInstruction: nil,
            before: screen,
            after: screen,
            useModelVerification: false
        )
        XCTAssertTrue(result.verified, "Clicking an already-focused text input must not falsely fail on 0% pixel diff")
        XCTAssertTrue(result.summary.contains("Apple Music"))

        // 2. CandidateActionPlanner must offer type_goal_text with "ALREADY focused" and NOT bare click_ui_1 on the search field!
        let req = DecisionRequest(
            goal: "Play some Doja Cat music",
            stepNumber: 2,
            maxSteps: 8,
            screen: screen,
            history: [],
            extractedPayload: ExtractedTextPayload(textToType: "Doja Cat")
        )
        let candidates = CandidateActionPlanner.buildCandidates(for: req, supportsBoxQuestion: true, installedAppNames: ["Music"])
        let typeOption = candidates.first { $0.key == "type_goal_text" }
        XCTAssertNotNil(typeOption)
        XCTAssertTrue(typeOption?.description.contains("ALREADY focused") == true)
        XCTAssertEqual(typeOption?.action, .typeText(text: "Doja Cat\n"))
        XCTAssertTrue(candidates.contains { $0.key == "click_and_type_ui_1" })
        XCTAssertFalse(candidates.contains { $0.key == "click_ui_1" }, "Bare click on text input should be upgraded to click_and_type")
    }

    func testAmbientFillerFilterAndAnimatedCursorCues() {
        // Ambient filler filter ignores conversational chatter while allowing direct 1-word commands & real goals
        XCTAssertTrue(VoiceRecognitionService.isAmbientFillerUtterance("okay"))
        XCTAssertTrue(VoiceRecognitionService.isAmbientFillerUtterance("thank you"))
        XCTAssertTrue(VoiceRecognitionService.isAmbientFillerUtterance("yeah"))
        XCTAssertTrue(VoiceRecognitionService.isAmbientFillerUtterance("hmm"))
        XCTAssertFalse(VoiceRecognitionService.isAmbientFillerUtterance("pause"))
        XCTAssertFalse(VoiceRecognitionService.isAmbientFillerUtterance("resume"))
        XCTAssertFalse(VoiceRecognitionService.isAmbientFillerUtterance("Open Music"))

        // Cursor cues map normalized coordinates cleanly for click, clickAndType, drag, and scroll
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let clickCue = MacAction.click(x: 500, y: 500).cursorCue(in: bounds)
        XCTAssertEqual(clickCue?.targetPoint, CGPoint(x: 720, y: 450))
        XCTAssertEqual(clickCue?.style, .click)
        XCTAssertEqual(clickCue?.label, "Click")

        let typeCue = MacAction.clickAndType(x: 250, y: 200, text: "Doja Cat\n", pressReturn: true).cursorCue(in: bounds)
        XCTAssertEqual(typeCue?.targetPoint, CGPoint(x: 360, y: 180))
        XCTAssertEqual(typeCue?.style, .clickAndType)
        XCTAssertEqual(typeCue?.label, "Type \"Doja Cat\"")

        let dragCue = MacAction.drag(fromX: 100, fromY: 100, toX: 500, toY: 500).cursorCue(in: bounds)
        XCTAssertEqual(dragCue?.style, .drag)
        XCTAssertEqual(dragCue?.targetPoint, CGPoint(x: 144, y: 90))
        XCTAssertEqual(dragCue?.secondaryPoint, CGPoint(x: 720, y: 450))
    }

    func testBackgroundTabDetectionAndAntiStutterRepeatedClickPruning() {
        let searchTab = BrowserTabInfo(
            browserName: "Firefox",
            browserBundleID: "org.mozilla.firefox",
            windowIndex: 1,
            tabIndex: 1,
            title: "DJ set - YouTube",
            isActive: true
        )
        let newBgTab = BrowserTabInfo(
            browserName: "Firefox",
            browserBundleID: "org.mozilla.firefox",
            windowIndex: 1,
            tabIndex: 2,
            title: "Evening Rooftop House DJ Set - YouTube",
            isActive: false
        )
        let beforeSnap = MacSystemSnapshot(
            hardwareModel: "Mac16,1",
            architecture: "arm64",
            macOSVersion: "macOS 15",
            frontmostAppName: "Firefox",
            frontmostAppBundleID: "org.mozilla.firefox",
            browserTabs: [searchTab]
        )
        let afterSnap = MacSystemSnapshot(
            hardwareModel: "Mac16,1",
            architecture: "arm64",
            macOSVersion: "macOS 15",
            frontmostAppName: "Firefox",
            frontmostAppBundleID: "org.mozilla.firefox",
            browserTabs: [searchTab, newBgTab]
        )
        let elAt633 = UIElementTarget(
            index: 1,
            role: "AXLink",
            label: "Evening Rooftop House DJ Set",
            normalizedCenter: NormalizedPoint(x: 633, y: 618),
            normalizedRect: CGRect(x: 500, y: 580, width: 260, height: 80),
            isTextInput: false
        )
        let beforeScreen = ScreenContext(
            imageData: Data([0xFF, 0xD8, 0xFF, 0x01]),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1280,
            imageHeight: 720,
            frontmostAppName: "Firefox",
            frontmostAppBundleID: "org.mozilla.firefox",
            visibleWindows: ["Firefox: DJ set - YouTube"],
            uiElements: [elAt633],
            systemSnapshot: beforeSnap
        )
        let afterScreen = ScreenContext(
            imageData: Data([0xFF, 0xD8, 0xFF, 0x02]),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1280,
            imageHeight: 720,
            frontmostAppName: "Firefox",
            frontmostAppBundleID: "org.mozilla.firefox",
            visibleWindows: ["Firefox: DJ set - YouTube"],
            uiElements: [elAt633],
            systemSnapshot: afterSnap
        )

        // 1. Background tab opened by a click must be detected cleanly!
        let detected = BrowserTabAndMediaCollector.detectNewlyOpenedBackgroundTab(before: beforeScreen, after: afterScreen)
        XCTAssertEqual(detected?.title, "Evening Rooftop House DJ Set - YouTube")
        XCTAssertEqual(detected?.tabIndex, 2)

        // 2. Two consecutive clicks near (633, 616) must prune click_ui_1 at (633, 618) on the next step!
        let history = [
            AgentStepRecord(stepNumber: 7, thought: "Click video", action: .click(x: 633, y: 614), status: .succeeded, result: ActionExecutionResult(succeeded: true, message: "Clicked")),
            AgentStepRecord(stepNumber: 8, thought: "Click video again", action: .click(x: 633, y: 618), status: .succeeded, result: ActionExecutionResult(succeeded: true, message: "Clicked"))
        ]
        let req = DecisionRequest(goal: "Play a good DJ set", stepNumber: 9, maxSteps: 12, screen: afterScreen, history: history)
        let candidates = CandidateActionPlanner.buildCandidates(for: req, supportsBoxQuestion: false, installedAppNames: ["Firefox"])
        XCTAssertFalse(candidates.contains { $0.key == "click_ui_1" }, "Repeated stuck click near (633, 618) must be pruned")
    }

    func testQuestionDetectionAndInformationalCompletionPreservesFullAnswer() {
        XCTAssertTrue(DoneSignalBuilder.goalExpectsSpokenResponse("Just read my emails and see if there is anything important"))
        XCTAssertTrue(DoneSignalBuilder.goalExpectsSpokenResponse("Hey open Mail and see if anything urgent arrived"))
        XCTAssertTrue(DoneSignalBuilder.goalExpectsSpokenResponse("Check my Slack and let me know if there are any new messages"))
        XCTAssertFalse(DoneSignalBuilder.goalExpectsSpokenResponse("Open Mail"))
        XCTAssertFalse(DoneSignalBuilder.goalExpectsSpokenResponse("Open WhatsApp"))

        let verbose = "You have one important email from Alex about tomorrow's 10 AM product demo. There is also an AWS billing alert due Friday."
        // buildCompletion must preserve the full informational answer without truncating it
        let completion = DoneSignalBuilder.buildCompletion(
            goal: "Just read my emails and see if there is anything important",
            steps: [],
            informationalAnswer: verbose,
            expectsSpokenResponse: true
        )
        XCTAssertTrue(completion.isInformational)
        XCTAssertEqual(completion.displaySummary, verbose)
        XCTAssertEqual(completion.spokenText, verbose)
        XCTAssertFalse(completion.displaySummary.hasSuffix("…"))
    }

    private struct StubScreenSummarizer: CompletionSummarizing {
        let answer: String
        func answerFromScreen(goal: String, screen: ScreenContext?, systemSnapshot: MacSystemSnapshot?, steps: [AgentStepRecord]) async -> String? {
            answer
        }
    }

    func testScreenQuestionOffersAnswerFromScreenWithoutTypingIntoYouTubeSearchBar() async throws {
        let ytSearch = UIElementTarget(
            index: 1,
            role: "AXSearchField",
            label: "Search",
            normalizedCenter: NormalizedPoint(x: 480, y: 103),
            normalizedRect: CGRect(x: 340, y: 88, width: 280, height: 32),
            isTextInput: true
        )
        let screen = ScreenContext(
            imageData: Data([0xFF, 0xD8, 0xFF, 0x01]),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1280,
            imageHeight: 720,
            frontmostAppName: "Firefox",
            frontmostAppBundleID: "org.mozilla.firefox",
            visibleWindows: ["Firefox: Melodic House & Afro House DJ Set - YouTube"],
            uiElements: [ytSearch],
            systemSnapshot: sampleSnapshot()
        )

        // 1. Visual candidates for "Hey what is this genre about" must prioritize answer_from_screen
        //    and NEVER generate click_and_type_ui_1 or type_goal_text!
        let req = DecisionRequest(
            goal: "Hey what is this genre about",
            stepNumber: 1,
            maxSteps: 8,
            screen: screen,
            history: [],
            extractedPayload: ExtractedTextPayload(textToType: "what is this genre about")
        )
        let candidates = CandidateActionPlanner.buildCandidates(for: req, supportsBoxQuestion: false, installedAppNames: ["Firefox"])
        XCTAssertEqual(candidates.first?.key, "answer_from_screen")
        XCTAssertFalse(candidates.contains { $0.key == "click_and_type_ui_1" })
        XCTAssertFalse(candidates.contains { $0.key == "type_goal_text" })

        // 2. Fast OS Lane picking `.answerFromScreen` answers directly with ZERO clicks/searches!
        let executor = RecordingExecutor()
        let capture = CountingScreenCapture()
        let fastDecider = ScriptedFastOSDecider(decisions: [
            FastOSDecision(actionKind: .answerFromScreen, confidence: 0.94, modelName: "test/fast")
        ])
        let summarizer = StubScreenSummarizer(answer: "This is Melodic Afro House — warm percussive grooves with hypnotic synths.")
        var spoken: [String] = []

        let orchestrator = AgentOrchestrator(
            screenCapture: capture,
            actionExecutor: executor,
            configurationProvider: { AgentConfiguration(maxSteps: 5, postActionDelaySeconds: 0, verifyActions: false) },
            decisionProviderBuilder: { ScriptedVisualProvider(decisions: []) },
            completionSummarizerBuilder: { summarizer },
            fastOSDeciderBuilder: { fastDecider },
            snapshotProvider: { self.sampleSnapshot() },
            onSpeak: { spoken.append($0) }
        )

        orchestrator.run(goal: "Hey what is this genre about", localRouting: true)
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && orchestrator.phase.isActive {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertTrue(executor.executed.isEmpty, "Pure screen question must not click or type into YouTube")
        XCTAssertEqual(orchestrator.lastCompletionResult?.isInformational, true)
        XCTAssertEqual(orchestrator.lastCompletionResult?.displaySummary, "This is Melodic Afro House — warm percussive grooves with hypnotic synths.")
        XCTAssertEqual(spoken, ["This is Melodic Afro House — warm percussive grooves with hypnotic synths."])
    }

    func testURLSessionHTTPClientTreatsTimedOutAsTransientAndRetries() {
        XCTAssertTrue(URLSessionHTTPClient.isTransientNetworkError(URLError(.timedOut)))
        XCTAssertTrue(URLSessionHTTPClient.isTransientNetworkError(URLError(.networkConnectionLost)))
        XCTAssertFalse(URLSessionHTTPClient.isTransientNetworkError(URLError(.cancelled)))
        XCTAssertFalse(URLSessionHTTPClient.isTransientNetworkError(URLError(.badURL)))
    }

    func testExtractMonoPCMBufferDownmixesNineChannelVPIOBufferToCleanMono() throws {
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 9))
        let multiFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout)
        let multiBuffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: multiFormat, frameCapacity: 64))
        multiBuffer.frameLength = 64
        let chData = try XCTUnwrap(multiBuffer.floatChannelData)
        for i in 0..<64 {
            chData[0][i] = Float(i) * 0.01
            for ch in 1..<9 {
                chData[ch][i] = -0.5
            }
        }

        let mono = try XCTUnwrap(VoiceRecognitionService.extractMonoPCMBuffer(from: multiBuffer))
        XCTAssertEqual(mono.format.channelCount, 1)
        XCTAssertEqual(mono.format.sampleRate, 48_000)
        XCTAssertEqual(mono.frameLength, 64)
        let monoSamples = try XCTUnwrap(mono.floatChannelData?[0])
        XCTAssertEqual(monoSamples[0], 0.0, accuracy: 0.0001)
        XCTAssertEqual(monoSamples[25], 0.25, accuracy: 0.0001)
        XCTAssertEqual(monoSamples[63], 0.63, accuracy: 0.0001)
    }

    func testAudioVoiceActivityGateSuppressesResidualBleedAndFlushesPreRollOnVoice() throws {
        let monoFormat = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 10_000, channels: 1))
        func makeBuf(_ marker: Float, frames: AVAudioFrameCount = 1_000) throws -> AVAudioPCMBuffer {
            let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: frames))
            b.frameLength = frames
            b.floatChannelData?[0][0] = marker
            return b
        }

        let gate = AudioVoiceActivityGate(openThresholdRMS: 0.0025, hangoverSeconds: 0.25, preRollCapacity: 2)

        // Quiet residual speaker bleed below threshold is suppressed and buffered into pre-roll
        XCTAssertTrue(gate.process(buffer: try makeBuf(1), rms: 0.0004).isEmpty)
        XCTAssertTrue(gate.process(buffer: try makeBuf(2), rms: 0.0012).isEmpty)
        XCTAssertTrue(gate.process(buffer: try makeBuf(3), rms: 0.0018).isEmpty)

        // Voice onset flushes the 2 most recent pre-roll buffers (2, 3) plus the onset buffer (4)
        let onset = gate.process(buffer: try makeBuf(4), rms: 0.025)
        XCTAssertEqual(onset.map { $0.floatChannelData?[0][0] ?? -1 }, [2, 3, 4])

        // Brief silence stays open during hangover (0.1s + 0.1s + 0.1s >= 0.25s closes on 3rd quiet frame)
        XCTAssertEqual(gate.process(buffer: try makeBuf(5), rms: 0.0003).count, 1)
        XCTAssertEqual(gate.process(buffer: try makeBuf(6), rms: 0.0003).count, 1)
        XCTAssertEqual(gate.process(buffer: try makeBuf(7), rms: 0.0003).count, 1)

        // After hangover expires, quiet frames are gated again
        XCTAssertTrue(gate.process(buffer: try makeBuf(8), rms: 0.0003).isEmpty)

        // Reset clears pre-roll so TTS echo can never flush into speech recognition
        gate.reset()
        let afterReset = gate.process(buffer: try makeBuf(9), rms: 0.03)
        XCTAssertEqual(afterReset.map { $0.floatChannelData?[0][0] ?? -1 }, [9])
    }

    private final class TwoStageCalendarSummarizer: CompletionSummarizing, @unchecked Sendable {
        var calls = 0

        func answerFromScreen(
            goal: String,
            screen: ScreenContext?,
            systemSnapshot: MacSystemSnapshot?,
            steps: [AgentStepRecord]
        ) async -> String? {
            calls += 1
            if calls == 1 {
                return "NEEDS_NAVIGATION: Click date 20 (Sunday, December 20, 2026) in Calendar"
            }
            return "On Sunday, December 20, you have Brunch with Sam at 11 AM."
        }
    }

    private final class ClickSundayDecisionProvider: DecisionModelProvider, @unchecked Sendable {
        let kind: ModelProviderKind = .openRouter
        let modelName = "test/jev-calendar"
        private(set) var receivedRequests: [DecisionRequest] = []
        private var calls = 0

        func decideNextAction(request: DecisionRequest) async throws -> AgentDecision {
            receivedRequests.append(request)
            calls += 1
            if calls == 1 {
                return AgentDecision(
                    thought: "Click Sunday Dec 20",
                    status: .continue,
                    action: .click(x: 780, y: 260),
                    confidence: 0.92
                )
            }
            return AgentDecision(
                thought: "Sunday Dec 20 is now open",
                status: .done,
                action: .done(summary: "Opened Sunday December 20"),
                confidence: 0.95
            )
        }
    }

    func testCalendarQuestionContinuesNavigatingToSundayInsteadOfStoppingOnToday() async throws {
        // 1. Verify date context is present in snapshots and parseNavigationNeed catches both explicit & prose forms
        let snap = MacSystemSnapshot(
            hardwareModel: "MacBook Pro",
            architecture: "arm64",
            macOSVersion: "macOS 15",
            currentDateDescription: "Tuesday, December 15, 2026 at 11:04 PM",
            frontmostAppName: "Calendar"
        )
        XCTAssertTrue(snap.plannerContextBlock.contains("CURRENT DATE & TIME: Tuesday, December 15, 2026"))
        XCTAssertTrue(snap.decisionModelContextBlock.contains("DATE: Tuesday, December 15, 2026"))
        XCTAssertEqual(
            DoneSignalBuilder.parseNavigationNeed(from: "NEEDS_NAVIGATION: Click date 20 in Calendar"),
            "Click date 20 in Calendar"
        )
        XCTAssertNotNil(
            DoneSignalBuilder.parseNavigationNeed(
                from: "Sunday is December 20, 2026. The current calendar view doesn’t show that day’s events."
            )
        )
        XCTAssertNil(
            DoneSignalBuilder.parseNavigationNeed(from: "You have no events scheduled for Sunday, December 20.")
        )

        // 2. End-to-end: FastOS opens Calendar -> Summarizer sees Dec 15 & returns NEEDS_NAVIGATION ->
        //    Orchestrator sets visualFocusHint, clicks Sunday Dec 20 via Decision Model, and answers with Sunday's events!
        let fastDecider = ScriptedFastOSDecider(decisions: [
            FastOSDecision(
                actionKind: .openApp,
                confidence: 0.95,
                moreStepsRemainingProbability: 0.1,
                targetApp: "Calendar",
                modelName: "test/fast-os"
            )
        ])
        let visualProvider = ClickSundayDecisionProvider()
        let summarizer = TwoStageCalendarSummarizer()
        let executor = RecordingExecutor()
        var spoken: [String] = []

        let orchestrator = AgentOrchestrator(
            screenCapture: CountingScreenCapture(),
            actionExecutor: executor,
            configurationProvider: {
                AgentConfiguration(
                    maxSteps: 6,
                    confirmEveryAction: false,
                    confirmDestructiveActions: false,
                    speakResponses: true,
                    postActionDelaySeconds: 0.01,
                    verifyActions: false
                )
            },
            decisionProviderBuilder: { visualProvider },
            completionSummarizerBuilder: { summarizer },
            fastOSDeciderBuilder: { fastDecider },
            snapshotProvider: { snap },
            onSpeak: { spoken.append($0) }
        )

        orchestrator.run(goal: "Find what's on my calendar for Sunday", localRouting: false)
        for _ in 0..<120 {
            if !orchestrator.phase.isActive { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertEqual(summarizer.calls, 2, "Summarizer must re-read screen after navigating to Sunday")
        XCTAssertEqual(
            visualProvider.receivedRequests.first?.visualFocusHint,
            "Click date 20 (Sunday, December 20, 2026) in Calendar"
        )
        XCTAssertTrue(executor.executed.contains(.click(x: 780, y: 260)), "Must click Sunday Dec 20 before answering")
        XCTAssertEqual(
            orchestrator.lastCompletionResult?.displaySummary,
            "On Sunday, December 20, you have Brunch with Sam at 11 AM."
        )
        XCTAssertEqual(spoken, ["On Sunday, December 20, you have Brunch with Sam at 11 AM."])
    }
}
