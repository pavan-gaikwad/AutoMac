import CoreGraphics
import Foundation
import XCTest
@testable import AutoMacCore

@MainActor
final class NativeMacToolsAndMenuBarTests: XCTestCase {
    private final class MockHTTPClient: HTTPClientProtocol, @unchecked Sendable {
        var lastRequest: URLRequest?
        let responseJSON: String

        init(responseJSON: String) { self.responseJSON = responseJSON }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            lastRequest = request
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(responseJSON.utf8), resp)
        }
    }

    private final class StubPlanExtractor: TextPayloadExtracting, @unchecked Sendable {
        let payload: ExtractedTextPayload
        init(payload: ExtractedTextPayload) { self.payload = payload }
        func extract(transcript: String, activeAppName: String?, activeWindowTitle: String?) async -> ExtractedTextPayload { payload }
        func extract(transcript: String, snapshot: MacSystemSnapshot?, conversationHistory: [ConversationTurn], includePlan: Bool) async -> ExtractedTextPayload { payload }
    }

    private final class OutputRecordingExecutor: ActionExecuting, @unchecked Sendable {
        private(set) var executed: [MacAction] = []
        let cannedOutput: String?

        init(cannedOutput: String? = nil) { self.cannedOutput = cannedOutput }

        func execute(_ action: MacAction, displayBounds: CGRect) async -> ActionExecutionResult {
            executed.append(action)
            return ActionExecutionResult(succeeded: true, message: "OK", output: cannedOutput)
        }
    }

    private final class FailIfCapturedScreen: ScreenCapturing, @unchecked Sendable {
        private(set) var captureCount = 0
        func captureActiveScreen(goal: String?) async throws -> ScreenContext {
            captureCount += 1
            XCTFail("Native 1-step Apple app tool must not take screenshots!")
            throw ScreenCaptureError.noDisplayFound
        }
    }

    private final class FailIfVisualCalled: DecisionModelProvider, @unchecked Sendable {
        let kind: ModelProviderKind = .openRouter
        let modelName = "test/unused"
        func decideNextAction(request: DecisionRequest) async throws -> AgentDecision {
            XCTFail("Native 1-step Apple app tool must not call Vision Decision Model!")
            return AgentDecision(thought: "Unused", status: .done, action: .done(summary: ""))
        }
    }

    private final class FailIfAnswerLLMCalled: CompletionSummarizing, @unchecked Sendable {
        func answerFromScreen(goal: String, screen: ScreenContext?, systemSnapshot: MacSystemSnapshot?, steps: [AgentStepRecord]) async -> String? {
            XCTFail("Informational native tool output must answer directly without Answer LLM!")
            return nil
        }
    }

    func testMenuBarRelevantItemsFilteringAndPlannerCandidates() {
        let items = [
            MenuBarItem(path: ["File", "New Event"], shortcut: "⌘N"),
            MenuBarItem(path: ["File", "Export", "Export…"]),
            MenuBarItem(path: ["View", "Go to Date…"], shortcut: "⇧⌘T"),
            MenuBarItem(path: ["View", "By Month"], shortcut: "⌘3"),
            MenuBarItem(path: ["Edit", "Copy"], shortcut: "⌘C")
        ]

        let dateMatches = MenuBarService.relevantItems(for: "Go to date in Calendar", in: items, maxCount: 4)
        XCTAssertEqual(dateMatches.first?.path, ["View", "Go to Date…"])

        let exportMatches = MenuBarService.relevantItems(for: "Export this document", in: items, maxCount: 4)
        XCTAssertEqual(exportMatches.first?.path, ["File", "Export", "Export…"])

        let screen = ScreenContext(
            imageData: Data([0xFF, 0xD8]),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1536,
            imageHeight: 960,
            frontmostAppName: "Preview",
            menuBarItems: exportMatches
        )
        let req = DecisionRequest(goal: "Export this document", stepNumber: 1, maxSteps: 5, screen: screen, history: [])
        let cands = CandidateActionPlanner.buildCandidates(for: req, supportsBoxQuestion: true, installedAppNames: [])
        XCTAssertTrue(cands.contains(where: {
            $0.key == "menu_bar_0" && $0.action == .shortcut(.menuBarAction(path: ["File", "Export", "Export…"], appName: "Preview"))
        }))
    }

    func testLocaleProofISODateParsingAndAppleScriptDateBuilder() throws {
        let dateOnly = try XCTUnwrap(NativeMacToolExecutor.parseISODate("2027-02-28"))
        XCTAssertEqual(dateOnly.year, 2027)
        XCTAssertEqual(dateOnly.month, 2)
        XCTAssertEqual(dateOnly.day, 28)
        XCTAssertFalse(dateOnly.hasExplicitTime)

        let dateTime = try XCTUnwrap(NativeMacToolExecutor.parseISODate("2026-12-20T14:30"))
        XCTAssertEqual(dateTime.hour, 14)
        XCTAssertEqual(dateTime.minute, 30)
        XCTAssertTrue(dateTime.hasExplicitTime)

        let script = NativeMacToolExecutor.appleScriptDateLines(varName: "targetDate", components: dateOnly, atMidnight: true)
        let lines = script.split(separator: "\n").map(String.init)
        // Must reset day to 1 BEFORE setting year/month to avoid 31st-of-month overflow into March!
        XCTAssertEqual(lines[1], "set day of targetDate to 1")
        XCTAssertEqual(lines[2], "set year of targetDate to 2027")
        XCTAssertEqual(lines[3], "set month of targetDate to 2")
        XCTAssertEqual(lines[4], "set day of targetDate to 28")
        XCTAssertEqual(lines[5], "set time of targetDate to 0")
    }

    func testShouldDecomposeTriggersNativeAppleAppIntentsAndKeepsSimpleVisualFast() {
        // Native Apple app intents -> trigger 1-step Micro-Decomposer!
        XCTAssertTrue(OpenRouterTextPayloadExtractor.shouldDecompose("Open Calendar to January 15"))
        XCTAssertTrue(OpenRouterTextPayloadExtractor.shouldDecompose("What's on my calendar this Sunday?"))
        XCTAssertTrue(OpenRouterTextPayloadExtractor.shouldDecompose("Change the date to January 15", activeAppName: "Calendar"))
        XCTAssertTrue(OpenRouterTextPayloadExtractor.shouldDecompose("Remind me to call Mom tomorrow at 6pm"))
        XCTAssertTrue(OpenRouterTextPayloadExtractor.shouldDecompose("Create a note called Grocery List"))
        XCTAssertTrue(OpenRouterTextPayloadExtractor.shouldDecompose("Draft an email to alex@example.com about launch"))
        XCTAssertTrue(OpenRouterTextPayloadExtractor.shouldDecompose("Check my unread emails"))
        XCTAssertTrue(OpenRouterTextPayloadExtractor.shouldDecompose("What is Alex's phone number?"))

        // Simple single-step visual commands -> 0ms planner overhead!
        XCTAssertFalse(OpenRouterTextPayloadExtractor.shouldDecompose("Make the video full screen"))
        XCTAssertFalse(OpenRouterTextPayloadExtractor.shouldDecompose("Right click the file"))
        XCTAssertFalse(OpenRouterTextPayloadExtractor.shouldDecompose("Click Submit"))
    }

    func testTextPayloadExtractorParsesAllNativeMacToolsAndIncludesCurrentDate() async {
        let jsonResp = #"""
        {
          "choices": [
            {
              "message": {
                "content": "{\"steps\":[{\"kind\":\"native\",\"op\":\"calendar_view_date\",\"date\":\"2027-01-15\",\"view\":\"week\"},{\"kind\":\"native\",\"op\":\"notes_create\",\"title\":\"Groceries\",\"body\":\"Milk and eggs\"},{\"kind\":\"native\",\"op\":\"reminders_create\",\"title\":\"Call Mom\",\"date\":\"2026-12-17T18:00\"},{\"kind\":\"native\",\"op\":\"mail_compose\",\"to\":[\"alex@example.com\"],\"subject\":\"Launch\",\"body\":\"Ready to ship.\"},{\"kind\":\"native\",\"op\":\"finder_new_folder\",\"title\":\"Invoices\",\"folder\":\"Desktop\"},{\"kind\":\"native\",\"op\":\"menu_bar_action\",\"menu_path\":[\"View\",\"Go to Date…\"],\"target\":\"Calendar\"}]}"
              }
            }
          ]
        }
        """#
        let client = MockHTTPClient(responseJSON: jsonResp)
        let extractor = OpenRouterTextPayloadExtractor(apiKey: "sk-test", httpClient: client)

        let payload = await extractor.extract(
            transcript: "Open Calendar to January 15",
            snapshot: MacSystemSnapshot(hardwareModel: "Mac", architecture: "arm64", macOSVersion: "15", frontmostAppName: "Calendar"),
            conversationHistory: [],
            includePlan: true
        )

        // Ensure current local date & time is sent so relative dates ("tomorrow", "next Sunday") resolve accurately
        let sentBody = String(data: client.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(sentBody.contains("Current Local Date & Time:"))

        XCTAssertEqual(payload.steps, [
            .native(.nativeTool(.calendarViewDate(dateISO: "2027-01-15", view: "week"))),
            .native(.nativeTool(.notesCreate(title: "Groceries", body: "Milk and eggs", folder: nil))),
            .native(.nativeTool(.remindersCreate(title: "Call Mom", dueISO: "2026-12-17T18:00", listName: nil, notes: nil))),
            .native(.nativeTool(.mailCompose(to: ["alex@example.com"], subject: "Launch", body: "Ready to ship."))),
            .native(.nativeTool(.finderNewFolder(name: "Invoices", inFolder: "Desktop"))),
            .native(.menuBarAction(path: ["View", "Go to Date…"], appName: "Calendar"))
        ])

        let contactsPayload = OpenRouterTextPayloadExtractor.parseJSONPayload(
            #"{"steps":[{"kind":"native","op":"contacts_find","query":"Alex"},{"kind":"native","op":"calendar_read_events","date":"2026-12-20","days":2}]}"#
        )
        XCTAssertEqual(contactsPayload?.steps, [
            .native(.nativeTool(.contactsFind(query: "Alex"))),
            .native(.nativeTool(.calendarReadEvents(dateISO: "2026-12-20", days: 2)))
        ])
    }

    func testOrchestratorExecutesOneStepCalendarDateJumpAndDirectReadWithZeroScreenshots() async throws {
        // 1. Open Calendar to January 15 -> 1 native step, 0 screenshots, 0 vision calls!
        let jumpExecutor = OutputRecordingExecutor()
        let jumpCapture = FailIfCapturedScreen()
        let jumpOrchestrator = AgentOrchestrator(
            screenCapture: jumpCapture,
            actionExecutor: jumpExecutor,
            configurationProvider: { AgentConfiguration(maxSteps: 6, postActionDelaySeconds: 0, verifyActions: true) },
            decisionProviderBuilder: { FailIfVisualCalled() },
            textPayloadExtractorBuilder: {
                StubPlanExtractor(payload: ExtractedTextPayload(steps: [
                    .native(.nativeTool(.calendarViewDate(dateISO: "2027-01-15", view: nil)))
                ]))
            },
            snapshotProvider: { MacSystemSnapshot(hardwareModel: "Mac", architecture: "arm64", macOSVersion: "15", frontmostAppName: "Calendar") }
        )
        jumpOrchestrator.activeContextProvider = { ActiveScreenContext(frontmostAppName: "Calendar") }
        jumpOrchestrator.run(goal: "Open Calendar to January 15")

        let deadline1 = Date().addingTimeInterval(3.0)
        while Date() < deadline1 && jumpOrchestrator.phase.isActive {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard case .completed = jumpOrchestrator.phase else {
            return XCTFail("Expected completed phase, got \(jumpOrchestrator.phase)")
        }
        XCTAssertEqual(jumpCapture.captureCount, 0)
        XCTAssertEqual(jumpExecutor.executed, [.shortcut(.nativeTool(.calendarViewDate(dateISO: "2027-01-15", view: nil)))])

        // 2. "What's on my calendar this Sunday?" -> 1 native read, 0 screenshots, 0 Answer-LLM calls, speaks direct output!
        let readExecutor = OutputRecordingExecutor(cannedOutput: "10:00 AM - Brunch with Alex\n3:00 PM - Flight to SFO")
        let readCapture = FailIfCapturedScreen()
        let readOrchestrator = AgentOrchestrator(
            screenCapture: readCapture,
            actionExecutor: readExecutor,
            configurationProvider: { AgentConfiguration(maxSteps: 6, postActionDelaySeconds: 0, verifyActions: true) },
            decisionProviderBuilder: { FailIfVisualCalled() },
            completionSummarizerBuilder: { FailIfAnswerLLMCalled() },
            textPayloadExtractorBuilder: {
                StubPlanExtractor(payload: ExtractedTextPayload(steps: [
                    .native(.nativeTool(.calendarReadEvents(dateISO: "2026-12-20", days: 1)))
                ]))
            },
            snapshotProvider: { MacSystemSnapshot(hardwareModel: "Mac", architecture: "arm64", macOSVersion: "15", frontmostAppName: "Calendar") }
        )
        readOrchestrator.run(goal: "What's on my calendar this Sunday?")

        let deadline2 = Date().addingTimeInterval(3.0)
        while Date() < deadline2 && readOrchestrator.phase.isActive {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard case .completed = readOrchestrator.phase else {
            return XCTFail("Expected completed phase, got \(readOrchestrator.phase)")
        }
        XCTAssertEqual(readCapture.captureCount, 0)
        XCTAssertTrue(readOrchestrator.lastSpokenMessage.contains("Brunch with Alex"))
        XCTAssertTrue(readOrchestrator.lastSpokenMessage.contains("Flight to SFO"))
    }

    func testLocalCommandInstantNativeTools() {
        let parse: (String) -> LocalCommand = {
            LocalCommand.parse($0, resolve: { _ in nil }, handler: { _ in nil })
        }
        XCTAssertEqual(parse("Show my latest download"), .run(.nativeTool(.finderRevealLatestDownload)))
        XCTAssertEqual(parse("Reveal the newest download"), .run(.nativeTool(.finderRevealLatestDownload)))
        XCTAssertEqual(parse("Switch Calendar to month view"), .run(.nativeTool(.calendarSwitchView(view: "month"))))
        XCTAssertEqual(parse("Switch calendar to week"), .run(.nativeTool(.calendarSwitchView(view: "week"))))
    }

    func testFieldRenameExtractionReplaceExistingBoxEditAndSmallDiffVerification() async throws {
        // 1. Rename & field-edit text extraction works across natural phrasings
        XCTAssertEqual(CandidateActionPlanner.extractTextToType(from: "Rename it to Team Sync"), "Team Sync")
        XCTAssertEqual(CandidateActionPlanner.extractTextToType(from: "Rename the event to Dentist Appointment"), "Dentist Appointment")
        XCTAssertEqual(CandidateActionPlanner.extractTextToType(from: "Change the title to Q4 Review"), "Q4 Review")
        XCTAssertEqual(CandidateActionPlanner.extractTextToType(from: "Set the name to Budget 2027"), "Budget 2027")
        XCTAssertEqual(CandidateActionPlanner.extractTextToType(from: "Call it Flight to NYC"), "Flight to NYC")
        XCTAssertEqual(CandidateActionPlanner.extractTextToType(from: "Replace it with Final Draft"), "Final Draft")
        XCTAssertEqual(CommandRouting.route("Rename it to Team Sync"), .visual)

        // 2. CandidateActionPlanner offers replaceExisting=true with dedicated box_edit_field (NOT box_search_input!)
        let screen = ScreenContext(
            imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            cleanImageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1536,
            imageHeight: 960,
            frontmostAppName: "Calendar",
            visibleWindows: ["Calendar: December 2026"],
            focusedTextInputLabel: "New Event"
        )
        let req = DecisionRequest(goal: "Rename it to Team Sync", stepNumber: 1, maxSteps: 5, screen: screen, history: [])
        let cands = CandidateActionPlanner.buildCandidates(for: req, supportsBoxQuestion: true, installedAppNames: [])
        XCTAssertTrue(cands.contains(where: {
            $0.key == "type_goal_text" && $0.action == .typeText(text: "Team Sync\n", replaceExisting: true)
        }))
        XCTAssertTrue(cands.contains(where: {
            $0.key == "click_box_edit_and_type" && $0.visualBoxQuestionKey == "box_edit_field" && $0.replaceExistingAfterBoxClick
        }))

        // 3. OpenRouterDecisionProvider asks box_edit_field ("NOT the top search bar") and resolves replaceExisting=true
        let mockBody = #"""
        {
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.01 },
            "needs_confirmation": { "type": "noul", "noul": 0.01 },
            "next_action": { "type": "choice", "choice": "click_box_edit_and_type", "confidence": 0.94 },
            "box_edit_field": { "type": "box", "box": { "top": 0.30, "bottom": 0.50, "left": 0.30, "right": 0.50 } }
          }
        }
        """#
        let client = MockHTTPClient(responseJSON: mockBody)
        let provider = OpenRouterDecisionProvider(apiKey: "sk-test", modelName: "~typesafe/jev-latest", httpClient: client)
        let decision = try await provider.decideNextAction(request: req)
        XCTAssertEqual(decision.action, .clickAndType(x: 400, y: 400, text: "Team Sync", pressReturn: true, replaceExisting: true))
        let sentBody = String(data: client.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(sentBody.contains("\"box_edit_field\""))
        XCTAssertTrue(sentBody.contains("NOT the top search bar"))

        // 4. Native calendar_update_event decodes cleanly in Micro-Decomposer
        let updatePayload = OpenRouterTextPayloadExtractor.parseJSONPayload(
            #"{"steps":[{"kind":"native","op":"calendar_update_event","target":"New Event","title":"Team Sync","date":"2026-12-20"}]}"#
        )
        XCTAssertEqual(updatePayload?.steps, [
            .native(.nativeTool(.calendarUpdateEvent(oldTitle: "New Event", newTitle: "Team Sync", dateISO: "2026-12-20", newStartISO: nil)))
        ])

        // 5. Small-field edit verifies cleanly when focus dismisses on Return even with 0% full-screen pixel diff
        let afterCommit = ScreenContext(
            imageData: screen.imageData,
            cleanImageData: screen.cleanImageData,
            displayBounds: screen.displayBounds,
            imageWidth: 1536,
            imageHeight: 960,
            frontmostAppName: "Calendar",
            visibleWindows: ["Calendar: December 2026"],
            focusedTextInputLabel: nil
        )
        let verifier = OpenRouterActionVerifier(apiKey: "", modelName: "~typesafe/jev-latest")
        let verifyRes = await verifier.verify(
            action: .typeText(text: "Team Sync\n", replaceExisting: true),
            goal: "Rename it to Team Sync",
            stepInstruction: nil,
            before: screen,
            after: afterCommit,
            useModelVerification: false
        )
        XCTAssertTrue(verifyRes.verified, "Committing an inline rename via Return must verify even on tiny pixel diff")
    }

    func testTargetAppTrackerPrefersRegularNotesAppOverLinkedNotesUIServiceAccessory() {
        let candidates: [TargetAppTracker.RunningAppCandidate] = [
            .init(pid: 14447, canonicalName: "LinkedNotesUIService", localizedName: "LinkedNotesUIService", isRegular: false, isProhibited: false),
            .init(pid: 42766, canonicalName: "Notes", localizedName: "Notes", isRegular: true, isProhibited: false),
            .init(pid: 42771, canonicalName: "ThemeWidgetControlViewService", localizedName: "ThemeWidgetControlViewService (Notes)", isRegular: false, isProhibited: true)
        ]

        // Must strictly pick regular GUI Notes.app (42766), never the earlier accessory LinkedNotesUIService (14447)
        let resolved = TargetAppTracker.selectBestPID(
            preferredAppName: "Notes",
            candidates: candidates,
            frontmostPID: 42766,
            ownPID: 99999
        )
        XCTAssertEqual(resolved, 42766)

        // Even when Notes is NOT frontmost yet, still must pick regular Notes.app (42766)
        let resolvedBackground = TargetAppTracker.selectBestPID(
            preferredAppName: "Notes",
            candidates: candidates,
            frontmostPID: 1001,
            ownPID: 99999
        )
        XCTAssertEqual(resolvedBackground, 42766)

        // If Notes.app isn't running, substring must NOT match background accessory LinkedNotesUIService!
        let resolvedWithoutNotes = TargetAppTracker.selectBestPID(
            preferredAppName: "Notes",
            candidates: [candidates[0], candidates[2]],
            frontmostPID: 1001,
            ownPID: 99999
        )
        XCTAssertNil(resolvedWithoutNotes)
    }
}
