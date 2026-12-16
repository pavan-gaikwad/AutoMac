import AppKit
import os
import XCTest
@testable import AutoMacCore

private actor ShortcutFixture: ActionExecuting, ScreenCapturing {
    var events: [String] = []
    func execute(_ action: MacAction, displayBounds: CGRect) async -> ActionExecutionResult {
        events.append("dispatch")
        return .init(succeeded: true, message: "Accepted")
    }
    func captureActiveScreen(goal: String?) async throws -> ScreenContext {
        XCTFail("No full capture expected")
        throw ScreenCaptureError.noDisplayFound
    }
    func captureVerificationScreen() async throws -> ScreenContext {
        events.append("frame")
        return ScreenContext(imageData: Data([1]), displayBounds: .zero, imageWidth: 1, imageHeight: 1,
                             frontmostAppBundleID: "com.apple.Safari")
    }
}

private struct DestinationHTTP: HTTPClientProtocol {
    let probability: Double
    var onResponse: @Sendable () async -> Void = {}
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let items = try XCTUnwrap(body["state"] as? [Any])
        XCTAssertEqual(items.compactMap { $0 as? [String: Any] }.filter { $0["type"] as? String == "image_url" }.count, 1)
        XCTAssertEqual(request.timeoutInterval, 8)
        await onResponse()
        return (Data("{\"answers\":{\"ready\":{\"type\":\"noul\",\"noul\":\(probability)}}}".utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
final class ShortcutExpansionTests: XCTestCase {
    private let safari = AppTarget.browser("Safari")!
    private let chrome = AppTarget.browser("Chrome")!

    private func parse(_ text: String, apps: [AppTarget] = []) -> LocalCommand {
        LocalCommand.parse(text, resolve: { name in
            AppTarget.browser(name) ?? apps.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }, handler: { _ in chrome })
    }

    // @covers LOW_LATENCY.catalog
    func testAliasesRequireTheCorrectInstallation() {
        for entry in ShortcutCatalog.apps {
            let target = AppTarget(name: entry.title, bundleID: entry.key)
            for alias in entry.names {
                XCTAssertEqual(parse("Open \(alias)", apps: [target]), .run(.activate(target)), alias)
                if case .run = parse("Open \(alias)") { XCTFail("Missing app \(alias)") }
            }
        }
        let real = AppTarget(name: "Visual Studio Code", bundleID: "com.microsoft.VSCode")
        let other = AppTarget(name: "VS Code", bundleID: "other")
        XCTAssertEqual(parse("Open VS Code", apps: [real, other]), .run(.activate(real)))
        XCTAssertTrue(MacSystemContextCollector.applicationDirectories.contains(NSHomeDirectory() + "/Applications"))
    }

    func testHelpIsSearchableAndExamplesMatchProductionParser() {
        let rows = ShortcutCatalog.examples()
        XCTAssertEqual(rows.count, Set(rows.map(\.id)).count)
        XCTAssertTrue(rows.contains { $0.matches("YT") && $0.category == "Site search" })
        XCTAssertTrue(rows.contains { $0.matches("bluetooth") && $0.local })
        XCTAssertTrue(rows.contains { $0.matches("volume") && $0.local })
        for row in rows where row.local {
            if case .state = CommandRouting.route(row.phrase) { continue }
            let result = LocalCommand.parse(row.phrase, resolve: AppTarget.installed, handler: { _ in chrome })
            guard case .run = result else { return XCTFail("Unusable help example: \(row.phrase)") }
        }
    }

    // @covers LOW_LATENCY.folder LOW_LATENCY.pane
    func testNamedLocationsAndExactEvidence() throws {
        for name in ShortcutCatalog.folders {
            for phrase in ["Open \(name)", "Open my \(name) folder", "Show \(name) in Finder"] {
                XCTAssertEqual(parse(phrase), .run(.openFolder(folder: name)), phrase)
            }
            XCTAssertTrue(DestinationEvidence.folder(name, document: ShortcutCatalog.directory(name)))
            XCTAssertFalse(DestinationEvidence.folder(name, document: URL(fileURLWithPath: "/tmp/other")))
            XCTAssertFalse(DestinationEvidence.folder(name, document: nil))
        }
        for pane in ShortcutCatalog.panes {
            for name in pane.names {
                XCTAssertEqual(parse("Go to \(name) settings"), .run(.openSettingsPane(pane: pane.key)), name)
            }
            let url = try XCTUnwrap(URL(string: MacShortcut.settingsPaneURL(for: pane.key)))
            XCTAssertEqual(url.scheme, "x-apple.systempreferences")
            XCTAssertEqual(DestinationEvidence.pane(pane.key, title: "General"), pane.key == "general")
        }
        XCTAssertTrue(DestinationEvidence.pane("bluetooth", title: "Bluetooth"))
        XCTAssertTrue(DestinationEvidence.pane("accessibility", title: "Accessibility"))
        XCTAssertEqual(parse("Open made up settings"), .fallback)
        for text in ["Open Downloads and delete old files", "Open Documents/secret", "Open Bluetooth settings and turn it off",
                     "Don't open my Downloads folder", "Show Downloads in Finder if available"] {
            if case .run = parse(text) { XCTFail(text) }
        }
    }

    // @covers LOW_LATENCY.sites
    func testSitePhrasesAndBrowserSelection() {
        for site in ShortcutCatalog.sites {
            for alias in site.names {
                let url = MacShortcut.buildSiteSearchURL(site: site.key, query: "jazz")
                let local = LocalCommand.run(.navigate(url: url, browser: chrome, search: true))
                let named = LocalCommand.run(.navigate(url: url, browser: safari, search: true))
                XCTAssertEqual(parse("Search \(alias) for jazz"), local)
                XCTAssertEqual(parse("Find jazz on \(alias)"), local)
                XCTAssertEqual(parse("Search for jazz on \(alias)"), local)
                XCTAssertEqual(parse("Search \(alias) for jazz in Safari"), named)
                XCTAssertEqual(parse("Open Safari and search \(alias) for jazz"), named)
                XCTAssertEqual(parse("Open \(alias)"), .run(.navigate(url: ShortcutCatalog.homepage(site), browser: chrome, search: false)))
            }
        }
        let app = AppTarget(name: "YouTube", bundleID: "test.app")
        XCTAssertEqual(parse("Open YouTube", apps: [app]), .run(.activate(app)))
        XCTAssertEqual(parse("Open YouTube app", apps: [app]), .run(.activate(app)))
        XCTAssertEqual(parse("Open YouTube website", apps: [app]), .run(.navigate(url: "https://www.youtube.com/", browser: chrome, search: false)))
        XCTAssertEqual(parse("Search for \"jazz on YouTube\""), .run(.navigate(url: "https://www.google.com/search?q=jazz%20on%20YouTube", browser: chrome, search: true)))
        for text in ["Search for jazz on Unknown", "Search Gmail for jazz", "Search Mail for jazz", "Search ChatGPT for jazz",
                     "Search Perplexity for jazz", "Search YouTube for jazz in Opera", "Open Safari and search YouTube for jazz in Chrome",
                     "Open YouTube in a private window", "Find jazz on YouTube and send it"] {
            if case .run = parse(text) { XCTFail(text) }
        }
    }

    // @covers LOW_LATENCY.destination
    func testNavigationEqualityAndReadiness() throws {
        let expected = URL(string: "https://example.com")!
        for value in ["https://example.com/", "HTTPS://EXAMPLE.COM:443/", "https://www.example.com/", "https://example.com/home"] {
            XCTAssertTrue(DestinationEvidence.equivalent(expected, URL(string: value)!, search: false), value)
        }
        for value in ["http://example.com/", "https://example.com:8080", "https://different.example.com",
                      "https://someone@example.com/"] {
            XCTAssertFalse(DestinationEvidence.equivalent(expected, URL(string: value)!, search: false), value)
        }
        // Common real-world redirects and search tracking parameters should match cleanly!
        XCTAssertTrue(DestinationEvidence.equivalent(URL(string: "https://gmail.com/")!, URL(string: "https://mail.google.com/mail/u/0/#inbox")!, search: false))
        XCTAssertTrue(DestinationEvidence.equivalent(URL(string: "https://www.google.com/search?q=trains")!,
                                                     URL(string: "https://www.google.com/search?q=trains&oq=trains&sourceid=chrome")!, search: true))
        XCTAssertTrue(DestinationEvidence.equivalent(URL(string:"https://example.com/?z=1&q=a%20b")!,
                                                    URL(string:"https://example.com/?q=a+b&z=1")!, search: true))
        XCTAssertFalse(DestinationEvidence.equivalent(URL(string:"https://example.com/?q=C%2B%2B")!,
                                                     URL(string:"https://example.com/?q=C++")!, search: true))
        let query = "C++ & café / ☕️"
        for site in ShortcutCatalog.sites {
            let url = try XCTUnwrap(URL(string: MacShortcut.buildSiteSearchURL(site: site.key, query: query)))
            XCTAssertEqual(DestinationEvidence.query(url), query)
            func page(_ title: String, _ loaded: Bool?, webURL: URL? = nil) -> DestinationEvidence.State {
                DestinationEvidence.page(expected: url, search: true, document: url, webURL: webURL, title: title, loaded: loaded)
            }
            XCTAssertEqual(page(query, true), .ready)
            XCTAssertEqual(page("Loading", false), .waiting)
            XCTAssertEqual(page("Sign in for \(query)", true), .waiting)
            XCTAssertEqual(page(query, nil), .ready)
        }
    }

    private func agent(_ fixture: ShortcutFixture, config: AgentConfiguration = .init(),
                       probability: Double? = nil, onResponse: @escaping @Sendable () async -> Void = {},
                       read: @escaping AgentOrchestrator.DestinationReader) -> AgentOrchestrator {
        let app = AgentOrchestrator(screenCapture: fixture, actionExecutor: fixture,
            configurationProvider: { config },
            decisionProviderBuilder: { XCTFail("Unexpected vision action"); throw CancellationError() },
            actionVerifierBuilder: {
                guard let probability else { XCTFail("Unexpected verifier"); return nil }
                return OpenRouterActionVerifier(apiKey: "fixture", modelName: "fixture", httpClient: DestinationHTTP(probability: probability, onResponse: onResponse))
            })
        app.makeDestinationReader = { read }
        return app
    }

    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            if ContinuousClock.now > deadline { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testLocalDestinationsAvoidPlannerAndBeforeCapture() async throws {
        for (goal, route) in [("Open my Downloads folder", "folder"), ("Open Bluetooth settings", "pane"),
                              ("Open Safari and visit example.com", "address"), ("Search YouTube for jazz in Safari", "search")] {
            let fixture = ShortcutFixture()
            let app = agent(fixture) { _ in .ready }
            let trace = CommandTiming(.typed)
            app.run(goal: goal, trace: trace)
            try await wait { !app.phase.isActive }
            XCTAssertEqual(trace.report.outcome, "completed")
            XCTAssertTrue(trace.report.route.contains(route))
            XCTAssertFalse(trace.report.spans.contains { $0.stage == .settle })
            XCTAssertEqual(app.steps.first?.verified, true)
            let events = await fixture.events
            XCTAssertEqual(events, ["dispatch"])
        }
    }

    func testDelayedEvidenceAndFixedPacing() async throws {
        let fixture = ShortcutFixture()
        var reads = 0
        let app = agent(fixture, config: .init(postActionDelaySeconds: 0.55, adaptiveDestinations: false)) { _ in
            reads += 1
            return reads == 1 ? .waiting : .ready
        }
        let trace = CommandTiming(.typed)
        app.run(goal: "Open Downloads", trace: trace)
        try await wait { !app.phase.isActive }
        XCTAssertTrue(trace.report.spans.contains { $0.stage == .settle })
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(app.steps.first?.verified, true)
    }

    func testSemanticCheckRunsAfterDispatchAndCompletesGracefully() async throws {
        let fixture = ShortcutFixture()
        let app = agent(fixture, probability: 0.9) { _ in .unknown }
        app.run(goal: "Open Safari and visit example.com")
        try await wait { !app.phase.isActive }
        let events = await fixture.events
        XCTAssertEqual(events, ["dispatch", "frame"])
        XCTAssertEqual(app.steps.first?.verified, true)
    }

    func testTakeoverDuringSemanticVerificationInvalidatesProof() async throws {
        let fixture = ShortcutFixture()
        let takeover = OSAllocatedUnfairLock(initialState: false)
        let app = agent(fixture, probability: 0.99, onResponse: { takeover.withLock { $0 = true } }) { _ in
            takeover.withLock { $0 } ? .lostFocus : .unknown
        }
        app.run(goal: "Open Safari and visit example.com")
        try await wait { !app.phase.isActive }
        XCTAssertTrue(takeover.withLock { $0 })
        XCTAssertEqual(app.steps.first?.verified, false)
    }

    func testLostFocusAndMissingProofStopWithoutReplay() async throws {
        for goal in ["Open Bluetooth settings", "Show Desktop in Finder", "Open Safari and search YouTube for jazz and play the first video"] {
            let fixture = ShortcutFixture()
            let app = agent(fixture) { _ in .lostFocus }
            app.run(goal: goal)
            try await wait { !app.phase.isActive }
            let events = await fixture.events
            XCTAssertEqual(events, ["dispatch"])
            XCTAssertEqual(app.steps.first?.verified, false)
            XCTAssertEqual(app.steps.first?.status, .failed)
        }
    }

    func testVerificationOffStillGuardsDependentInput() async throws {
        let fixture = ShortcutFixture()
        let app = agent(fixture, config: .init(verifyActions: false)) { _ in .lostFocus }
        app.run(goal: "Open Safari and visit example.com")
        try await wait { !app.phase.isActive }
        XCTAssertNil(app.steps.first?.verified)
        app.run(goal: "Open Safari and search YouTube for jazz and click the first result")
        try await wait { !app.phase.isActive }
        XCTAssertEqual(app.steps.first?.verified, false)
        let events = await fixture.events
        XCTAssertEqual(events, ["dispatch", "dispatch"])
    }

    func testApprovalDenialAndCancellationDuringObservation() async throws {
        let fixture = ShortcutFixture()
        let app = agent(fixture, config: .init(confirmEveryAction: true)) { _ in .waiting }
        app.run(goal: "Open Bluetooth settings")
        try await wait { if case .awaitingConfirmation = app.phase { return true }; return false }
        app.denyPendingAction()
        try await wait { !app.phase.isActive }
        app.run(goal: "Open Downloads")
        try await wait { if case .awaitingConfirmation = app.phase { return true }; return false }
        app.approvePendingAction()
        try await wait { if case .verifying = app.phase { return true }; return false }
        app.stop()
        try await Task.sleep(for: .milliseconds(120))
        let events = await fixture.events
        XCTAssertEqual(events, ["dispatch"])
        XCTAssertTrue(app.lastSpokenMessage.isEmpty)
        XCTAssertFalse(app.phase.isActive)
    }
}
