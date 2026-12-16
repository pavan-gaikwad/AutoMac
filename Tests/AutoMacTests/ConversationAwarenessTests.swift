import CoreGraphics
import Foundation
import XCTest
@testable import AutoMacCore

@MainActor
final class ConversationAwarenessTests: XCTestCase {
    private final class CapturingHTTPClient: HTTPClientProtocol, @unchecked Sendable {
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

    private final class StubScreenCapture: ScreenCapturing, @unchecked Sendable {
        let appName: String
        let windowTitle: String

        init(appName: String = "Firefox", windowTitle: String = "Keinemusik Live Afro House Set - YouTube") {
            self.appName = appName
            self.windowTitle = windowTitle
        }

        func captureActiveScreen(goal: String?) async throws -> ScreenContext {
            let snap = MacSystemSnapshot(
                hardwareModel: "Mac",
                architecture: "arm64",
                macOSVersion: "15.0",
                frontmostAppName: appName,
                activeWindowTitle: windowTitle,
                openApps: [OpenAppState(name: appName, isFrontmost: true)]
            )
            return ScreenContext(
                imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
                cleanImageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
                displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                imageWidth: 1280,
                imageHeight: 720,
                frontmostAppName: appName,
                frontmostAppBundleID: "org.mozilla.firefox",
                visibleWindows: ["\(appName): \(windowTitle)"],
                systemSnapshot: snap
            )
        }
    }

    private final class SpySummarizer: CompletionSummarizing, @unchecked Sendable {
        let answer: String
        private(set) var receivedHistories: [[ConversationTurn]] = []

        init(answer: String) {
            self.answer = answer
        }

        func answerFromScreen(
            goal: String,
            screen: ScreenContext?,
            systemSnapshot: MacSystemSnapshot?,
            steps: [AgentStepRecord]
        ) async -> String? {
            answer
        }

        func answerFromScreen(
            goal: String,
            screen: ScreenContext?,
            systemSnapshot: MacSystemSnapshot?,
            steps: [AgentStepRecord],
            conversationHistory: [ConversationTurn]
        ) async -> String? {
            receivedHistories.append(conversationHistory)
            return answer
        }
    }

    private final class SpyTextExtractor: TextPayloadExtracting, @unchecked Sendable {
        let payload: ExtractedTextPayload
        private(set) var receivedHistories: [[ConversationTurn]] = []
        private(set) var receivedTranscripts: [String] = []

        init(payload: ExtractedTextPayload) {
            self.payload = payload
        }

        func extract(transcript: String, activeAppName: String?, activeWindowTitle: String?) async -> ExtractedTextPayload {
            payload
        }

        func extract(
            transcript: String,
            activeAppName: String?,
            activeWindowTitle: String?,
            conversationHistory: [ConversationTurn]
        ) async -> ExtractedTextPayload {
            receivedTranscripts.append(transcript)
            receivedHistories.append(conversationHistory)
            return payload
        }
    }

    private final class SpyFastOSDecider: FastOSDeciding, @unchecked Sendable {
        let modelName = "test/fast-os"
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
            return FastOSDecision(actionKind: .done, confidence: 0.9, modelName: modelName)
        }
    }

    private final class RecordingExecutor: ActionExecuting, @unchecked Sendable {
        private(set) var executed: [MacAction] = []

        func execute(_ action: MacAction, displayBounds: CGRect) async -> ActionExecutionResult {
            executed.append(action)
            return ActionExecutionResult(succeeded: true, message: "Executed \(action.humanReadableSummary)")
        }
    }

    private final class StubVisualProvider: DecisionModelProvider, @unchecked Sendable {
        let kind: ModelProviderKind = .openRouter
        let modelName = "test/visual"

        func decideNextAction(request: DecisionRequest) async throws -> AgentDecision {
            AgentDecision(thought: "Done", status: .done, action: .done(summary: "Done"))
        }
    }

    // MARK: - ConversationMemory Helpers

    func testRecentTurnsRespectsMaxAgeAndMaxCount() {
        let now = Date()
        let stale = ConversationTurn(
            timestamp: now.addingTimeInterval(-3600),
            userMessage: "Old question",
            assistantResponse: "Old answer"
        )
        let recent1 = ConversationTurn(
            timestamp: now.addingTimeInterval(-300),
            userMessage: "What genre is this?",
            assistantResponse: "Afro House."
        )
        let recent2 = ConversationTurn(
            timestamp: now.addingTimeInterval(-60),
            userMessage: "Who are big artists in it?",
            assistantResponse: "Black Coffee and Keinemusik."
        )

        let filtered = ConversationMemory.recentTurns(from: [stale, recent1, recent2], now: now, maxAge: 1200, maxTurns: 6)
        XCTAssertEqual(filtered.count, 2)
        XCTAssertEqual(filtered.first?.userMessage, "What genre is this?")
        XCTAssertEqual(filtered.last?.userMessage, "Who are big artists in it?")
    }

    func testNeedsContextualResolutionDetectsFollowUpsAndIgnoresStandalone() {
        let turn = ConversationTurn(
            userMessage: "What is this DJ set about?",
            assistantResponse: "It's an Afro House set by Keinemusik.",
            isInformational: true,
            activeAppName: "Firefox",
            activeWindowTitle: "Keinemusik Live - YouTube"
        )

        XCTAssertTrue(ConversationMemory.needsContextualResolution("Okay can you find another set similar to this and late", history: [turn]))
        XCTAssertTrue(ConversationMemory.needsContextualResolution("Play one more by them", history: [turn]))
        XCTAssertTrue(ConversationMemory.needsContextualResolution("Tell me more about it", history: [turn]))
        XCTAssertFalse(ConversationMemory.needsContextualResolution("Open Safari", history: [turn]))
        XCTAssertFalse(ConversationMemory.needsContextualResolution("Okay open Safari", history: [turn]))
        XCTAssertFalse(ConversationMemory.needsContextualResolution("Click this button", history: [turn]))
        XCTAssertFalse(ConversationMemory.needsContextualResolution("Search YouTube for MKBHD", history: []))
    }

    func testIsResetCommandMatchesNaturalPhrases() {
        XCTAssertTrue(ConversationMemory.isResetCommand("Start a new conversation"))
        XCTAssertTrue(ConversationMemory.isResetCommand("clear chat."))
        XCTAssertTrue(ConversationMemory.isResetCommand("Reset conversation!"))
        XCTAssertFalse(ConversationMemory.isResetCommand("Open WhatsApp"))
    }

    // MARK: - Vague Query Protection

    func testCandidateActionPlannerRejectsVagueAnaphoricTextToType() {
        XCTAssertTrue(CandidateActionPlanner.isVagueAnaphoricQuery("another"))
        XCTAssertTrue(CandidateActionPlanner.isVagueAnaphoricQuery("another set similar to this"))
        XCTAssertTrue(CandidateActionPlanner.isVagueAnaphoricQuery("something like that"))
        XCTAssertFalse(CandidateActionPlanner.isVagueAnaphoricQuery("Afro House DJ set"))

        // Regression test for "#1 Type 'another '" on "Okay can you find another set similar to this and late"
        XCTAssertNil(CandidateActionPlanner.extractTextToType(from: "Okay can you find another set similar to this and late"))
        XCTAssertNil(CandidateActionPlanner.extractTextToType(from: "find another"))
        XCTAssertEqual(CandidateActionPlanner.extractTextToType(from: "find Afro House DJ set"), "Afro House DJ set")

        // Regression test for trailing conversational filler ("play jazz for me on Apple Music" -> "jazz")
        XCTAssertEqual(CandidateActionPlanner.extractTextToType(from: "play jazz for me on Apple Music"), "jazz")
        XCTAssertEqual(CandidateActionPlanner.extractTextToType(from: "Play some chill jazz for me please on Apple Music"), "chill jazz")
        XCTAssertEqual(CandidateActionPlanner.extractTextToType(from: "Search for standing desk for me right now on Amazon"), "standing desk")
    }

    // MARK: - Wire Payloads Include Conversation History

    func testTextPayloadExtractorSendsConversationHistoryAndParsesResolvedGoal() async {
        let responseJSON = """
        {
          "choices": [
            {
              "message": {
                "content": "{\\"text_to_type\\": \\"Afro House melodic DJ set\\", \\"site\\": \\"youtube\\", \\"url\\": null, \\"app_query\\": null, \\"resolved_goal\\": \\"Search YouTube for Afro House melodic DJ set and play it\\"}"
              }
            }
          ]
        }
        """
        let client = CapturingHTTPClient(responseJSON: responseJSON)
        let extractor = OpenRouterTextPayloadExtractor(apiKey: "test-key", httpClient: client)
        let prior = [
            ConversationTurn(
                userMessage: "What is this DJ set about?",
                assistantResponse: "It's an Afro House melodic DJ set by Keinemusik.",
                isInformational: true,
                activeAppName: "Firefox",
                activeWindowTitle: "Keinemusik Live - YouTube"
            )
        ]

        let payload = await extractor.extract(
            transcript: "Okay can you find another set similar to this and late",
            activeAppName: "Firefox",
            activeWindowTitle: "Keinemusik Live - YouTube",
            conversationHistory: prior
        )

        XCTAssertEqual(payload.textToType, "Afro House melodic DJ set")
        XCTAssertEqual(payload.site, "youtube")
        XCTAssertEqual(payload.resolvedGoal, "Search YouTube for Afro House melodic DJ set and play it")

        let bodyText = client.lastRequest?.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        XCTAssertTrue(bodyText.contains("RECENT CONVERSATION"))
        XCTAssertTrue(bodyText.contains("Afro House melodic DJ set by Keinemusik"))
    }

    func testCompletionSummarizerSendsMultiTurnMessages() async {
        let responseJSON = """
        {
          "choices": [
            {
              "message": {
                "content": "Black Coffee, Keinemusik, and Caiiro are leading names in Afro House."
              }
            }
          ]
        }
        """
        let client = CapturingHTTPClient(responseJSON: responseJSON)
        let summarizer = OpenRouterCompletionSummarizer(apiKey: "test-key", modelName: "google/gemini-2.5-flash", httpClient: client)
        let prior = [
            ConversationTurn(
                userMessage: "What genre is this DJ set?",
                assistantResponse: "It's Afro House with warm percussive grooves.",
                isInformational: true,
                activeAppName: "Firefox",
                activeWindowTitle: "Keinemusik - YouTube"
            )
        ]

        let answer = await summarizer.answerFromScreen(
            goal: "Who are the biggest DJs in this genre?",
            screen: nil,
            systemSnapshot: nil,
            steps: [],
            conversationHistory: prior
        )

        XCTAssertEqual(answer, "Black Coffee, Keinemusik, and Caiiro are leading names in Afro House.")
        let bodyData = client.lastRequest?.httpBody ?? Data()
        let json = (try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]) ?? [:]
        let messages = json["messages"] as? [[String: Any]] ?? []
        // system + prior user + prior assistant + current user = 4 messages
        XCTAssertEqual(messages.count, 4)
        XCTAssertEqual(messages[1]["role"] as? String, "user")
        XCTAssertEqual(messages[2]["role"] as? String, "assistant")
        XCTAssertEqual(messages[2]["content"] as? String, "It's Afro House with warm percussive grooves.")
    }

    func testFastOSAndDecisionPromptIncludeConversationHistory() async throws {
        let turn = ConversationTurn(
            userMessage: "What genre is this?",
            assistantResponse: "Deep Organic House.",
            activeAppName: "Firefox",
            activeWindowTitle: "Organic House Mix - YouTube"
        )
        let snap = MacSystemSnapshot(hardwareModel: "Mac", architecture: "arm64", macOSVersion: "15.0", frontmostAppName: "Firefox")

        let fastState = OpenRouterFastOSDecider.buildStateText(for: FastOSRequest(
            transcript: "Play another one like this",
            snapshot: snap,
            conversationHistory: [turn]
        ))
        XCTAssertTrue(fastState.contains("RECENT CONVERSATION"))
        XCTAssertTrue(fastState.contains("Deep Organic House."))

        let screen = ScreenContext(
            imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1280,
            imageHeight: 720,
            systemSnapshot: snap
        )
        let responseJSON = """
        {
          "id": "gen-conv",
          "model": "google/gemini-decision-1",
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.1 },
            "needs_confirmation": { "type": "noul", "noul": 0.01 },
            "next_action": { "type": "choice", "choice": "wait_loading", "confidence": 0.85 }
          }
        }
        """
        let client = CapturingHTTPClient(responseJSON: responseJSON)
        let provider = OpenRouterDecisionProvider(apiKey: "test-key", modelName: "google/gemini-decision-1", httpClient: client)
        _ = try await provider.decideNextAction(request: DecisionRequest(
            goal: "Play another one like this",
            stepNumber: 1,
            maxSteps: 6,
            screen: screen,
            history: [],
            conversationHistory: [turn]
        ))
        let sentBody = client.lastRequest?.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        XCTAssertTrue(sentBody.contains("RECENT CONVERSATION"))
        XCTAssertTrue(sentBody.contains("Deep Organic House."))
    }

    // MARK: - End-to-End Multi-Turn Orchestrator Flow

    func testMultiTurnDJSetFollowUpResolvesAndSearchesYouTube() async {
        let screenCapture = StubScreenCapture()
        let executor = RecordingExecutor()
        let summarizer = SpySummarizer(answer: "It's an Afro House melodic DJ set by Keinemusik.")
        let extractor = SpyTextExtractor(payload: ExtractedTextPayload(
            textToType: "Afro House melodic DJ set",
            site: "youtube",
            resolvedGoal: "Search YouTube for Afro House melodic DJ set"
        ))
        let fastDecider = SpyFastOSDecider(decisions: [
            // Turn 1: user asks what the current DJ set genre is about -> answer directly from screen
            FastOSDecision(
                actionKind: .answerFromScreen,
                confidence: 0.96,
                needsTextPayloadProbability: 0.05,
                moreStepsRemainingProbability: 0.0,
                modelName: "test/fast-os"
            ),
            // Turn 2: user asks to find another set similar to this -> search YouTube directly with resolved query
            FastOSDecision(
                actionKind: .searchWebOrSite,
                confidence: 0.94,
                needsTextPayloadProbability: 0.95,
                moreStepsRemainingProbability: 0.10,
                modelName: "test/fast-os"
            )
        ])
        let snap = MacSystemSnapshot(
            hardwareModel: "Mac",
            architecture: "arm64",
            macOSVersion: "15.0",
            frontmostAppName: "Firefox",
            activeWindowTitle: "Keinemusik Live Afro House Set - YouTube",
            openApps: [OpenAppState(name: "Firefox", isFrontmost: true)]
        )

        let orchestrator = AgentOrchestrator(
            screenCapture: screenCapture,
            actionExecutor: executor,
            configurationProvider: {
                AgentConfiguration(
                    maxSteps: 4,
                    confirmEveryAction: false,
                    confirmDestructiveActions: false,
                    speakResponses: false,
                    postActionDelaySeconds: 0,
                    verifyActions: false
                )
            },
            decisionProviderBuilder: { StubVisualProvider() },
            completionSummarizerBuilder: { summarizer },
            fastOSDeciderBuilder: { fastDecider },
            textPayloadExtractorBuilder: { extractor },
            snapshotProvider: { snap }
        )

        // Turn 1: Ask about the current DJ set on screen
        orchestrator.run(goal: "What is this genre about?")
        for _ in 0..<80 {
            if !orchestrator.phase.isActive { break }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }

        XCTAssertEqual(orchestrator.conversationHistory.count, 1)
        XCTAssertEqual(orchestrator.conversationHistory[0].userMessage, "What is this genre about?")
        XCTAssertEqual(orchestrator.conversationHistory[0].assistantResponse, "It's an Afro House melodic DJ set by Keinemusik.")

        // Turn 2: Follow-up referring to Turn 1 ("another set similar to this")
        orchestrator.run(goal: "Okay can you find another set similar to this and late")
        for _ in 0..<80 {
            if !orchestrator.phase.isActive { break }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }

        // Extractor did NOT fire on Turn 1 ("What is this genre about?") and DID receive Turn 1 history on Turn 2
        XCTAssertEqual(extractor.receivedHistories.count, 1)
        XCTAssertEqual(extractor.receivedHistories.first?.count, 1)
        XCTAssertEqual(fastDecider.receivedRequests.count, 2)
        XCTAssertEqual(fastDecider.receivedRequests[1].transcript, "Search YouTube for Afro House melodic DJ set")
        XCTAssertEqual(fastDecider.receivedRequests[1].conversationHistory.count, 1)
        XCTAssertEqual(executor.executed.first, .shortcut(.siteSearch(site: "youtube", query: "Afro House melodic DJ set")))
        XCTAssertEqual(orchestrator.conversationHistory.count, 2)
        XCTAssertEqual(orchestrator.conversationHistory[1].resolvedGoal, "Search YouTube for Afro House melodic DJ set")

        // Turn 3: Explicit conversation reset command clears memory
        orchestrator.run(goal: "Start a new conversation")
        for _ in 0..<80 {
            if !orchestrator.phase.isActive { break }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        XCTAssertTrue(orchestrator.conversationHistory.isEmpty)
        if case .completed(let summary) = orchestrator.phase {
            XCTAssertEqual(summary, "Started a fresh conversation.")
        } else {
            XCTFail("Expected completed phase after conversation reset, got \(orchestrator.phase)")
        }
    }
}
