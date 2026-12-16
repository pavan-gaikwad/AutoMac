import AppKit
import XCTest
@testable import AutoMacCore

private actor RouteFixture: ScreenCapturing, ActionExecuting, DecisionModelProvider, CompletionSummarizing {
    nonisolated let kind = ModelProviderKind.openRouter
    nonisolated let modelName = "fixture"
    private(set) var events: [String] = []
    let error: DecisionProviderError?
    let choice: MacAction

    init(error: DecisionProviderError? = nil, choice: MacAction = .click(x: 20, y: 20)) {
        self.error = error
        self.choice = choice
    }
    func captureActiveScreen(goal: String?) async throws -> ScreenContext {
        events.append("capture")
        return ScreenContext(imageData: Data([1]), displayBounds: .zero, imageWidth: 1, imageHeight: 1,
                             frontmostAppName: "Firefox", frontmostAppBundleID: "org.mozilla.firefox")
    }
    func execute(_ action: MacAction, displayBounds: CGRect) async -> ActionExecutionResult {
        events.append(action.humanReadableSummary)
        return .init(succeeded: true, message: "OK")
    }
    func decideNextAction(request: DecisionRequest) async throws -> AgentDecision {
        events.append("decision")
        CommandTiming.current?.request(bytes: 1, retry: false)
        if let error { throw error }
        return .init(thought: "Selection", status: .done, action: choice)
    }
    func answerFromScreen(goal: String, screen: ScreenContext?, systemSnapshot: MacSystemSnapshot?, steps: [AgentStepRecord]) async -> String? {
        events.append("answer")
        return screen == nil ? nil : "A harmless fixture."
    }
}

@MainActor private final class PlayerFixture: PlayerAccess {
    let target = PlayerTarget(pid: 111, video: "fixture", window: AXUIElementCreateApplication(111))
    var current: PlayerState = .playing
    var afterRaise: PlayerState = .playing
    var visible = true
    var reachable = true
    var loseAfterPress = false
    var presses = 0
    var raises = 0
    var reads = 0
    func identify(background: Bool) -> PlayerTarget? { reachable && (background || visible) ? target : nil }
    func state(_ target: PlayerTarget) -> PlayerState {
        reads += 1
        return target == self.target && reachable ? current : .stale
    }
    func raise(_ target: PlayerTarget) async -> Bool {
        raises += 1
        current = afterRaise
        visible = true
        return true
    }
    func press(_ target: PlayerTarget, expecting: PlayerState) -> Bool {
        guard current == expecting else { return false }
        presses += 1
        current = loseAfterPress ? .stale : (current == .playing ? .paused : .playing)
        return true
    }
}

@MainActor final class NativeRoutingTests: XCTestCase {
    private func make(_ f: RouteFixture, player: PlayerFixture? = nil, config: AgentConfiguration = .init(postActionDelaySeconds: 0)) -> AgentOrchestrator {
        let app = AgentOrchestrator(screenCapture: f, actionExecutor: f, configurationProvider: { config },
                                    decisionProviderBuilder: { f }, completionSummarizerBuilder: { f })
        if let player { app.playback = YouTubePlayback(access: player) }
        return app
    }
    private func finish(_ app: AgentOrchestrator) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while app.phase.isActive {
            if ContinuousClock.now > deadline { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    // @covers LOW_LATENCY.routing
    func testFreshNativeAnswersAndSystemShortcut() async throws {
        let f = RouteFixture()
        let app = make(f)
        var version = 0
        app.stateAnswer = { _ in version += 1; return "Answer \(version)" }
        for command in ["Which app is in front?", "What apps are currently open?", "What version of macOS am I running?"] {
            let trace = CommandTiming(.typed)
            app.run(goal: command, trace: trace)
            try await finish(app)
            XCTAssertEqual(app.lastSpokenMessage, "Answer \(version)")
            XCTAssertTrue(trace.report.route.contains("local"))
        }
        XCTAssertEqual(version, 3)
        app.run(goal: "Set volume to 40 percent")
        try await finish(app)
        let events = await f.events
        XCTAssertEqual(events, [MacAction.shortcut(.systemControl(operation: .volumeSet, value: 40)).humanReadableSummary])
        for command in ["Set volume to 101%", "Don't set volume to 20", "Set volume to 10 for this video"] {
            if case .run = CommandRouting.local(command).command { XCTFail(command) }
        }
    }

    func testDirectChoiceGoesStraightToVisualAndSeparatesRequestRole() async throws {
        let f = RouteFixture()
        let app = make(f)
        let trace = CommandTiming(.typed)
        app.run(goal: "Click the blue button", trace: trace)
        try await finish(app)
        let events = await f.events
        XCTAssertEqual(events, ["capture", "decision", MacAction.click(x: 20, y: 20).humanReadableSummary])
        XCTAssertEqual(trace.report.requestsByRole, [.decision: 1])
        XCTAssertFalse(trace.report.details.contains("blue"))
        XCTAssertEqual(app.lastSpokenMessage, "Done.")
    }

    func testScreenAnswerUsesOnlyFreshFrameAndAnswerModel() async throws {
        let f = RouteFixture()
        let app = make(f)
        app.run(goal: "Summarize this screen")
        try await finish(app)
        let events = await f.events
        XCTAssertEqual(events, ["capture", "answer"])
        XCTAssertEqual(app.lastSpokenMessage, "A harmless fixture.")
    }

    func testRefusalAndMissingAnswerDoNotTriggerAlternateAction() async throws {
        let f = RouteFixture(choice: .fail(reason: "Declined"))
        let app = make(f)
        app.run(goal: "Select this item")
        try await finish(app)
        let events = await f.events
        XCTAssertEqual(events, ["capture", "decision"])
        let noService = AgentOrchestrator(screenCapture: f, actionExecutor: f, configurationProvider: { .init() }, decisionProviderBuilder: { f })
        noService.run(goal: "Describe this screen")
        try await finish(noService)
        guard case .failed = noService.phase else { return XCTFail("Missing answer should be explicit") }
    }

    func testMixedSearchRetainsBrowserAndSummary() {
        let route = CommandRouting.local("Open Firefox and search GitHub for Swift and open the first result and summarize it")
        XCTAssertTrue(route.summarize)
        guard case .run(.navigate(let url, let browser, true), let followUp?) = route.command else { return XCTFail("Lost search") }
        XCTAssertEqual(browser, AppTarget.browser("Firefox"))
        XCTAssertFalse(followUp.isEmpty)
        XCTAssertEqual(url, "https://github.com/search?q=Swift")
        XCTAssertEqual(CommandRouting.route("Play a video on YouTube"), .fastOS)
        XCTAssertEqual(CommandRouting.route("Click the blue icon"), .visual)
    }

    func testMixedRequestRunsNavigationOnceThenDecisionAndFreshSummary() async throws {
        let f = RouteFixture()
        let app = make(f)
        app.makeDestinationReader = { { _ in .ready } }
        app.frontBundle = { "org.mozilla.firefox" }
        app.run(goal: "Open Firefox and search GitHub for Swift and open the first result and summarize it")
        try await finish(app)
        let events = await f.events
        XCTAssertEqual(events.filter { $0.contains("github.com") }.count, 1)
        XCTAssertEqual(events.filter { $0 == "decision" }.count, 1)
        XCTAssertEqual(Array(events.suffix(2)), ["capture", "answer"])
        XCTAssertEqual(app.lastSpokenMessage, "A harmless fixture.")
    }

    // @covers LOW_LATENCY.player
    func testPlayThenPauseAfterFocusMovesAndResumeWithoutTogglingTwice() async throws {
        let f = RouteFixture()
        let player = PlayerFixture()
        let app = make(f, player: player)
        app.run(goal: "Play a video on YouTube")
        try await finish(app)
        let prior = await f.events
        player.visible = false
        for goal in ["Pause it", "Pause the video", "Resume it", "Resume it"] {
            let trace = CommandTiming(.typed)
            app.run(goal: goal, trace: trace)
            try await finish(app)
            XCTAssertEqual(app.steps.first?.verified, true)
            XCTAssertTrue(trace.report.route.contains("media"))
            XCTAssertEqual(app.lastSpokenMessage, "Done.")
        }
        let after = await f.events
        XCTAssertEqual(after, prior)
        XCTAssertEqual(player.presses, 2)
        XCTAssertEqual(player.raises, 0)
        XCTAssertEqual(player.current, .playing)
    }

    func testRaiseOnlyWhenControlHiddenAndFallsBackWhenStale() async throws {
        for after: PlayerState in [.playing, .paused] {
            let player = PlayerFixture()
            player.visible = false
            player.current = .hidden
            player.afterRaise = after
            let f = RouteFixture()
            let app = make(f, player: player)
            app.run(goal: "Pause YouTube in Firefox")
            try await finish(app)
            XCTAssertEqual(player.raises, 1)
            XCTAssertEqual(player.presses, after == .playing ? 1 : 0)
            XCTAssertEqual(app.steps.first?.verified, true)
            let events = await f.events
            XCTAssertTrue(events.isEmpty)
        }
    }

    func testFailedNativePlaybackFallsBackToDecisionModel() async throws {
        let f = RouteFixture()
        let player = PlayerFixture()
        player.reachable = false
        let app = make(f, player: player)
        app.run(goal: "Pause it")
        try await finish(app)
        let events = await f.events
        XCTAssertTrue(events.contains("capture"))
        XCTAssertTrue(events.contains("decision"))
    }

    func testApprovalBeforeAnyFocusChange() async throws {
        let f = RouteFixture()
        let player = PlayerFixture()
        player.current = .hidden
        let app = make(f, player: player, config: .init(confirmEveryAction: true))
        app.run(goal: "Pause YouTube")
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if case .awaitingConfirmation = app.phase { break }
            await Task.yield()
        }
        app.denyPendingAction()
        try await finish(app)
        XCTAssertEqual(player.reads + player.presses + player.raises, 0)
        XCTAssertEqual(app.steps.first?.status, .denied)
    }

    func testPlayerIdentityAndExactGrammar() {
        XCTAssertEqual(FirefoxPlayerAccess.videoID(URL(string:"https://www.youtube.com/watch?v=test&t=20")!), "test")
        for raw in ["https://example.org/watch?v=test", "https://youtube.com.example.org/watch?v=test",
                    "https://youtube.com/watch?v=one&v=two", "https://youtube.com/results?search_query=test"] {
            XCTAssertNil(FirefoxPlayerAccess.videoID(URL(string:raw)!))
        }
        XCTAssertEqual(FirefoxPlayerAccess.buttonState("Pause (k)"), .playing)
        XCTAssertEqual(FirefoxPlayerAccess.buttonState("Play (k)"), .paused)
        XCTAssertNil(FirefoxPlayerAccess.buttonState("Play next"))
        XCTAssertEqual(YouTubeIntent.parse("Pause YouTube in Chrome")?.browserName, "Chrome")
        XCTAssertEqual(YouTubeIntent.parse("Pause it")?.pause, true)
        for phrase in ["Don't pause it", "Pause it and close the tab", "What does pause mean?"] {
            XCTAssertNil(YouTubeIntent.parse(phrase))
            if case .run = CommandRouting.local(phrase).command { XCTFail(phrase) }
        }
        let request = DecisionRequest(goal: "Pause YouTube", stepNumber: 1, maxSteps: 3,
                                      screen: .init(imageData: Data(), displayBounds: .zero, imageWidth: 1, imageHeight: 1),
                                      history: [])
        XCTAssertFalse(CandidateActionPlanner.buildCandidates(for: request, supportsBoxQuestion: true, installedAppNames: [])
            .contains { $0.key.hasPrefix("sys_music") })
    }
}
