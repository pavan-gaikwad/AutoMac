import XCTest
@testable import AutoMacCore

@MainActor
final class OnboardingTests: XCTestCase {
    @MainActor
    private final class Fixture {
        let name = UUID().uuidString
        lazy var defaults = UserDefaults(suiteName: name)!
        lazy var settings = SettingsStore(defaults: defaults, keychain: KeychainService(serviceName: name))
        var key = ""
        var checks = 0
        var writes = 0
        var reject: SetupError?
        var failSave = false
        var failCatalog = false
        var catalog = SetupCatalog(actions: [SetupDraft.decision: "Google: Gemini Decision 1"],
                                   chat: [SetupDraft.assistant: "Google: Gemini 3.5 Flash Lite", "other": "Other"])
        func model(review: Bool = false) -> Onboarding {
            Onboarding(settings: settings, review: review, defaults: defaults,
                       read: { self.key }, save: {
                self.writes += 1
                if self.failSave { throw SetupError.saving }
                self.key = $0
            }, verify: { _ in
                self.checks += 1
                if let error = self.reject { throw error }
                return KeyAllowance(limit: 5, limit_remaining: 3, limit_reset: "monthly")
            }, fetch: {
                if self.failCatalog { throw SetupError.unavailable }
                return self.catalog
            })
        }
        func clean() { defaults.removePersistentDomain(forName: name) }
    }

    private let all = PermissionSnapshot(accessibility: true, screenRecording: true, microphone: true, speechRecognition: true)

    private func wait(_ model: Onboarding) async {
        for _ in 0..<100 where model.busy { await Task.yield() }
        XCTAssertFalse(model.busy)
    }

    func testNewSetupRequiresValidKeyFourGrantsAndExplicitVoiceChoices() async {
        let f = Fixture()
        defer { f.clean() }
        XCTAssertTrue(Onboarding.required(f.settings, defaults: f.defaults))
        let model = f.model()
        model.connect()
        XCTAssertFalse(model.busy)
        XCTAssertFalse(model.finish(all))
        model.candidate = "  sample-only  "
        model.connect()
        model.connect()
        await wait(model)
        XCTAssertEqual(f.key, "sample-only")
        XCTAssertEqual(f.checks, 1)
        XCTAssertEqual(model.candidate, "")
        XCTAssertEqual(model.step, .models)
        XCTAssertTrue(model.draft.recommended)
        XCTAssertFalse(model.finish(all))
        model.continueToPermissions()
        XCTAssertFalse(model.finish(all))
        model.draft.listen = .pushToTalk
        XCTAssertFalse(model.finish(all))
        model.draft.replies = .mac
        for i in 0..<4 {
            XCTAssertFalse(model.finish(PermissionSnapshot(accessibility: i != 0, screenRecording: i != 1,
                                                            microphone: i != 2, speechRecognition: i != 3)))
        }
        XCTAssertTrue(model.finish(all))
        XCTAssertFalse(model.finish(all))
        XCTAssertEqual(model.step, .exercise)
        XCTAssertFalse(Onboarding.required(f.settings, defaults: f.defaults))
        XCTAssertNil(f.defaults.data(forKey: Onboarding.draftKey))
        XCTAssertEqual(f.settings.activeModelName, "google/gemini-decision-1")
        XCTAssertEqual(f.settings.voiceMode, .pushToTalk)
        XCTAssertEqual(f.settings.ttsEngineMode, .nativeMacOS)
        XCTAssertTrue(f.settings.speakResponses)
        XCTAssertEqual([f.settings.plannerModelName, f.settings.answerModelName, f.settings.extractorModelName],
                       Array(repeating: "google/gemini-3.5-flash-lite", count: 3))
    }

    func testFailuresPreserveCredentialAndEditingCancelsSubmission() async {
        let f = Fixture()
        defer { f.clean() }
        f.key = "old"
        let model = f.model()
        for failure in [SetupError.invalid, .expired, .offline, .busy, .management, .malformed, .unavailable] {
            model.candidate = "replacement"
            f.reject = failure
            model.connect()
            await wait(model)
            XCTAssertEqual(model.error, failure.rawValue)
            XCTAssertEqual(model.step, .key)
        }
        XCTAssertEqual(f.writes, 0)
        f.reject = nil
        model.connect()
        model.candidate = "edited"
        await Task.yield()
        XCTAssertEqual(f.writes, 0)
        f.failSave = true
        model.connect()
        await wait(model)
        XCTAssertEqual(model.error, SetupError.saving.rawValue)
        XCTAssertEqual(f.key, "old")
        XCTAssertEqual(model.step, .key)
        model.close()
        XCTAssertTrue(model.candidate.isEmpty)
    }

    func testResumeAndKeyChangeCannotBypassValidation() async throws {
        let f = Fixture()
        defer { f.clean() }
        let original = f.model()
        original.candidate = "not-in-defaults"
        original.connect()
        await wait(original)
        original.draft.answer = "other"
        original.continueToPermissions()
        original.draft.replies = .silent
        original.close()
        let data = try XCTUnwrap(f.defaults.data(forKey: Onboarding.draftKey))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(f.key))
        XCTAssertTrue(Onboarding.required(f.settings, defaults: f.defaults))
        let resumed = f.model()
        resumed.resume()
        await wait(resumed)
        XCTAssertEqual(f.checks, 2)
        XCTAssertEqual(f.writes, 1)
        XCTAssertEqual(resumed.step, .permissions)
        XCTAssertEqual(resumed.draft.answer, "other")
        XCTAssertEqual(resumed.draft.replies, .silent)
        resumed.draft.listen = .toggle
        f.key = "changed"
        XCTAssertFalse(resumed.finish(all))
        XCTAssertEqual(resumed.step, .key)
        resumed.connect()
        await wait(resumed)
        XCTAssertTrue(resumed.finish(all))
        XCTAssertFalse(f.settings.speakResponses)
        XCTAssertEqual(f.settings.answerModelName, "other")
    }

    func testCatalogRetryMissingModelsAndExplicitOverrides() async {
        let f = Fixture()
        defer { f.clean() }
        f.key = "existing"
        f.failCatalog = true
        let model = f.model()
        model.connect()
        await wait(model)
        XCTAssertEqual(model.step, .models)
        XCTAssertFalse(model.validModels)
        f.failCatalog = false
        f.catalog.actions = [:]
        model.retryModels()
        await wait(model)
        model.continueToPermissions()
        XCTAssertEqual(model.step, .models)
        f.catalog.actions[SetupDraft.decision] = "Google: Gemini Decision 1"
        model.retryModels()
        await wait(model)
        XCTAssertTrue(model.validModels)
        model.draft.planner = SetupDraft.assistant
        model.draft.chat = "other"
        XCTAssertEqual(model.draft.roles, [SetupDraft.assistant, "other", "other"])
        model.draft.restoreModels()
        XCTAssertTrue(model.draft.recommended)
        XCTAssertNil(model.draft.planner)
        model.back()
        XCTAssertFalse(model.finish(all))
    }

    func testFinalCheckRejectsRevocationAndResamplesPermissions() async {
        let f = Fixture()
        defer { f.clean() }
        f.key = "sample"
        let model = f.model()
        model.resume()
        XCTAssertFalse(model.busy)
        model.connect()
        await wait(model)
        model.continueToPermissions()
        model.draft.listen = .alwaysListening
        model.draft.replies = .cloud
        var reads = 0
        var activations = 0
        model.confirm(permissions: {
            reads += 1
            return reads == 1 ? self.all : PermissionSnapshot()
        }, activate: { activations += 1 })
        await wait(model)
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(activations, 0)
        XCTAssertEqual(model.step, .permissions)
        f.reject = .expired
        model.confirm(permissions: { self.all }, activate: { activations += 1 })
        await wait(model)
        XCTAssertEqual(model.step, .key)
        XCTAssertEqual(model.error, SetupError.expired.rawValue)
        XCTAssertEqual(activations, 0)
        f.reject = nil
        model.connect()
        await wait(model)
        model.confirm(permissions: { self.all }, activate: { activations += 1 })
        await wait(model)
        XCTAssertEqual(activations, 1)
        XCTAssertEqual(model.step, .exercise)
        XCTAssertEqual(f.settings.voiceMode, .alwaysListening)
        XCTAssertEqual(f.settings.ttsEngineMode, .openRouterNeural)
        XCTAssertTrue(f.settings.speakResponses)
    }

    func testReviewDoesNotChangeActiveChoicesOnCancel() async {
        let f = Fixture()
        defer { f.clean() }
        f.settings.plannerModelName = "custom"
        f.settings.voiceMode = .toggle
        f.defaults.set(1, forKey: Onboarding.versionKey)
        XCTAssertFalse(Onboarding.required(f.settings, defaults: f.defaults))
        let model = f.model(review: true)
        XCTAssertEqual(model.draft.planner, "custom")
        model.draft.restoreModels()
        model.draft.listen = .alwaysListening
        model.close()
        XCTAssertNil(f.defaults.object(forKey: Onboarding.draftKey))
        XCTAssertEqual(f.settings.plannerModelName, "custom")
        XCTAssertEqual(f.settings.voiceMode, .toggle)
    }

    func testKeyMetadataRejectsMalformedExpiredAndManagementKeys() async throws {
        func parse(_ fields: String) throws -> KeyAllowance {
            try SetupAPI.parseKey(Data(("{\"data\":{" + fields + "}}").utf8))
        }
        XCTAssertThrowsError(try parse(""))
        XCTAssertThrowsError(try parse(#""usage":0,"is_management_key":true"#)) {
            XCTAssertEqual($0 as? SetupError, .management)
        }
        XCTAssertThrowsError(try parse(#""usage":0,"is_management_key":false,"expires_at":"2001-01-01T00:00:00.000Z""#)) {
            XCTAssertEqual($0 as? SetupError, .expired)
        }
        XCTAssertEqual(try parse(#""usage":0,"is_management_key":false,"limit":null"#).summary, "No spending limit set for this key")
        let limited = try parse(#""usage":5,"is_management_key":false,"limit":5,"limit_remaining":0,"limit_reset":"monthly""#)
        XCTAssertTrue(limited.summary.contains("monthly"))
        XCTAssertEqual(limited.limit_remaining, 0)
    }

    func testCatalogSeparatesEndpointsAndRequiresVision() async throws {
        let data = Data(#"""
        {"data":[
          {"id":"vision","name":"Vision","architecture":{"input_modalities":["text","image"],"output_modalities":["text"]}},
          {"id":"decision","name":"Decision","architecture":{"input_modalities":["text","image"],"output_modalities":["decisions"]}},
          {"id":"text","name":"Text","architecture":{"input_modalities":["text"],"output_modalities":["text"]}}
        ]}
        """#.utf8)
        XCTAssertEqual(try SetupCatalog.parse(data, output: "text"), ["vision":"Vision"])
        XCTAssertEqual(try SetupCatalog.parse(data, output: "decisions"), ["decision":"Decision"])
    }

    func testExerciseHasLocalRouteWithoutFollowUp() async {
        guard case .run(.activate(let app), nil) = CommandRouting.local("Open Calculator").command else {
            return XCTFail("Expected exact local Calculator launch")
        }
        XCTAssertEqual(app.bundleID, "com.apple.calculator")
    }
}
