import XCTest
import AppKit
@testable import AutoMacCore

private struct NoCapture: ScreenCapturing {
    func captureActiveScreen(goal: String?) async throws -> ScreenContext {
        XCTFail("Local app execution must not capture")
        throw ScreenCaptureError.noDisplayFound
    }
}

private actor TestExecutor: ActionExecuting {
    var actions: [MacAction] = []
    var pending: CheckedContinuation<Void, Never>?
    let delayFirst: Bool
    init(delayFirst: Bool = false) { self.delayFirst = delayFirst }
    func resume() { pending?.resume(); pending = nil }
    func execute(_ action: MacAction, displayBounds: CGRect) async -> ActionExecutionResult {
        actions.append(action)
        if delayFirst && actions.count == 1 {
            await withCheckedContinuation { pending = $0 }
        }
        return .init(succeeded: true, message: "OK")
    }
}

@MainActor
final class LowLatencyTests: XCTestCase {
    private func parse(_ text: String) -> LocalCommand {
        LocalCommand.parse(text, resolve: AppTarget.browser, handler: { _ in AppTarget.browser("Chrome") })
    }

    // @covers LOW_LATENCY.commit
    func testFinalOnEitherSideOfReleaseCommitsOnce() {
        for early in [true, false] {
            var gate = SpeechCommitGate()
            gate.ready()
            XCTAssertNil(gate.update("Open", final: false))
            if early {
                XCTAssertNil(gate.update("Open Safari", final: true))
                XCTAssertEqual(gate.stop(), .submit("Open Safari"))
            } else {
                XCTAssertNil(gate.stop())
                XCTAssertEqual(gate.update("Open Safari", final: true), .submit("Open Safari"))
            }
            XCTAssertNil(gate.stop())
            XCTAssertNil(gate.resolve())
            XCTAssertNil(gate.update("Open Chrome", final: true))
        }
    }

    func testStartupSilenceTimeoutAndIncompleteCorrection() {
        var gate = SpeechCommitGate()
        XCTAssertEqual(gate.stop(), .empty)
        gate.ready()
        XCTAssertNil(gate.update("Open Safari", final: true))
        for (text, expected) in [
            ("", SpeechCommitGate.Outcome.empty),
            ("Close this tab", .submit("Close this tab")),
            ("Open Safari actually", .review("Open Safari actually")),
            ("Send the message and", .review("Send the message and"))
        ] {
            var gate = SpeechCommitGate()
            gate.ready()
            XCTAssertNil(gate.update(text, final: false))
            XCTAssertNil(gate.stop())
            XCTAssertEqual(gate.resolve(), expected)
            XCTAssertNil(gate.update("Late", final: true))
        }
        gate = SpeechCommitGate()
        gate.ready()
        XCTAssertNil(gate.update("Open Safari actually", final: true))
        XCTAssertEqual(gate.stop(), .review("Open Safari actually"))
    }

    // @covers LOW_LATENCY.local
    func testExactRoutingAndExplicitBrowser() throws {
        let safari = try XCTUnwrap(AppTarget.browser("safari"))
        let chrome = try XCTUnwrap(AppTarget.browser("Chrome"))
        XCTAssertEqual(parse("Open the browser"), .run(.activate(chrome)))
        XCTAssertEqual(parse("Open Safari actually Chrome search for trains"), .run(.navigate(url: "https://www.google.com/search?q=trains", browser: chrome, search: true)))
        XCTAssertEqual(parse("Open Safari."), .run(.activate(safari)))
        XCTAssertEqual(parse("Please switch to Chrome"), .run(.activate(chrome)))
        XCTAssertEqual(parse("Open Safari, actually Chrome"), .run(.activate(chrome)))
        XCTAssertEqual(parse("Open Safari and go to example.com"), .run(.navigate(url: "https://example.com", browser: safari, search: false)))
        XCTAssertEqual(parse("Visit https://example.org/path?q=test#section"), .run(.navigate(url: "https://example.org/path?q=test#section", browser: chrome, search: false)))
        guard case .run(.navigate(let raw, let target, true), let followUp) = parse("Open Safari and search YouTube for C++ & café #2 and play the first video") else {
            return XCTFail("Did not resolve the full command")
        }
        XCTAssertEqual(target, safari)
        XCTAssertNotNil(followUp)
        XCTAssertTrue(raw.contains("%2B%2B%20%26"))
        XCTAssertEqual(URLComponents(string: raw)?.queryItems?.first?.value, "C++ & café #2")
        XCTAssertEqual(parse("Open Safari, actually Chrome, search YouTube for trains"),
                       .run(.navigate(url: "https://www.youtube.com/results?search_query=trains", browser: chrome, search: true)))
    }

    func testNoGuessedActionFromUnsupportedInput() {
        for text in ["How do I open Safari?", "Do not open Safari", "Type open Safari", "Open Safari in a private window",
                     "Open Chrome using profile Work", "Open Safari or Chrome", "Open https://user@example.com",
                     "Open file:///tmp/file", "Open example..com", "Open https://example.com then send",
                     "Open Safari and search YouTube for cats and close my tab", "Open Chrome and search Google for words in Safari",
                     "Open Safari, actually", "Open Safari and open the current tab", "Open Safari?"] {
            if case .run = parse(text) { XCTFail("Unsafe local match for \(text)") }
        }
        XCTAssertEqual(parse("Open Safari, never mind"), .cancel)
        XCTAssertEqual(parse("Open Safari and search YouTube for jazz").isNavigation, true)
    }

    func testPreCancelledNativeExecutorDoesNotDispatch() async {
        let trace = CommandTiming(.typed)
        let task = Task { @MainActor in
            await CommandTiming.$current.withValue(trace) {
                await MacActionExecutor().execute(.wait(seconds: 0.1), displayBounds: .zero)
            }
        }
        task.cancel()
        let result = await task.value
        XCTAssertFalse(result.succeeded)
        XCTAssertNil(trace.report.marks[.dispatch])
    }

    // @covers LOW_LATENCY.timing
    func testSignedTimingAndBoundedPrivateReport() {
        let trace = CommandTiming(.pushToTalk)
        trace.mark(.effect, at: 100)
        trace.mark(.effect, at: 999)
        trace.mark(.release, at: 400)
        trace.mark(.hud, at: 450)
        trace.mark(.completed)
        trace.request(bytes: 32, retry: true)
        trace.received(48)
        trace.captured()
        for _ in 0..<500 { trace.begin(.focus)() }
        let report = trace.report
        XCTAssertEqual(report.offset(.effect), -300)
        XCTAssertNil(report.offset(.playback))
        XCTAssertEqual(report.spans.count, 400)
        XCTAssertEqual(report.bytes, 80)
        XCTAssertEqual(report.retries, 1)
        XCTAssertEqual(report.captures, 1)
        XCTAssertTrue(report.cohort([report]).contains("-300/-300"))
    }

    private func agent(_ executor: TestExecutor, confirm: Bool = false, speak: @escaping @MainActor (String) -> Void = { _ in }) -> AgentOrchestrator {
        AgentOrchestrator(screenCapture: NoCapture(), actionExecutor: executor,
            configurationProvider: { AgentConfiguration(confirmEveryAction: confirm, postActionDelaySeconds: 0) },
            decisionProviderBuilder: { XCTFail("Provider constructed"); throw DecisionProviderError.missingAPIKey(.openRouter) },
            actionVerifierBuilder: { XCTFail("Verifier constructed"); return nil }, onSpeak: speak)
    }

    private func waitFor(_ condition: () async -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(2)
        while !(await condition()) {
            if ContinuousClock.now > limit { throw CancellationError() }
            await Task.yield()
        }
    }

    func testLocalActionWithoutProviderUsesOneVerifiedStep() async throws {
        let executor = TestExecutor()
        var spoken: [String] = []
        let app = agent(executor) { spoken.append($0) }
        let trace = CommandTiming(.typed)
        app.run(goal: "Open Safari", trace: trace)
        try await waitFor { !app.phase.isActive }
        XCTAssertEqual(app.steps.first?.verified, true)
        XCTAssertEqual(spoken, ["Done."])
        let actions = await executor.actions
        XCTAssertEqual(actions, [.shortcut(.activate(try XCTUnwrap(AppTarget.browser("Safari"))))])
        XCTAssertEqual(trace.report.outcome, "completed")
        XCTAssertEqual(trace.report.requests + trace.report.captures, 0)
        XCTAssertFalse(trace.report.details.contains("Safari"))
    }

    func testStaleApprovalAndDenialCannotDispatch() async throws {
        let executor = TestExecutor()
        let app = agent(executor, confirm: true)
        let old = CommandTiming(.typed)
        app.run(goal: "Open Safari", trace: old)
        try await waitFor { if case .awaitingConfirmation = app.phase { return true }; return false }
        let current = CommandTiming(.typed)
        app.run(goal: "Open Safari", trace: current)
        try await waitFor { if case .awaitingConfirmation = app.phase { return true }; return false }
        app.approvePendingAction(for: old.id)
        app.denyPendingAction(for: current.id)
        try await waitFor { !app.phase.isActive }
        let actions = await executor.actions
        XCTAssertTrue(actions.isEmpty)
        XCTAssertEqual(current.report.outcome, "denied")
        XCTAssertNil(current.report.marks[.effect])
        XCTAssertTrue(current.report.spans.contains { $0.stage == .approval })
    }

    func testApprovalIsHonoredAndRoutingSettingsPersist() async throws {
        let name = "AutoMac.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = SettingsStore(defaults: defaults)
        XCTAssertTrue(settings.localRouting)
        XCTAssertTrue(settings.adaptiveDestinations)
        settings.adaptiveDestinations = false
        settings.localRouting = false
        let reopened = SettingsStore(defaults: defaults)
        XCTAssertFalse(reopened.adaptiveDestinations)
        XCTAssertFalse(reopened.localRouting)
        let executor = TestExecutor()
        let app = agent(executor, confirm: true)
        app.run(goal: "Open Safari")
        try await waitFor { if case .awaitingConfirmation = app.phase { return true }; return false }
        app.approvePendingAction(for: app.runID)
        try await waitFor { !app.phase.isActive }
        let count = await executor.actions.count
        XCTAssertEqual(count, 1)
    }

    func testLocalCommandGracefullyFallsBackInsteadOfHardFailing() {
        XCTAssertEqual(parse("Open a new tab"), .run(.browserTab(operation: .new)))
        XCTAssertEqual(parse("Close this tab"), .run(.browserTab(operation: .close)))
        XCTAssertEqual(parse("Open an incognito window"), .run(.browserTab(operation: .incognito)))
        for text in [
            "Open Chrome and click the login button",
            "Open Safari and check my bookmarks",
            "Open Chrome settings",
            "Open Chrome using profile Work",
            "How do I open Safari?"
        ] {
            XCTAssertEqual(parse(text), .fallback, "Expected graceful .fallback for: \(text)")
        }
    }

    func testNavigationSucceedsGracefullyWhenAXEvidenceIsUnavailable() async throws {
        let executor = TestExecutor()
        let app = AgentOrchestrator(screenCapture: NoCapture(), actionExecutor: executor,
            configurationProvider: { .init(postActionDelaySeconds: 0) },
            decisionProviderBuilder: { XCTFail("Should not repeat visual navigation"); throw DecisionProviderError.missingAPIKey(.openRouter) })
        app.makeDestinationReader = { { _ in .unknown } }
        app.run(goal: "Open Safari and visit https://example.org/automac-latency-fixture")
        try await waitFor { !app.phase.isActive }
        let count = await executor.actions.count
        XCTAssertEqual(count, 1)
        if case .completed = app.phase { return }
        XCTFail("Accepted navigation with unavailable AX evidence should complete cleanly, got \(app.phase)")
    }

    func testCancelledExecutorCannotOverwriteNewRun() async throws {
        let executor = TestExecutor(delayFirst: true)
        var spoken: [String] = []
        let app = agent(executor) { spoken.append($0) }
        let old = CommandTiming(.typed)
        app.run(goal: "Open Safari", trace: old)
        try await waitFor { await executor.pending != nil }
        app.run(goal: "Open Safari, never mind")
        try await waitFor { !app.phase.isActive }
        await executor.resume()
        await Task.yield()
        XCTAssertEqual(old.report.outcome, "cancelled")
        XCTAssertTrue(app.steps.isEmpty)
        XCTAssertTrue(spoken.isEmpty)
        XCTAssertEqual(app.phase, .idle)
    }
}

private extension LocalCommand {
    var isNavigation: Bool {
        if case .run(.navigate, _) = self { return true }
        return false
    }
}
