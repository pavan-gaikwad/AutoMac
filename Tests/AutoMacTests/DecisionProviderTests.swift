import CoreGraphics
import Foundation
import XCTest
@testable import AutoMacCore

private final class MockHTTPClient: HTTPClientProtocol, @unchecked Sendable {
    var lastRequest: URLRequest?
    var requestCount = 0
    var responseData: Data
    var statusCode: Int

    init(responseJSON: String, statusCode: Int = 200) {
        self.responseData = Data(responseJSON.utf8)
        self.statusCode = statusCode
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requestCount += 1
        lastRequest = request
        let url = request.url ?? URL(string: "https://example.com")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (responseData, response)
    }
}

final class DecisionProviderTests: XCTestCase {
    private func makeSampleRequest() -> DecisionRequest {
        let screen = ScreenContext(
            imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            mimeType: "image/jpeg",
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1440,
            imageHeight: 900,
            frontmostAppName: "Finder",
            frontmostAppBundleID: "com.apple.finder",
            visibleWindows: ["Finder: Desktop"]
        )
        return DecisionRequest(
            goal: "Open Safari",
            stepNumber: 1,
            maxSteps: 10,
            screen: screen,
            history: []
        )
    }

    func testOpenRouterDecisionsProviderExecutesChoiceAndConfidence() async throws {
        let mockBody = #"""
        {
          "id": "gen-dec-123",
          "model": "google/gemini-decision-1",
          "provider": "Google AI Studio",
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.04, "confidence": 0.96 },
            "needs_confirmation": { "type": "noul", "noul": 0.02, "confidence": 0.98 },
            "next_action": {
              "type": "choice",
              "choice": "open_app_safari",
              "probabilities": { "open_app_safari": 0.93, "press_cmd_space": 0.05, "wait_loading": 0.02 },
              "confidence": 0.93
            }
          },
          "usage": { "input_tokens": 412, "output_tokens": 0, "cost": 0.0000412 }
        }
        """#
        let client = MockHTTPClient(responseJSON: mockBody)
        let provider = OpenRouterDecisionProvider(
            apiKey: "sk-or-test-key",
            modelName: "google/gemini-decision-1",
            httpClient: client
        )

        let decision = try await provider.decideNextAction(request: makeSampleRequest())
        XCTAssertEqual(decision.action, .openApp(name: "Safari"))
        XCTAssertEqual(decision.status, .continue)
        XCTAssertEqual(decision.confidence ?? 0, 0.93, accuracy: 0.001)
        XCTAssertEqual(decision.costUSD ?? 0, 0.0000412, accuracy: 0.0000001)
        XCTAssertEqual(client.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer sk-or-test-key")
        XCTAssertEqual(client.lastRequest?.value(forHTTPHeaderField: "X-Title"), "AutoMac")
        XCTAssertTrue(client.lastRequest?.url?.absoluteString.contains("openrouter.ai/api/v1/decisions") ?? false)

        // Ensure `box` questions are NOT sent to non-Jev models and slashes are not escaped
        let sentBody = String(data: client.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertFalse(sentBody.contains("\"box_primary_target\""))
        XCTAssertTrue(sentBody.contains("\"google/gemini-decision-1\""))
        XCTAssertTrue(sentBody.contains("data:image/jpeg;base64,"))
    }

    func testOpenRouterJevProviderSupportsMultiBoxClickingAndClickAndType() async throws {
        let mockBody = #"""
        {
          "id": "gen-dec-456",
          "model": "typesafe/jev-1.14",
          "provider": "TypeSafe",
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.05, "confidence": 0.95 },
            "needs_confirmation": { "type": "noul", "noul": 0.01, "confidence": 0.99 },
            "next_action": {
              "type": "choice",
              "choice": "click_box_primary",
              "probabilities": { "click_box_primary": 0.89, "wait_loading": 0.11 },
              "confidence": 0.89
            },
            "box_primary_target": {
              "type": "box",
              "box": { "top": 0.2, "bottom": 0.4, "left": 0.5, "right": 0.7 },
              "confidence": 0.92
            }
          },
          "usage": { "input_tokens": 500, "output_tokens": 0, "cost": 0.000021 }
        }
        """#
        let client = MockHTTPClient(responseJSON: mockBody)
        let provider = OpenRouterDecisionProvider(
            apiKey: "sk-or-test-key",
            modelName: "~typesafe/jev-latest",
            httpClient: client
        )

        let decision = try await provider.decideNextAction(request: makeSampleRequest())
        XCTAssertEqual(decision.action, .click(x: 600, y: 300, button: .left, clickCount: 1))
        XCTAssertNotNil(decision.predictedBox)
        XCTAssertEqual(client.requestCount, 1, "Normal 0.2x0.2 box must skip 2nd-pass crop zoom HTTP round-trip")
        let sentBody = String(data: client.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(sentBody.contains("\"box_primary_target\""))
        XCTAssertTrue(sentBody.contains("\"box_dismiss\""))
        XCTAssertTrue(sentBody.contains("\"type\":\"box\""))
    }

    func testOpenRouterDecisionsFailsClosedOnRefusalAndFlagsConfirmation() async throws {
        let refusalBody = #"""
        {
          "id": "gen-dec-refuse",
          "model": "cloudflare/clef-2",
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.1 },
            "needs_confirmation": { "type": "noul", "noul": 0.9 },
            "next_action": { "type": "refusal" }
          }
        }
        """#
        let client = MockHTTPClient(responseJSON: refusalBody)
        let provider = OpenRouterDecisionProvider(apiKey: "sk-or-key", modelName: "cloudflare/clef-2", httpClient: client)
        let decision = try await provider.decideNextAction(request: makeSampleRequest())
        XCTAssertEqual(decision.status, .error)
    }

    func testCandidateActionPlannerPrunesCompletedActionsAndBuildsClickAndType() {
        let screen = ScreenContext(
            imageData: Data([0xFF, 0xD8]),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1024,
            imageHeight: 640,
            frontmostAppName: "Safari",
            uiElements: [
                UIElementTarget(
                    index: 1,
                    role: "AXSearchField",
                    label: "Search",
                    normalizedCenter: NormalizedPoint(x: 500, y: 120),
                    source: .accessibilityWeb,
                    isTextInput: true
                )
            ]
        )
        let priorURLStep = AgentStepRecord(
            stepNumber: 1,
            thought: "Opened github",
            action: .openURL(url: "https://github.com"),
            status: .succeeded,
            result: ActionExecutionResult(succeeded: true, message: "Opened")
        )
        let request = DecisionRequest(
            goal: "Open github.com in Safari and search for swift",
            stepNumber: 2,
            maxSteps: 10,
            screen: screen,
            history: [priorURLStep]
        )
        let candidates = CandidateActionPlanner.buildCandidates(
            for: request,
            supportsBoxQuestion: true,
            installedAppNames: ["Safari"]
        )
        let keys = Set(candidates.map(\.key))
        // Already opened URL and Safari is already frontmost -> both pruned!
        XCTAssertFalse(keys.contains("open_url"))
        XCTAssertFalse(keys.contains("open_app_safari"))
        // Atomic click+type offered for both Accessibility search input and Jev box_search_input!
        XCTAssertTrue(keys.contains("click_and_type_ui_1"))
        XCTAssertTrue(keys.contains("click_box_search_and_type"))
        XCTAssertTrue(keys.contains("click_box_primary"))
        XCTAssertFalse(keys.contains("click_ui_1"))
        XCTAssertTrue(keys.contains("goal_done"))
        XCTAssertLessThanOrEqual(candidates.count, 16)
    }

    func testScreenCaptureMergesAndRanksOCRAndAXByGoalRelevance() {
        let axToolbar = AccessibilityInspector.RawAXElement(
            role: "AXButton",
            label: "Back",
            normalizedCenter: NormalizedPoint(x: 40, y: 60),
            normalizedRect: CGRect(x: 30, y: 50, width: 20, height: 20),
            inWebContent: false,
            isTextInput: false
        )
        let ocrTrending = VisionOCRService.RecognizedTextItem(
            text: "Trending",
            normalizedCenter: NormalizedPoint(x: 120, y: 340),
            normalizedRect: CGRect(x: 80, y: 330, width: 80, height: 22),
            confidence: 0.95
        )
        let ranked = ScreenCaptureService.mergeAndRankElements(
            axElements: [axToolbar],
            ocrItems: [ocrTrending],
            goal: "Click Trending on YouTube",
            maxElements: 12
        )
        XCTAssertEqual(ranked.first?.label, "Trending")
        XCTAssertEqual(ranked.first?.source, .visionOCR)
    }

    @MainActor
    func testSettingsStorePersistsOpenRouterDecisionModel() {
        let suiteName = "com.automac.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults, keychain: KeychainService(serviceName: suiteName))
        XCTAssertEqual(store.activeModelName, "~typesafe/jev-latest")
        XCTAssertTrue(store.availableDecisionModels.contains("~typesafe/jev-latest"))

        store.setModelName("google/gemini-decision-1")
        XCTAssertEqual(store.activeModelName, "google/gemini-decision-1")

        let reloaded = SettingsStore(defaults: defaults, keychain: KeychainService(serviceName: suiteName))
        XCTAssertEqual(reloaded.activeModelName, "google/gemini-decision-1")
    }

    func testDecisionModelStateIncludesRichSystemContextAndVerificationHistory() async throws {
        let mockBody = #"""
        {
          "id": "gen-dec-ctx",
          "model": "typesafe/jev-1.14",
          "provider": "TypeSafe",
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.1 },
            "needs_confirmation": { "type": "noul", "noul": 0.02 },
            "next_action": { "type": "choice", "choice": "click_and_type_ui_1", "confidence": 0.88 }
          }
        }
        """#
        let snapshot = MacSystemSnapshot(
            hardwareModel: "Mac16,1",
            architecture: "Apple Silicon arm64",
            macOSVersion: "macOS Version 26.6.2",
            defaultBrowserName: "Safari",
            displaySummary: "1512x982 pts @ 2x",
            frontmostAppName: "Safari",
            frontmostAppBundleID: "com.apple.Safari",
            activeWindowTitle: "YouTube",
            openApps: [
                OpenAppState(name: "Safari", isFrontmost: true, windowTitles: ["YouTube"]),
                OpenAppState(name: "Notes", isFrontmost: false, isHidden: true)
            ]
        )
        let screen = ScreenContext(
            imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            displayBounds: CGRect(x: 0, y: 0, width: 1512, height: 982),
            imageWidth: 1024,
            imageHeight: 665,
            frontmostAppName: "Safari",
            uiElements: [
                UIElementTarget(index: 1, role: "AXSearchField", label: "Search", normalizedCenter: NormalizedPoint(x: 500, y: 90), source: .accessibilityWeb, isTextInput: true)
            ],
            systemSnapshot: snapshot
        )
        let priorStep = AgentStepRecord(
            stepNumber: 1,
            thought: "Tried cmd+w",
            action: .keyPress(key: "w", modifiers: [.command]),
            status: .failed,
            result: ActionExecutionResult(succeeded: false, message: "No visible change"),
            verified: false,
            verificationNote: "No visible change — window lacked focus"
        )
        let req = DecisionRequest(
            goal: "Search lofi on YouTube",
            stepNumber: 2,
            maxSteps: 10,
            screen: screen,
            history: [priorStep],
            visualFocusHint: "the YouTube search bar",
            extractedPayload: ExtractedTextPayload(textToType: "lofi")
        )

        let client = MockHTTPClient(responseJSON: mockBody)
        let provider = OpenRouterDecisionProvider(apiKey: "sk-or-test", modelName: "google/gemini-decision-1", httpClient: client)
        _ = try await provider.decideNextAction(request: req)

        let sentBody = String(data: client.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(sentBody.contains("Mac16,1"))
        XCTAssertTrue(sentBody.contains("macOS Version 26.6.2"))
        XCTAssertTrue(sentBody.contains("Notes[hidden]"))
        XCTAssertTrue(sentBody.contains("TARGET UI ELEMENT TO FIND: the YouTube search bar"))
        XCTAssertTrue(sentBody.contains("WebDOM,INPUT"))
        XCTAssertTrue(sentBody.contains("UNVERIFIED/FAILED"))
    }

    func testActionVerifierCatchesNoOpUnfocusedActionAndVerifiesBeforeAfterChange() async {
        let sameImage = Data([0x01, 0x02, 0x03, 0x04])
        let diffImage = Data([0xFF, 0xFE, 0xFD, 0xFC])

        let before = ScreenContext(
            imageData: sameImage,
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1024,
            imageHeight: 640,
            frontmostAppName: "Google Chrome",
            frontmostAppBundleID: "com.google.Chrome",
            visibleWindows: ["Google Chrome: YouTube"]
        )
        let afterIdentical = ScreenContext(
            imageData: sameImage,
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1024,
            imageHeight: 640,
            frontmostAppName: "Google Chrome",
            frontmostAppBundleID: "com.google.Chrome",
            visibleWindows: ["Google Chrome: YouTube"]
        )
        let afterTabClosed = ScreenContext(
            imageData: diffImage,
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1024,
            imageHeight: 640,
            frontmostAppName: "Google Chrome",
            frontmostAppBundleID: "com.google.Chrome",
            visibleWindows: ["Google Chrome: New Tab"]
        )

        let mockVerifyJSON = #"""
        {
          "answers": {
            "action_succeeded": { "type": "noul", "noul": 0.94 },
            "goal_achieved": { "type": "noul", "noul": 0.91 }
          }
        }
        """#
        let client = MockHTTPClient(responseJSON: mockVerifyJSON)
        let verifier = OpenRouterActionVerifier(apiKey: "sk-or-test", modelName: "~typesafe/jev-latest", httpClient: client)

        // 1. Identical screen + identical window -> immediately caught as unverified without hitting API!
        let noOpResult = await verifier.verify(
            action: .keyPress(key: "w", modifiers: [.command]),
            goal: "Close tab",
            stepInstruction: "Close active tab",
            before: before,
            after: afterIdentical,
            useModelVerification: true
        )
        XCTAssertFalse(noOpResult.verified)
        XCTAssertNil(client.lastRequest)

        // 2. Changed window + changed screen -> verified via Before/After Decisions API!
        let closedResult = await verifier.verify(
            action: .keyPress(key: "w", modifiers: [.command]),
            goal: "Close tab",
            stepInstruction: "Close active tab",
            before: before,
            after: afterTabClosed,
            useModelVerification: true
        )
        XCTAssertTrue(closedResult.verified)
        XCTAssertTrue(closedResult.goalAchieved)
        XCTAssertTrue(client.lastRequest?.url?.absoluteString.contains("v1/decisions") ?? false)
    }

    func testMacShortcutVocabularyURLTemplatesAndMetadata() {
        XCTAssertEqual(
            MacShortcut.buildSiteSearchURL(site: "youtube", query: "lofi beats"),
            "https://www.youtube.com/results?search_query=lofi%20beats"
        )
        XCTAssertTrue(MacShortcut.windowControl(operation: .quitApp).isPotentiallyDestructive)
        XCTAssertFalse(MacShortcut.systemControl(operation: .volumeUp).expectsVisualChange)
    }

    func testTransientNetworkErrorAndStatusClassification() {
        XCTAssertTrue(URLSessionHTTPClient.isTransientNetworkError(URLError(.networkConnectionLost)))
        XCTAssertTrue(URLSessionHTTPClient.isTransientNetworkError(URLError(.cannotConnectToHost)))
        XCTAssertTrue(URLSessionHTTPClient.isTransientNetworkError(URLError(.timedOut)))
        XCTAssertFalse(URLSessionHTTPClient.isTransientNetworkError(URLError(.cancelled)))
        XCTAssertFalse(URLSessionHTTPClient.isTransientNetworkError(URLError(.badURL)))
        XCTAssertTrue(URLSessionHTTPClient.isTransientHTTPStatus(502))
        XCTAssertTrue(URLSessionHTTPClient.isTransientHTTPStatus(503))
        XCTAssertFalse(URLSessionHTTPClient.isTransientHTTPStatus(429))
        XCTAssertFalse(URLSessionHTTPClient.isTransientHTTPStatus(400))
    }

    func testDoneSignalRejectsPromptEchoesAndCleansFailureSpeech() {
        XCTAssertTrue(DoneSignalBuilder.isPromptEcho("Completed: Open YouTube and play lofi beats", goal: "Open YouTube and play lofi beats"))
        XCTAssertTrue(DoneSignalBuilder.isPromptEcho("Done: Close the tab", goal: "Close the tab"))
        XCTAssertFalse(DoneSignalBuilder.isPromptEcho("Closed the browser tab", goal: "Close the tab"))

        XCTAssertTrue(DoneSignalBuilder.goalExpectsSpokenResponse("What apps are open?"))
        XCTAssertTrue(DoneSignalBuilder.goalExpectsSpokenResponse("Summarize this page"))
        XCTAssertFalse(DoneSignalBuilder.goalExpectsSpokenResponse("Open WhatsApp"))
        XCTAssertFalse(DoneSignalBuilder.goalExpectsSpokenResponse("Close this tab"))

        let result = DoneSignalBuilder.buildCompletion(
            goal: "Open YouTube and search for lofi beats",
            steps: [
                AgentStepRecord(
                    stepNumber: 1,
                    thought: "Fast path",
                    action: .shortcut(.siteSearch(site: "youtube", query: "lofi beats")),
                    status: .succeeded
                )
            ],
            explicitSpokenResponse: "Done: Open YouTube and search for lofi beats"
        )
        XCTAssertEqual(result.displaySummary, "Searched YouTube for \"lofi beats\"")
        XCTAssertEqual(result.spokenText, "Done.")
        XCTAssertFalse(result.isInformational)

        XCTAssertEqual(
            DoneSignalBuilder.spokenFailureMessage(for: "HTTP 401 {\"error\":\"invalid api key\"}"),
            "API key is missing or invalid. Check Settings."
        )
    }

    func testOpenRouterTTSClientSendsSpeechPayloadAndFiltersRoboticVoices() async throws {
        let client = MockHTTPClient(responseJSON: "FAKE_MP3_BYTES")
        let tts = OpenRouterTTSClient(httpClient: client)
        let preset = NeuralVoicePreset.preset(for: "elevenlabs_sarah")

        let audio = try await tts.synthesize(text: "Done.", preset: preset, apiKey: "sk-or-test")
        XCTAssertEqual(audio, Data("FAKE_MP3_BYTES".utf8))
        XCTAssertTrue(client.lastRequest?.url?.absoluteString.contains("v1/audio/speech") ?? false)
        let body = String(data: client.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(body.contains("\"elevenlabs/eleven-flash-v2.5\""))
        XCTAssertTrue(body.contains("\"sarah\""))
        XCTAssertTrue(body.contains("\"Done.\""))

        XCTAssertTrue(SpeechFeedbackService.isRoboticOrNoveltyVoice(identifier: "com.apple.eloquence.en-US.Eddy", name: "Eddy"))
        XCTAssertTrue(SpeechFeedbackService.isRoboticOrNoveltyVoice(identifier: "com.apple.speech.synthesis.voice.Zarvox", name: "Zarvox"))
        XCTAssertFalse(SpeechFeedbackService.isRoboticOrNoveltyVoice(identifier: "com.apple.voice.enhanced.en-US.Zoe", name: "Zoe"))
    }

    func testBrowserTabsAndMediaStatusIncludedInPlannerAndDecisionContext() {
        let tabs = [
            BrowserTabInfo(
                browserName: "Firefox",
                browserBundleID: "org.mozilla.firefox",
                windowIndex: 1,
                tabIndex: 1,
                title: "Lofi Hip Hop Radio - YouTube",
                url: "https://www.youtube.com/watch?v=jfKfPfyJRdk",
                isActive: true,
                mediaStatus: .playing
            ),
            BrowserTabInfo(
                browserName: "Firefox",
                browserBundleID: "org.mozilla.firefox",
                windowIndex: 1,
                tabIndex: 2,
                title: "GitHub - automac",
                isActive: false,
                mediaStatus: .none
            ),
            BrowserTabInfo(
                browserName: "Google Chrome",
                browserBundleID: "com.google.Chrome",
                windowIndex: 1,
                tabIndex: 1,
                title: "Gmail - Inbox",
                isActive: true,
                mediaStatus: .muted
            )
        ]
        let snapshot = MacSystemSnapshot(
            hardwareModel: "Mac16,1",
            architecture: "Apple Silicon arm64",
            macOSVersion: "macOS Version 26.6.2",
            defaultBrowserName: "Firefox",
            frontmostAppName: "Firefox",
            browserTabs: tabs,
            mediaStatus: ActiveMediaStatus(activeAudioApps: ["Firefox"], activeAudioBundleIDs: ["org.mozilla.firefox"])
        )

        let plannerBlock = snapshot.plannerContextBlock
        XCTAssertTrue(plannerBlock.contains("MEDIA & AUDIO STATUS: Actively outputting audio -> Firefox"))
        XCTAssertTrue(plannerBlock.contains("OPEN BROWSER TABS (3):"))
        XCTAssertTrue(plannerBlock.contains("Tab 1 [ACTIVE, PLAYING AUDIO]: \"Lofi Hip Hop Radio - YouTube\""))
        XCTAssertTrue(plannerBlock.contains("Tab 2: \"GitHub - automac\""))
        XCTAssertTrue(plannerBlock.contains("Tab 1 [ACTIVE, MUTED]: \"Gmail - Inbox\""))

        let decisionBlock = snapshot.decisionModelContextBlock
        XCTAssertTrue(decisionBlock.contains("AUDIO PLAYING RIGHT NOW: Firefox"))
        XCTAssertTrue(decisionBlock.contains("[1*PLAYING]\"Lofi Hip Hop Radio - YouTube\""))
        XCTAssertTrue(decisionBlock.contains("[1*MUTED]\"Gmail - Inbox\""))

        // Tab media classification and cleanup
        XCTAssertEqual(
            BrowserTabAndMediaCollector.classifyTabMediaStatus(
                title: "Lofi Beats - Audio playing",
                description: nil,
                help: nil,
                childButtonLabels: []
            ),
            .playing
        )
        XCTAssertEqual(
            BrowserTabAndMediaCollector.classifyTabMediaStatus(
                title: "YouTube",
                description: nil,
                help: nil,
                childButtonLabels: ["Mute tab"]
            ),
            .playing
        )
        XCTAssertEqual(
            BrowserTabAndMediaCollector.classifyTabMediaStatus(
                title: "YouTube",
                description: "Audio muted",
                help: nil,
                childButtonLabels: []
            ),
            .muted
        )
        XCTAssertEqual(
            BrowserTabAndMediaCollector.cleanTabTitle("Lofi Beats - YouTube - Audio playing"),
            "Lofi Beats - YouTube"
        )

        // switch_tab parsing via LocalCommand
        XCTAssertEqual(
            LocalCommand.parse("Switch to the YouTube tab in Firefox", resolve: AppTarget.browser, handler: { _ in nil }),
            .run(.switchTab(browser: "Firefox", query: "YouTube", tabIndex: nil, onlyPlaying: false))
        )
        XCTAssertEqual(
            LocalCommand.parse("Go to tab 2 in Chrome", resolve: AppTarget.browser, handler: { _ in nil }),
            .run(.switchTab(browser: "Chrome", query: nil, tabIndex: 2, onlyPlaying: false))
        )
        XCTAssertEqual(
            LocalCommand.parse("Go to the playing tab", resolve: AppTarget.browser, handler: { _ in nil }),
            .run(.switchTab(browser: nil, query: nil, tabIndex: nil, onlyPlaying: true))
        )
        XCTAssertEqual(
            LocalCommand.parse("Go to Firefox and switch to the YouTube tab", resolve: AppTarget.browser, handler: { _ in nil }),
            .run(.switchTab(browser: "Firefox", query: "YouTube", tabIndex: nil, onlyPlaying: false))
        )
        XCTAssertEqual(
            LocalCommand.parse("Open Firefox and go to tab 3", resolve: AppTarget.browser, handler: { _ in nil }),
            .run(.switchTab(browser: "Firefox", query: nil, tabIndex: 3, onlyPlaying: false))
        )
        XCTAssertEqual(
            LocalCommand.parse("Go to the second tab in Firefox", resolve: AppTarget.browser, handler: { _ in nil }),
            .run(.switchTab(browser: "Firefox", query: nil, tabIndex: 2, onlyPlaying: false))
        )
        XCTAssertEqual(
            LocalCommand.parse("Switch to the last tab", resolve: AppTarget.browser, handler: { _ in nil }),
            .run(.switchTab(browser: nil, query: nil, tabIndex: 9, onlyPlaying: false))
        )

        // Cross-Space AppleScript tab output parsing (Chromium / Safari) & OTHER SPACE markers
        let sampleAppleScriptOutput = """
        1\t1\tfalse\tGitHub - automac\thttps://github.com/pavan/automac
        1\t2\ttrue\tLofi Hip Hop Radio - YouTube - Audio playing\thttps://www.youtube.com/watch?v=jfKfPfyJRdk
        """
        let parsedCrossSpace = BrowserTabAndMediaCollector.parseAppleScriptTabLines(
            sampleAppleScriptOutput,
            browserName: "Google Chrome",
            browserBundleID: "com.google.Chrome",
            activeAudioBundleIDs: ["com.google.Chrome"],
            onOtherSpace: true
        )
        XCTAssertEqual(parsedCrossSpace.count, 2)
        XCTAssertEqual(parsedCrossSpace[0].title, "GitHub - automac")
        XCTAssertTrue(parsedCrossSpace[0].onOtherSpace)
        XCTAssertFalse(parsedCrossSpace[0].isActive)
        XCTAssertEqual(parsedCrossSpace[1].title, "Lofi Hip Hop Radio - YouTube")
        XCTAssertTrue(parsedCrossSpace[1].isActive)
        XCTAssertEqual(parsedCrossSpace[1].mediaStatus, .playing)
        XCTAssertTrue(parsedCrossSpace[1].plannerLine.contains("OTHER SPACE"))
        XCTAssertTrue(parsedCrossSpace[1].compactTag.contains("@otherSpace"))
    }

    func testInContextSearchUsesCurrentWebsiteOrFallsBack() throws {
        let firefox = try XCTUnwrap(AppTarget.browser("Firefox"))
        let chrome = try XCTUnwrap(AppTarget.browser("Chrome"))

        // 1. User is on Amazon India in Firefox -> "Search for USB-C cable" searches Amazon India, NOT Google!
        let amazonInCtx = ActiveScreenContext(
            frontmostAppName: "Firefox",
            frontmostBundleID: "org.mozilla.firefox",
            windowTitle: "Online Shopping site in India: Amazon.in — Mozilla Firefox",
            activeTabURL: "https://www.amazon.in/ref=nav_logo"
        )
        XCTAssertEqual(
            LocalCommand.parse("Search for USB-C cable", resolve: AppTarget.browser, handler: { _ in chrome }, activeContext: amazonInCtx),
            .run(.navigate(url: "https://www.amazon.in/s?k=USB-C%20cable", browser: firefox, search: true))
        )

        // 2. Explicit "search the web for..." or "Google ..." still searches Google even when on Amazon
        XCTAssertEqual(
            LocalCommand.parse("Search the web for USB-C cable", resolve: AppTarget.browser, handler: { _ in chrome }, activeContext: amazonInCtx),
            .run(.navigate(url: "https://www.google.com/search?q=USB-C%20cable", browser: chrome, search: true))
        )
        XCTAssertEqual(
            LocalCommand.parse("Google USB-C cable", resolve: AppTarget.browser, handler: { _ in chrome }, activeContext: amazonInCtx),
            .run(.navigate(url: "https://www.google.com/search?q=USB-C%20cable", browser: chrome, search: true))
        )

        // 3. User is on a custom website (Flipkart) or app (Slack) -> falls back to visual Decision Model (NEVER hijacks to Google!)
        let flipkartCtx = ActiveScreenContext(
            frontmostAppName: "Firefox",
            frontmostBundleID: "org.mozilla.firefox",
            windowTitle: "Flipkart Online Shopping — Mozilla Firefox",
            activeTabURL: "https://www.flipkart.com/"
        )
        XCTAssertEqual(
            LocalCommand.parse("Search for running shoes", resolve: AppTarget.browser, handler: { _ in chrome }, activeContext: flipkartCtx),
            .fallback
        )

        // 4. User is on a blank New Tab -> "Search for jazz" searches Google
        let newTabCtx = ActiveScreenContext(
            frontmostAppName: "Firefox",
            frontmostBundleID: "org.mozilla.firefox",
            windowTitle: "New Tab",
            activeTabURL: nil
        )
        XCTAssertEqual(
            LocalCommand.parse("Search for jazz", resolve: AppTarget.browser, handler: { _ in chrome }, activeContext: newTabCtx),
            .run(.navigate(url: "https://www.google.com/search?q=jazz", browser: chrome, search: true))
        )
    }

    @MainActor
    func testDecisionModelCandidatesExposeMediaPauseAndPlayingTabWithoutOpeningDuplicateYouTube() {
        let tabs = [
            BrowserTabInfo(browserName: "Firefox", browserBundleID: "org.mozilla.firefox", windowIndex: 1, tabIndex: 1, title: "Home - YouTube", isActive: true, mediaStatus: .none),
            BrowserTabInfo(browserName: "Firefox", browserBundleID: "org.mozilla.firefox", windowIndex: 1, tabIndex: 2, title: "Lofi Hip Hop Radio - YouTube", isActive: false, mediaStatus: .playing),
            BrowserTabInfo(browserName: "Safari", browserBundleID: "com.apple.Safari", windowIndex: 1, tabIndex: 1, title: "YouTube Music", isActive: true, mediaStatus: .none, onOtherSpace: true)
        ]
        let snapshot = MacSystemSnapshot(
            hardwareModel: "Mac16,1",
            architecture: "Apple Silicon arm64",
            macOSVersion: "macOS 26.6.2",
            frontmostAppName: "Firefox",
            browserTabs: tabs,
            mediaStatus: ActiveMediaStatus(activeAudioApps: ["Firefox"], activeAudioBundleIDs: ["org.mozilla.firefox"])
        )
        let screen = ScreenContext(
            imageData: Data([0xFF, 0xD8]),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1024,
            imageHeight: 640,
            frontmostAppName: "Firefox",
            systemSnapshot: snapshot
        )
        let req = DecisionRequest(
            goal: "Pause the audio on YouTube",
            stepNumber: 1,
            maxSteps: 10,
            screen: screen,
            history: []
        )

        let candidates = CandidateActionPlanner.buildCandidates(for: req, supportsBoxQuestion: true, installedAppNames: ["Firefox", "Safari"])
        let keys = Set(candidates.map(\.key))
        XCTAssertTrue(keys.contains("media_pause_active"))
        XCTAssertTrue(keys.contains("switch_tab_playing"))
        XCTAssertTrue(keys.contains("switch_tab_firefox_1_2"))
        // Must NOT suggest opening youtube.com when the user wants to pause audio!
        XCTAssertFalse(keys.contains("open_url"))

        // Natural pause phrasing also parses directly into YouTubeIntent
        XCTAssertEqual(YouTubeIntent.parse("Pause the audio on YouTube")?.pause, true)
        XCTAssertEqual(YouTubeIntent.parse("Pause the audio on YouTube in Firefox")?.browserName, "Firefox")

        // Compound goal candidate extraction & step-by-step history pruning:
        // "Pause the audio and play the latest MKBHD video" -> Step 1 has media_pause_active + site_search_youtube;
        // after Step 1 pauses, Step 2 prunes media_pause_active while keeping site_search_youtube!
        let compoundReq1 = DecisionRequest(
            goal: "Pause the audio and play the latest MKBHD video",
            stepNumber: 1,
            maxSteps: 10,
            screen: screen,
            history: []
        )
        let step1Candidates = CandidateActionPlanner.buildCandidates(for: compoundReq1, supportsBoxQuestion: true, installedAppNames: ["Firefox"])
        let step1Keys = Set(step1Candidates.map(\.key))
        XCTAssertTrue(step1Keys.contains("media_pause_active"))
        XCTAssertTrue(step1Keys.contains("site_search_youtube"))
        let ytOption = step1Candidates.first { $0.key == "site_search_youtube" }
        XCTAssertEqual(ytOption?.action, .shortcut(.siteSearch(site: "youtube", query: "latest MKBHD")))

        let pauseDoneRecord = AgentStepRecord(
            stepNumber: 1,
            thought: "Paused",
            action: .shortcut(.youtubePlayback(YouTubeIntent(pause: true, explicit: true))),
            status: .succeeded,
            result: ActionExecutionResult(succeeded: true, message: "Paused playback.")
        )
        let compoundReq2 = DecisionRequest(
            goal: "Pause the audio and play the latest MKBHD video",
            stepNumber: 2,
            maxSteps: 10,
            screen: screen,
            history: [pauseDoneRecord]
        )
        let step2Keys = Set(CandidateActionPlanner.buildCandidates(for: compoundReq2, supportsBoxQuestion: true, installedAppNames: ["Firefox"]).map(\.key))
        XCTAssertFalse(step2Keys.contains("media_pause_active"))
        XCTAssertTrue(step2Keys.contains("site_search_youtube"))
    }

    func testCloseAppAndPlayLatestVideoOffersQuitAppCleansQueryAndBlocksPrematureDone() {
        let snapshotWithCursor = MacSystemSnapshot(
            hardwareModel: "Mac16,1",
            architecture: "arm64",
            macOSVersion: "macOS 15",
            defaultBrowserName: "Firefox",
            displaySummary: "1440x900",
            frontmostAppName: "Firefox",
            frontmostAppBundleID: "org.mozilla.firefox",
            activeWindowTitle: "Colored Vinyls",
            openApps: [
                OpenAppState(name: "Firefox", bundleIdentifier: "org.mozilla.firefox", isFrontmost: true),
                OpenAppState(name: "Cursor", bundleIdentifier: "com.todesktop.230313mzl4w4u92", isFrontmost: false)
            ]
        )
        let screen = ScreenContext(
            imageData: Data([0xFF, 0xD8, 0xFF]),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1280,
            imageHeight: 720,
            frontmostAppName: "Firefox",
            frontmostAppBundleID: "org.mozilla.firefox",
            visibleWindows: ["Firefox: Colored Vinyls"],
            systemSnapshot: snapshotWithCursor
        )

        let goal = "Close the cursor app and play an MKBHD video the latest one"
        let req1 = DecisionRequest(goal: goal, stepNumber: 1, maxSteps: 10, screen: screen, history: [])
        let cands1 = CandidateActionPlanner.buildCandidates(for: req1, supportsBoxQuestion: false, installedAppNames: ["Cursor", "Firefox"])
        let keys1 = cands1.map(\.key)

        // Must offer quit_app_cursor at the top, NEVER open_app_cursor, and withhold goal_done while Cursor is open!
        XCTAssertEqual(cands1.first?.key, "quit_app_cursor")
        XCTAssertEqual(cands1.first?.action, .shortcut(.quitApp(name: "Cursor")))
        XCTAssertFalse(keys1.contains("open_app_cursor"))
        XCTAssertFalse(keys1.contains("goal_done"))

        // YouTube search query must strip "an " and keep "latest" -> "MKBHD latest" (NOT "an MKBHD"!)
        let ytOption = cands1.first { $0.key == "site_search_youtube" }
        XCTAssertEqual(ytOption?.action, .shortcut(.siteSearch(site: "youtube", query: "MKBHD latest")))

        // Once Cursor is quit in history, quit_app_cursor is pruned and goal_done is permitted!
        let quitRecord = AgentStepRecord(
            stepNumber: 1,
            thought: "Quit Cursor",
            action: .shortcut(.quitApp(name: "Cursor")),
            status: .succeeded,
            result: ActionExecutionResult(succeeded: true, message: "Quit Cursor.")
        )
        let req2 = DecisionRequest(goal: goal, stepNumber: 2, maxSteps: 10, screen: screen, history: [quitRecord])
        let keys2 = Set(CandidateActionPlanner.buildCandidates(for: req2, supportsBoxQuestion: false, installedAppNames: ["Cursor", "Firefox"]).map(\.key))
        XCTAssertFalse(keys2.contains("quit_app_cursor"))
        XCTAssertTrue(keys2.contains("goal_done"))

        // Closing tabs/windows must NOT produce quit_app_*
        XCTAssertTrue(CandidateActionPlanner.extractAppsToQuit(from: "Close the current tab", openApps: ["Firefox", "Cursor"]).isEmpty)
        XCTAssertTrue(CandidateActionPlanner.extractAppsToQuit(from: "Close this window", openApps: ["Firefox", "Cursor"]).isEmpty)

        // Browser tab matching by title query must win over a stale off-Space tabIndex=1!
        let tab1 = BrowserTabInfo(browserName: "Firefox", browserBundleID: "org.mozilla.firefox", windowIndex: 1, tabIndex: 1, title: "Colored Vinyls", isActive: true)
        let tab4 = BrowserTabInfo(browserName: "Firefox", browserBundleID: "org.mozilla.firefox", windowIndex: 1, tabIndex: 4, title: "MKBHD - YouTube", isActive: false)
        let selected = BrowserTabAndMediaCollector.selectBestTab(
            from: [
                BrowserTabAndMediaCollector.LiveTabHandle(info: tab1, pid: 100, window: nil, tabElement: nil),
                BrowserTabAndMediaCollector.LiveTabHandle(info: tab4, pid: 100, window: nil, tabElement: nil)
            ],
            browserName: "Firefox",
            query: "MKBHD - YouTube",
            tabIndex: 1,
            onlyPlaying: false,
            activeAudioBundleIDs: []
        )
        XCTAssertEqual(selected?.info.title, "MKBHD - YouTube")
        XCTAssertEqual(selected?.info.tabIndex, 4)

        // Natural "play latest video by <creator>" / "play a video by <creator>" patterns
        let byCreatorReq = DecisionRequest(
            goal: "Close the cursor app and play latest video by MKBST",
            stepNumber: 1,
            maxSteps: 10,
            screen: screen,
            history: []
        )
        let byCreatorCandidates = CandidateActionPlanner.buildCandidates(for: byCreatorReq, supportsBoxQuestion: false, installedAppNames: ["Cursor", "Firefox"])
        let byCreatorKeys = Set(byCreatorCandidates.map(\.key))
        XCTAssertTrue(byCreatorKeys.contains("quit_app_cursor"))
        XCTAssertFalse(byCreatorKeys.contains("press_escape"), "Generic press_escape should be withheld while quit_app_cursor is pending")
        let byCreatorYT = byCreatorCandidates.first { $0.key == "site_search_youtube" }
        XCTAssertEqual(byCreatorYT?.action, .shortcut(.siteSearch(site: "youtube", query: "MKBST latest")))
        XCTAssertEqual(CandidateActionPlanner.extractDirectSearchCandidate(from: "play a video by Fireship", snapshot: nil)?.query, "Fireship")

        // Failed actions on the current unchanged screen MUST be pruned so models cannot loop on Press escape x3!
        let failedEsc = AgentStepRecord(
            stepNumber: 1,
            thought: "Tried escape",
            action: .keyPress(key: "escape", modifiers: []),
            status: .failed,
            result: ActionExecutionResult(succeeded: false, message: "No visible change"),
            verified: false
        )
        let afterFailReq = DecisionRequest(
            goal: "Play something interesting",
            stepNumber: 2,
            maxSteps: 10,
            screen: screen,
            history: [failedEsc]
        )
        let afterFailKeys = Set(CandidateActionPlanner.buildCandidates(for: afterFailReq, supportsBoxQuestion: false, installedAppNames: ["Firefox"]).map(\.key))
        XCTAssertFalse(afterFailKeys.contains("press_escape"))

        // Canonical app names must prefer .app bundle name (e.g. Cursor.app whose Electron localizedName is "Grok Build")
        // and strip invisible Unicode directional marks (e.g. "\u{200E}WhatsApp").
        XCTAssertEqual(
            MacSystemContextCollector.canonicalAppName(
                bundleURL: URL(fileURLWithPath: "/Applications/Cursor.app"),
                localizedName: "Grok Build"
            ),
            "Cursor"
        )
        XCTAssertEqual(
            MacSystemContextCollector.canonicalAppName(
                bundleURL: nil,
                localizedName: "\u{200E}WhatsApp"
            ),
            "WhatsApp"
        )

        // Failed contextual system shortcuts (e.g. browser_tab_close) must also be pruned so models cannot repeat them 3x!
        let failedTabClose = AgentStepRecord(
            stepNumber: 2,
            thought: "Close tab",
            action: .shortcut(.browserTab(operation: .close)),
            status: .failed,
            result: ActionExecutionResult(succeeded: false, message: "No visible change"),
            verified: false
        )
        let tabCloseGoal = "Pause the music that is playing and close the tab and playing the latest MKBHD video"
        let afterTabCloseReq = DecisionRequest(
            goal: tabCloseGoal,
            stepNumber: 3,
            maxSteps: 10,
            screen: screen,
            history: [failedTabClose]
        )
        let afterTabCloseCands = CandidateActionPlanner.buildCandidates(for: afterTabCloseReq, supportsBoxQuestion: false, installedAppNames: ["Firefox"])
        XCTAssertFalse(afterTabCloseCands.contains { $0.key == "browser_tab_close" })
        XCTAssertEqual(
            afterTabCloseCands.first(where: { $0.key == "site_search_youtube" })?.action,
            .shortcut(.siteSearch(site: "youtube", query: "latest MKBHD"))
        )

        // "Open the cursor app and then play me some chill Hindi music" must extract "chill Hindi music"
        // so Apple Music / Spotify search bars can immediately type & submit instead of clicking twice!
        XCTAssertEqual(
            CandidateActionPlanner.extractTextToType(from: "Open the cursor app and then play me some chill Hindi music"),
            "chill Hindi music"
        )
        XCTAssertNil(CandidateActionPlanner.extractTextToType(from: "play the first video"))
        XCTAssertNil(CandidateActionPlanner.extractTextToType(from: "play it"))
    }

    func testMissingAPIKeyThrowsError() async {
        let provider = OpenRouterDecisionProvider(apiKey: "   ", httpClient: MockHTTPClient(responseJSON: "{}"))
        do {
            _ = try await provider.decideNextAction(request: makeSampleRequest())
            XCTFail("Expected missingAPIKey error")
        } catch let error as DecisionProviderError {
            if case .missingAPIKey(.openRouter) = error {
                return
            }
            XCTFail("Unexpected DecisionProviderError: \(error)")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testJevSendsCleanImageAndUsesNativeRetinaPass2ZoomForDenseCalendarCell() async throws {
        // Create a real 2400x1500 Retina CGImage in memory
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: 2400,
            height: 1500,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let nativeRetinaImage = ctx.makeImage()!

        let annotatedBytes = Data("ANNOTATED_BADGE_BYTES".utf8)
        let cleanBytes = Data("CLEAN_UNANNOTATED_BYTES".utf8)
        let screen = ScreenContext(
            imageData: annotatedBytes,
            cleanImageData: cleanBytes,
            nativeImage: nativeRetinaImage,
            mimeType: "image/jpeg",
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1536,
            imageHeight: 960,
            frontmostAppName: "Calendar",
            visibleWindows: ["Calendar: December 2026"]
        )

        final class SequencedHTTPClient: HTTPClientProtocol, @unchecked Sendable {
            var bodies: [String] = []
            var responses: [String]
            init(_ responses: [String]) { self.responses = responses }
            func data(for request: URLRequest) async throws -> (Data, URLResponse) {
                bodies.append(String(data: request.httpBody ?? Data(), encoding: .utf8) ?? "")
                let next = responses.removeFirst()
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(next.utf8), resp)
            }
        }

        let pass1 = #"""
        {
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.02 },
            "needs_confirmation": { "type": "noul", "noul": 0.01 },
            "next_action": { "type": "choice", "choice": "click_box_primary", "confidence": 0.91 },
            "box_primary_target": { "type": "box", "box": { "top": 0.30, "bottom": 0.34, "left": 0.20, "right": 0.24 } }
          }
        }
        """#
        let pass2 = #"""
        {
          "answers": {
            "refined_target": { "type": "box", "box": { "top": 0.45, "bottom": 0.55, "left": 0.45, "right": 0.55 } }
          }
        }
        """#
        let client = SequencedHTTPClient([pass1, pass2])
        let provider = OpenRouterDecisionProvider(apiKey: "sk-or-test", modelName: "~typesafe/jev-latest", httpClient: client)

        let req = DecisionRequest(goal: "Click December 5", stepNumber: 1, maxSteps: 5, screen: screen, history: [])
        let decision = try await provider.decideNextAction(request: req)

        // 1. Pass 1 MUST send cleanImageData (not badge-cluttered imageData)
        XCTAssertEqual(client.bodies.count, 2, "Small dense 0.04x0.04 Calendar cell must trigger Retina Pass-2 zoom")
        XCTAssertTrue(client.bodies[0].contains(cleanBytes.base64EncodedString()))
        XCTAssertFalse(client.bodies[0].contains(annotatedBytes.base64EncodedString()))
        // 2. Pass 2 must report Retina zoomed refinement
        XCTAssertTrue(decision.thought.contains("[Retina zoomed]"))
        if case let .click(x, y, _, _, _) = decision.action {
            XCTAssertEqual(x, 220, accuracy: 2)
            XCTAssertEqual(y, 320, accuracy: 2)
        } else {
            XCTFail("Expected click action, got \(decision.action)")
        }
    }

    func testSingleDigitGoalTokenAndDenseNeighborRetention() {
        let day5 = VisionOCRService.RecognizedTextItem(
            text: "5",
            normalizedCenter: NormalizedPoint(x: 200, y: 300),
            normalizedRect: CGRect(x: 194, y: 294, width: 12, height: 12),
            confidence: 0.95
        )
        let day6 = VisionOCRService.RecognizedTextItem(
            text: "6",
            normalizedCenter: NormalizedPoint(x: 218, y: 300),
            normalizedRect: CGRect(x: 212, y: 294, width: 12, height: 12),
            confidence: 0.95
        )
        let ranked = ScreenCaptureService.mergeAndRankElements(
            axElements: [],
            ocrItems: [day5, day6],
            goal: "Click December 5",
            maxElements: 10
        )
        XCTAssertEqual(ranked.first?.label, "5", "Single-digit date '5' must match goal keyword scoring")
        XCTAssertEqual(ranked.count, 2, "Adjacent dense date cells 18 units apart must not be deduplicated")
    }

    func testClickabilityMapIncludedInPromptAndCalendarDateShortcutsOffered() async throws {
        let clickMap = ScreenClickabilityMap(
            clickable: [
                .init(role: "AXButton", label: "Today", normalizedCenter: NormalizedPoint(x: 820, y: 65), isClickable: true),
                .init(role: "AXButton", label: "Next", normalizedCenter: NormalizedPoint(x: 860, y: 65), isClickable: true)
            ],
            nonClickable: [
                .init(role: "AXStaticText", label: "December 2026", normalizedCenter: NormalizedPoint(x: 240, y: 125), isClickable: false),
                .init(role: "AXStaticText", label: "Sun 20", normalizedCenter: NormalizedPoint(x: 290, y: 175), isClickable: false)
            ]
        )
        let screen = ScreenContext(
            imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            cleanImageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1536,
            imageHeight: 960,
            frontmostAppName: "Calendar",
            visibleWindows: ["Calendar: December 2026"],
            clickabilityMap: clickMap
        )
        let req = DecisionRequest(goal: "Change the date to January 15", stepNumber: 1, maxSteps: 6, screen: screen, history: [])
        let candidates = CandidateActionPlanner.buildCandidates(for: req, supportsBoxQuestion: true, installedAppNames: [])
        let keys = Set(candidates.map(\.key))
        XCTAssertTrue(keys.contains("calendar_go_to_date"))
        XCTAssertTrue(keys.contains("calendar_next"))
        XCTAssertTrue(keys.contains("calendar_prev"))

        let mockBody = #"""
        {
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.01 },
            "needs_confirmation": { "type": "noul", "noul": 0.01 },
            "next_action": { "type": "choice", "choice": "calendar_go_to_date", "confidence": 0.96 }
          }
        }
        """#
        let client = MockHTTPClient(responseJSON: mockBody)
        let provider = OpenRouterDecisionProvider(apiKey: "sk-or-test", modelName: "~typesafe/jev-latest", httpClient: client)
        let decision = try await provider.decideNextAction(request: req)
        XCTAssertEqual(decision.action, .keyPress(key: "t", modifiers: [.command, .shift]))

        let sentBody = String(data: client.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(sentBody.contains("VERIFIED CLICKABLE CONTROLS"))
        XCTAssertTrue(sentBody.contains("Button \\\"Today\\\""))
        XCTAssertTrue(sentBody.contains("NON-CLICKABLE STATIC TEXT"))
        XCTAssertTrue(sentBody.contains("December 2026"))
        XCTAssertTrue(sentBody.contains("Sun 20"))
    }

    func testStoppingRulesEmitDoneForSingleStepFinalActionsAndLowerPostHistoryThreshold() async throws {
        let screen = ScreenContext(
            imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            cleanImageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1536,
            imageHeight: 960,
            frontmostAppName: "Safari",
            visibleWindows: ["Safari: YouTube"]
        )

        // 1. Single-step click with `completes_after_action >= 0.72` returns status == .done so orchestrator stops after Step 1!
        let clickFinalJSON = #"""
        {
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.05 },
            "completes_after_action": { "type": "noul", "noul": 0.88 },
            "needs_confirmation": { "type": "noul", "noul": 0.01 },
            "next_action": { "type": "choice", "choice": "click_box_primary", "confidence": 0.92 },
            "box_primary_target": { "type": "box", "box": { "top": 0.2, "bottom": 0.4, "left": 0.3, "right": 0.5 } }
          }
        }
        """#
        let clickDecision = try await OpenRouterDecisionProvider(
            apiKey: "sk-test",
            modelName: "~typesafe/jev-latest",
            httpClient: MockHTTPClient(responseJSON: clickFinalJSON)
        ).decideNextAction(request: DecisionRequest(goal: "Click the blue button", stepNumber: 1, maxSteps: 6, screen: screen, history: []))
        XCTAssertEqual(clickDecision.status, .done)
        XCTAssertEqual(clickDecision.action, .click(x: 400, y: 300))

        // 2. Preparatory `click_box_dismiss` MUST stay .continue even if completes_after_action is high!
        let dismissJSON = #"""
        {
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.05 },
            "completes_after_action": { "type": "noul", "noul": 0.95 },
            "needs_confirmation": { "type": "noul", "noul": 0.01 },
            "next_action": { "type": "choice", "choice": "click_box_dismiss", "confidence": 0.90 },
            "box_dismiss": { "type": "box", "box": { "top": 0.2, "bottom": 0.4, "left": 0.3, "right": 0.5 } }
          }
        }
        """#
        let dismissDecision = try await OpenRouterDecisionProvider(
            apiKey: "sk-test",
            modelName: "~typesafe/jev-latest",
            httpClient: MockHTTPClient(responseJSON: dismissJSON)
        ).decideNextAction(request: DecisionRequest(goal: "Click the blue button", stepNumber: 1, maxSteps: 6, screen: screen, history: []))
        XCTAssertEqual(dismissDecision.status, .continue)

        // 3. After 1 verified action in history, `goal_complete == 0.74` stops cleanly instead of doing extra clicks!
        let verifiedPrior = AgentStepRecord(
            stepNumber: 1,
            thought: "Clicked button",
            action: .click(x: 400, y: 300),
            status: .succeeded,
            result: ActionExecutionResult(succeeded: true, message: "Clicked"),
            verified: true,
            verificationNote: "Verified via screen change"
        )
        let afterStepJSON = #"""
        {
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.74 },
            "needs_confirmation": { "type": "noul", "noul": 0.01 },
            "next_action": { "type": "choice", "choice": "click_box_primary", "confidence": 0.55 },
            "box_primary_target": { "type": "box", "box": { "top": 0.2, "bottom": 0.4, "left": 0.3, "right": 0.5 } }
          }
        }
        """#
        let stopDecision = try await OpenRouterDecisionProvider(
            apiKey: "sk-test",
            modelName: "~typesafe/jev-latest",
            httpClient: MockHTTPClient(responseJSON: afterStepJSON)
        ).decideNextAction(request: DecisionRequest(goal: "Click the blue button", stepNumber: 2, maxSteps: 6, screen: screen, history: [verifiedPrior]))
        XCTAssertEqual(stopDecision.status, .done)
        if case .done = stopDecision.action {} else {
            XCTFail("Expected .done after verified step with goal_complete=0.74, got \(stopDecision.action)")
        }
    }
}
