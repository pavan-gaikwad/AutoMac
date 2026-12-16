import CoreGraphics
import Foundation
import XCTest
@testable import AutoMacCore

private final class GestureMockHTTPClient: HTTPClientProtocol, @unchecked Sendable {
    var lastRequest: URLRequest?
    var requestCount = 0
    var responseData: Data

    init(responseJSON: String) {
        self.responseData = Data(responseJSON.utf8)
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requestCount += 1
        lastRequest = request
        let url = request.url ?? URL(string: "https://example.com")!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (responseData, response)
    }
}

final class MacGesturesTests: XCTestCase {
    private func makeScreen(
        app: String = "Safari",
        windowTitle: String = "Safari: YouTube - MKBHD",
        elements: [UIElementTarget] = []
    ) -> ScreenContext {
        ScreenContext(
            imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            mimeType: "image/jpeg",
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            imageWidth: 1440,
            imageHeight: 900,
            frontmostAppName: app,
            visibleWindows: [windowTitle],
            uiElements: elements
        )
    }

    func testVideoFullScreenRoutesToVisualAndResolvesDoubleClickOnVideoPlayer() async throws {
        // Must NOT be hijacked into app window fullscreen (Ctrl+Cmd+F)
        let local = LocalCommand.parse(
            "Make the video full screen",
            resolve: { _ in nil },
            handler: { _ in nil }
        )
        XCTAssertEqual(local, .fallback)
        XCTAssertEqual(CommandRouting.route("Make the video full screen"), .visual)
        XCTAssertEqual(CommandRouting.route("Put the YouTube video in fullscreen"), .visual)

        let req = DecisionRequest(
            goal: "Make the video full screen",
            stepNumber: 1,
            maxSteps: 6,
            screen: makeScreen(),
            history: []
        )
        let candidates = CandidateActionPlanner.buildCandidates(for: req, supportsBoxQuestion: true, installedAppNames: [])
        let keys = Set(candidates.map(\.key))
        XCTAssertTrue(keys.contains("double_click_box_primary"))
        XCTAssertTrue(keys.contains("press_f_fullscreen"))
        XCTAssertTrue(keys.contains("hover_box_primary"))
        XCTAssertTrue(keys.contains("click_box_primary"))
        XCTAssertFalse(keys.contains("window_fullscreen"), "Video fullscreen should prioritize video player double-click/f, not app window fullscreen")

        let mockBody = #"""
        {
          "id": "gen-vid-fs",
          "model": "typesafe/jev-1.14",
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.02 },
            "needs_confirmation": { "type": "noul", "noul": 0.01 },
            "next_action": { "type": "choice", "choice": "double_click_box_primary", "confidence": 0.94 },
            "box_double_click_target": { "type": "box", "box": { "top": 0.15, "bottom": 0.75, "left": 0.05, "right": 0.65 } }
          }
        }
        """#
        let client = GestureMockHTTPClient(responseJSON: mockBody)
        let provider = OpenRouterDecisionProvider(apiKey: "sk-or-test", modelName: "~typesafe/jev-latest", httpClient: client)

        let decision = try await provider.decideNextAction(request: req)
        XCTAssertEqual(decision.action, .click(x: 350, y: 450, button: .left, clickCount: 2))
        let sentBody = String(data: client.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(sentBody.contains("\"box_double_click_target\""))
    }

    func testExplicitRightClickDoubleClickTripleClickCmdClickAndHoverResolveCleanly() async throws {
        let sampleEl = UIElementTarget(
            index: 1,
            role: "AXLink",
            label: "Quarterly Report.pdf",
            normalizedCenter: NormalizedPoint(x: 420, y: 310),
            source: .accessibilityNative
        )

        // 1. Right-click
        let rightReq = DecisionRequest(
            goal: "Right click on Quarterly Report.pdf",
            stepNumber: 1,
            maxSteps: 5,
            screen: makeScreen(app: "Finder", windowTitle: "Finder: Documents", elements: [sampleEl]),
            history: []
        )
        let rightCandidates = CandidateActionPlanner.buildCandidates(for: rightReq, supportsBoxQuestion: true, installedAppNames: [])
        XCTAssertTrue(rightCandidates.contains(where: { $0.key == "right_click_box_primary" }))
        XCTAssertTrue(rightCandidates.contains(where: {
            $0.key == "right_click_ui_1" && $0.action == .click(x: 420, y: 310, button: .right, clickCount: 1)
        }))
        XCTAssertEqual(CommandRouting.route("Right click on Quarterly Report.pdf"), .visual)

        let rightMock = #"""
        {
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.01 },
            "needs_confirmation": { "type": "noul", "noul": 0.01 },
            "next_action": { "type": "choice", "choice": "right_click_box_primary", "confidence": 0.95 },
            "box_primary_target": { "type": "box", "box": { "top": 0.25, "bottom": 0.35, "left": 0.30, "right": 0.50 } }
          }
        }
        """#
        let rightDecision = try await OpenRouterDecisionProvider(
            apiKey: "sk-or-test",
            modelName: "~typesafe/jev-latest",
            httpClient: GestureMockHTTPClient(responseJSON: rightMock)
        ).decideNextAction(request: rightReq)
        XCTAssertEqual(rightDecision.action, .click(x: 400, y: 300, button: .right, clickCount: 1))

        // 2. Command-click (open link in new tab)
        let cmdReq = DecisionRequest(
            goal: "Open the first article in a new tab",
            stepNumber: 1,
            maxSteps: 5,
            screen: makeScreen(app: "Safari", windowTitle: "Safari: Hacker News"),
            history: []
        )
        XCTAssertEqual(CommandRouting.route(cmdReq.goal), .visual)
        let cmdMock = #"""
        {
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.01 },
            "needs_confirmation": { "type": "noul", "noul": 0.01 },
            "next_action": { "type": "choice", "choice": "cmd_click_box_primary", "confidence": 0.91 },
            "box_primary_target": { "type": "box", "box": { "top": 0.20, "bottom": 0.28, "left": 0.10, "right": 0.50 } }
          }
        }
        """#
        let cmdDecision = try await OpenRouterDecisionProvider(
            apiKey: "sk-or-test",
            modelName: "~typesafe/jev-latest",
            httpClient: GestureMockHTTPClient(responseJSON: cmdMock)
        ).decideNextAction(request: cmdReq)
        XCTAssertEqual(cmdDecision.action, .click(x: 300, y: 240, button: .left, clickCount: 1, modifiers: [.command]))

        // 3. Hover
        let hoverReq = DecisionRequest(
            goal: "Hover over the video player to show controls",
            stepNumber: 1,
            maxSteps: 5,
            screen: makeScreen(),
            history: []
        )
        let hoverMock = #"""
        {
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.01 },
            "needs_confirmation": { "type": "noul", "noul": 0.01 },
            "next_action": { "type": "choice", "choice": "hover_box_primary", "confidence": 0.90 },
            "box_primary_target": { "type": "box", "box": { "top": 0.20, "bottom": 0.60, "left": 0.10, "right": 0.70 } }
          }
        }
        """#
        let hoverDecision = try await OpenRouterDecisionProvider(
            apiKey: "sk-or-test",
            modelName: "~typesafe/jev-latest",
            httpClient: GestureMockHTTPClient(responseJSON: hoverMock)
        ).decideNextAction(request: hoverReq)
        XCTAssertEqual(hoverDecision.action, .move(x: 400, y: 400))

        // 4. Triple-click
        let tripleReq = DecisionRequest(
            goal: "Triple click the opening paragraph",
            stepNumber: 1,
            maxSteps: 5,
            screen: makeScreen(app: "Notes", windowTitle: "Notes"),
            history: []
        )
        let tripleMock = #"""
        {
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.01 },
            "needs_confirmation": { "type": "noul", "noul": 0.01 },
            "next_action": { "type": "choice", "choice": "triple_click_box_primary", "confidence": 0.93 },
            "box_primary_target": { "type": "box", "box": { "top": 0.30, "bottom": 0.40, "left": 0.20, "right": 0.60 } }
          }
        }
        """#
        let tripleDecision = try await OpenRouterDecisionProvider(
            apiKey: "sk-or-test",
            modelName: "~typesafe/jev-latest",
            httpClient: GestureMockHTTPClient(responseJSON: tripleMock)
        ).decideNextAction(request: tripleReq)
        XCTAssertEqual(tripleDecision.action, .click(x: 400, y: 350, button: .left, clickCount: 3))
    }

    func testDragGestureAsksForDestinationBoxAndResolvesDragAction() async throws {
        let req = DecisionRequest(
            goal: "Drag report.pdf into the Archive folder",
            stepNumber: 1,
            maxSteps: 5,
            screen: makeScreen(app: "Finder", windowTitle: "Finder: Documents"),
            history: []
        )
        XCTAssertEqual(CommandRouting.route(req.goal), .visual)

        let mockBody = #"""
        {
          "answers": {
            "goal_complete": { "type": "noul", "noul": 0.02 },
            "needs_confirmation": { "type": "noul", "noul": 0.01 },
            "next_action": { "type": "choice", "choice": "drag_box_to_box", "confidence": 0.92 },
            "box_primary_target": { "type": "box", "box": { "top": 0.20, "bottom": 0.30, "left": 0.15, "right": 0.25 } },
            "box_drag_destination": { "type": "box", "box": { "top": 0.50, "bottom": 0.60, "left": 0.65, "right": 0.75 } }
          }
        }
        """#
        let client = GestureMockHTTPClient(responseJSON: mockBody)
        let provider = OpenRouterDecisionProvider(apiKey: "sk-or-test", modelName: "~typesafe/jev-latest", httpClient: client)

        let decision = try await provider.decideNextAction(request: req)
        XCTAssertEqual(decision.action, .drag(fromX: 200, fromY: 250, toX: 700, toY: 550))
        let sentBody = String(data: client.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(sentBody.contains("\"box_drag_destination\""))
    }

    func testFinderContextOffersDoubleClickAndAntiStutterAllowsDifferentClickGesture() {
        let reportEl = UIElementTarget(
            index: 1,
            role: "AXRow",
            label: "Budget.xlsx",
            normalizedCenter: NormalizedPoint(x: 320, y: 240),
            source: .accessibilityNative
        )
        // Two prior single-clicks at (320, 240) should prune single-click, NOT explicit double-click
        let history = [
            AgentStepRecord(stepNumber: 1, thought: "Click", action: .click(x: 320, y: 240), status: .succeeded, result: ActionExecutionResult(succeeded: true, message: "OK")),
            AgentStepRecord(stepNumber: 2, thought: "Click again", action: .click(x: 322, y: 241), status: .succeeded, result: ActionExecutionResult(succeeded: true, message: "OK"))
        ]
        let req = DecisionRequest(
            goal: "Double click Budget.xlsx to open it",
            stepNumber: 3,
            maxSteps: 6,
            screen: makeScreen(app: "Finder", windowTitle: "Finder: Documents", elements: [reportEl]),
            history: history
        )
        let candidates = CandidateActionPlanner.buildCandidates(for: req, supportsBoxQuestion: true, installedAppNames: [])
        XCTAssertTrue(candidates.contains(where: { $0.key == "double_click_ui_1" && $0.action == .click(x: 320, y: 240, button: .left, clickCount: 2) }))
        XCTAssertTrue(candidates.contains(where: { $0.key == "double_click_box_primary" }))
    }

    func testLocalCommandParsesStandardMacGesturesWithoutBreakingFinderFolderCommands() {
        let parse: (String) -> LocalCommand = { phrase in
            LocalCommand.parse(phrase, resolve: { _ in nil }, handler: { _ in nil })
        }

        XCTAssertEqual(parse("Mission Control"), .run(.gesture(.missionControl)))
        XCTAssertEqual(parse("Open Mission Control"), .run(.gesture(.missionControl)))
        XCTAssertEqual(parse("App Expose"), .run(.gesture(.appExpose)))
        XCTAssertEqual(parse("Show desktop"), .run(.gesture(.showDesktop)))
        XCTAssertEqual(parse("Show Desktop in Finder"), .run(.openFolder(folder: "Desktop")))
        XCTAssertEqual(parse("Open Desktop"), .run(.openFolder(folder: "Desktop")))

        XCTAssertEqual(parse("Switch space left"), .run(.gesture(.spaceLeft)))
        XCTAssertEqual(parse("Next desktop"), .run(.gesture(.spaceRight)))
        XCTAssertEqual(parse("Switch app"), .run(.gesture(.switchApp)))
        XCTAssertEqual(parse("Next window"), .run(.gesture(.cycleWindow)))

        XCTAssertEqual(parse("Zoom in"), .run(.gesture(.zoomIn)))
        XCTAssertEqual(parse("Pinch to zoom out"), .run(.gesture(.zoomOut)))
        XCTAssertEqual(parse("Reset zoom"), .run(.gesture(.zoomReset)))

        XCTAssertEqual(parse("Scroll down"), .run(.gesture(.scrollDown)))
        XCTAssertEqual(parse("Scroll up"), .run(.gesture(.scrollUp)))
        XCTAssertEqual(parse("Scroll left"), .run(.gesture(.scrollLeft)))
        XCTAssertEqual(parse("Scroll right"), .run(.gesture(.scrollRight)))
        XCTAssertEqual(parse("Page down"), .run(.gesture(.pageDown)))
        XCTAssertEqual(parse("Scroll to the top"), .run(.gesture(.scrollToTop)))
        XCTAssertEqual(parse("Scroll to bottom"), .run(.gesture(.scrollToBottom)))

        XCTAssertEqual(parse("Copy that"), .run(.gesture(.copy)))
        XCTAssertEqual(parse("Paste"), .run(.gesture(.paste)))
        XCTAssertEqual(parse("Undo"), .run(.gesture(.undo)))
        XCTAssertEqual(parse("Redo"), .run(.gesture(.redo)))
        XCTAssertEqual(parse("Select all"), .run(.gesture(.selectAll)))
        XCTAssertEqual(parse("Save file"), .run(.gesture(.save)))
        XCTAssertEqual(parse("Quick Look"), .run(.gesture(.quickLook)))
        XCTAssertEqual(parse("Look up"), .run(.gesture(.lookUp)))
        XCTAssertEqual(parse("Take a screenshot"), .run(.gesture(.screenshotFull)))
        XCTAssertEqual(parse("Swipe back"), .run(.browserTab(operation: .back)))
        XCTAssertEqual(parse("Swipe forward"), .run(.browserTab(operation: .forward)))
        XCTAssertEqual(parse("Make this window full screen"), .run(.windowControl(operation: .fullscreen)))
        XCTAssertEqual(parse("Exit video full screen"), .run(.gesture(.exitFullScreen)))
        XCTAssertEqual(parse("Open Spotlight"), .run(.systemControl(operation: .spotlight)))
        XCTAssertEqual(parse("Lock my Mac"), .run(.systemControl(operation: .lockScreen)))
    }

    func testMacActionModifierClickCodableAndCursorCues() throws {
        let cmdClickJSON = #"{"type":"cmd_click","x":120,"y":340}"#
        let decoded = try JSONDecoder().decode(MacAction.self, from: Data(cmdClickJSON.utf8))
        XCTAssertEqual(decoded, .click(x: 120, y: 340, button: .left, clickCount: 1, modifiers: [.command]))

        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        XCTAssertEqual(decoded.cursorCue(in: bounds)?.label, "Command+Click")
        XCTAssertEqual(MacAction.click(x: 10, y: 10, clickCount: 3).cursorCue(in: bounds)?.label, "Triple-click")
        XCTAssertEqual(MacAction.scroll(x: 500, y: 500, deltaX: -8, deltaY: 0).cursorCue(in: bounds)?.label, "Scroll →")
        XCTAssertEqual(MacAction.scroll(x: 500, y: 500, deltaX: 8, deltaY: 0).cursorCue(in: bounds)?.label, "Scroll ←")
    }

    func testActionVerifierAcceptsHoverAndCopyWithoutPixelDiff() async {
        let same = makeScreen()
        let verifier = OpenRouterActionVerifier(apiKey: "", modelName: "~typesafe/jev-latest")

        let hoverRes = await verifier.verify(
            action: .move(x: 500, y: 500),
            goal: "Hover over video",
            stepInstruction: nil,
            before: same,
            after: same,
            useModelVerification: false
        )
        XCTAssertTrue(hoverRes.verified)

        let copyRes = await verifier.verify(
            action: .shortcut(.gesture(.copy)),
            goal: "Copy that",
            stepInstruction: nil,
            before: same,
            after: same,
            useModelVerification: false
        )
        XCTAssertTrue(copyRes.verified)
        XCTAssertTrue(copyRes.goalAchieved)
    }
}
