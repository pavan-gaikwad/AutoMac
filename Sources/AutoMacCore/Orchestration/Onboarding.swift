import AppKit
import CryptoKit

package struct SetupDraft: Codable, Equatable {
    package enum Replies: String, Codable { case mac, cloud, silent }
    package static let decision = "google/gemini-decision-1"
    package static let assistant = "google/gemini-3.5-flash-lite"
    package var actions = decision
    package var chat = assistant
    package var planner: String?
    package var answer: String?
    package var extractor: String?
    package var listen: VoiceActivationMode?
    package var replies: Replies?
    var reachedPermissions = false

    var roles: [String] { [planner ?? chat, answer ?? chat, extractor ?? chat] }
    package var recommended: Bool { actions == Self.decision && chat == Self.assistant && roles.allSatisfy { $0 == chat } }

    package mutating func restoreModels() {
        actions = Self.decision
        chat = Self.assistant
        planner = nil
        answer = nil
        extractor = nil
    }

    @MainActor init(review settings: SettingsStore? = nil) {
        guard let settings else { return }
        actions = settings.activeModelName
        chat = settings.answerModelName
        if settings.plannerModelName != chat { planner = settings.plannerModelName }
        if settings.extractorModelName != chat { extractor = settings.extractorModelName }
        listen = settings.voiceMode
        replies = settings.speakResponses ? (settings.ttsEngineMode == .nativeMacOS ? .mac : .cloud) : .silent
    }
}

@MainActor
package final class Onboarding: ObservableObject {
    package enum Step: Int { case key, models, permissions, exercise }
    static let versionKey = "automac.setup.completedVersion"
    static let draftKey = "automac.setup.draft"
    private let defaults: UserDefaults
    private let settings: SettingsStore
    private let read: () -> String
    private let save: (String) throws -> Void
    private let verify: (String) async throws -> KeyAllowance
    private let fetch: () async throws -> SetupCatalog
    private var fingerprint: SHA256.Digest?
    private var request: Task<Void, Never>?
    private var catalog: SetupCatalog?
    package let review: Bool
    @Published package private(set) var step = Step.key
    @Published package private(set) var busy = false
    @Published package private(set) var allowance: KeyAllowance?
    @Published package private(set) var error: String?
    @Published package private(set) var keySource: String?
    @Published package var candidate = "" {
        didSet {
            if step == .key && candidate != oldValue {
                cancelRequest()
                error = nil
                fingerprint = nil
            }
        }
    }
    @Published package var draft: SetupDraft {
        didSet {
            if !review && step != .exercise {
                defaults.set(try? JSONEncoder().encode(draft), forKey: Self.draftKey)
            }
        }
    }

    package static func required(_ settings: SettingsStore, defaults: UserDefaults = .standard) -> Bool {
        if defaults.integer(forKey: versionKey) >= 1 { return false }
        if defaults.object(forKey: draftKey) != nil { return true }
        let hasPreferences = defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("automac.") }
        if settings.hasStoredKeychainKey() || (hasPreferences && settings.hasEnvironmentKey()) {
            defaults.set(1, forKey: versionKey)
            return false
        }
        return true
    }

    package convenience init(settings: SettingsStore, review: Bool) {
        self.init(settings: settings, review: review, defaults: .standard,
                  read: { settings.apiKey() }, save: { try settings.saveAPIKey($0) },
                  verify: SetupAPI.verify, fetch: SetupAPI.catalog)
    }

    init(settings: SettingsStore, review: Bool, defaults: UserDefaults, read: @escaping () -> String,
         save: @escaping (String) throws -> Void, verify: @escaping (String) async throws -> KeyAllowance,
         fetch: @escaping () async throws -> SetupCatalog) {
        self.settings = settings
        self.review = review
        self.defaults = defaults
        self.read = read
        self.save = save
        self.verify = verify
        self.fetch = fetch
        keySource = read().isEmpty ? nil : (settings.hasStoredKeychainKey() ? "Keychain" : "environment")
        draft = review ? SetupDraft(review: settings) : defaults.data(forKey: Self.draftKey)
            .flatMap { try? JSONDecoder().decode(SetupDraft.self, from: $0) } ?? SetupDraft()
    }

    package var hasInput: Bool { !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || keySource != nil }
    package var actionIDs: [String] { choices(ModelProviderKind.openRouter.suggestedModels + ["google/gemini-decision-2"], catalog?.actions, [draft.actions]) }
    package var chatIDs: [String] { choices(SettingsStore.suggestedChatLLMModels, catalog?.chat, draft.roles + [draft.chat]) }
    private func choices(_ suggestions: [String], _ available: [String: String]?, _ current: [String]) -> [String] {
        var result = suggestions.filter { available?[$0] != nil }
        for id in current where !result.contains(id) { result.append(id) }
        return result
    }
    package func name(_ id: String) -> String {
        guard let display = catalog?.actions[id] ?? catalog?.chat[id] else { return "Unavailable · " + id }
        return display.hasPrefix("Google: ") ? String(display.dropFirst(8)) : display
    }
    package var validModels: Bool {
        guard let catalog else { return false }
        return catalog.actions[draft.actions] != nil && (draft.roles + [draft.chat]).allSatisfy { catalog.chat[$0] != nil }
    }

    private func cancelRequest() {
        request?.cancel()
        request = nil
        busy = false
    }

    package func close() {
        cancelRequest()
        candidate = ""
        fingerprint = nil
    }

    package func back() {
        cancelRequest()
        error = nil
        if step == .permissions {
            draft.reachedPermissions = false
            step = .models
        } else {
            step = .key
            draft.reachedPermissions = false
            fingerprint = nil
        }
    }

    package func resume() {
        if !review && defaults.data(forKey: Self.draftKey) != nil &&
            keySource != nil && step == .key && candidate.isEmpty { connect() }
    }

    package func connect() {
        guard !busy, step == .key, hasInput else { return }
        let typed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = typed.isEmpty ? read() : typed
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            error = SetupError.invalid.rawValue
            return
        }
        run {
            let info = try await self.verify(key)
            try Task.checkCancellation()
            if !typed.isEmpty {
                // A saved key must never make an interrupted new setup look like an upgrade.
                if !self.review { self.defaults.set(try JSONEncoder().encode(self.draft), forKey: Self.draftKey) }
                do { try self.save(key) } catch { throw SetupError.saving }
                self.keySource = "Keychain"
            }
            self.allowance = info
            self.fingerprint = SHA256.hash(data: Data(key.utf8))
            self.step = .models
            self.candidate = ""
            self.catalog = nil
            try await self.loadModels()
        }
    }

    package func retryModels() {
        guard step == .models, !busy else { return }
        run { try await self.loadModels() }
    }

    private func loadModels() async throws {
        let result = try await fetch()
        try Task.checkCancellation()
        catalog = result
        if validModels && draft.reachedPermissions { step = .permissions }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true
        error = nil
        request = Task {
            do { try await work() }
            catch {
                guard !Task.isCancelled else { return }
                if let failure = error as? SetupError { self.error = failure.rawValue }
                else if error is URLError { self.error = SetupError.offline.rawValue }
                else { self.error = SetupError.malformed.rawValue }
            }
            guard !Task.isCancelled else { return }
            self.busy = false
            self.request = nil
        }
    }

    package func continueToPermissions() {
        guard !busy, step == .models, validModels, fingerprint != nil else { return }
        draft.reachedPermissions = true
        step = .permissions
    }

    package func canFinish(_ permissions: PermissionSnapshot) -> Bool {
        step == .permissions && !busy && fingerprint != nil && validModels && permissions.allGranted &&
            draft.listen != nil && draft.replies != nil
    }

    package func confirm(permissions: @escaping () -> PermissionSnapshot, activate: @escaping () -> Void) {
        guard canFinish(permissions()) else { return }
        let key = read()
        guard fingerprint == SHA256.hash(data: Data(key.utf8)) else {
            keyChanged()
            return
        }
        run {
            do {
                _ = try await self.verify(key)
            } catch {
                guard !Task.isCancelled else { return }
                self.step = .key
                self.fingerprint = nil
                throw error
            }
            try Task.checkCancellation()
            self.busy = false
            if self.finish(permissions()) { activate() }
        }
    }

    private func keyChanged() {
        step = .key
        fingerprint = nil
        keySource = read().isEmpty ? nil : "saved settings"
        error = "The key changed. Verify your current key to continue."
    }

    func finish(_ permissions: PermissionSnapshot) -> Bool {
        guard canFinish(permissions), let mode = draft.listen, let replies = draft.replies else { return false }
        guard fingerprint == SHA256.hash(data: Data(read().utf8)) else {
            keyChanged()
            return false
        }
        settings.setModelName(draft.actions)
        settings.plannerModelName = draft.planner ?? draft.chat
        settings.answerModelName = draft.answer ?? draft.chat
        settings.extractorModelName = draft.extractor ?? draft.chat
        settings.speakResponses = replies != .silent
        if replies != .silent { settings.ttsEngineMode = replies == .mac ? .nativeMacOS : .openRouterNeural }
        settings.voiceMode = mode
        defaults.set(1, forKey: Self.versionKey)
        defaults.removeObject(forKey: Self.draftKey)
        step = .exercise
        fingerprint = nil
        return true
    }

    package static func tryCalculator() async -> Bool {
        guard case .run(.activate(let target), nil) = CommandRouting.local("Open Calculator").command,
              target.bundleID == "com.apple.calculator" else { return false }
        let result = await MacActionExecutor().execute(.shortcut(.activate(target)), displayBounds: .zero)
        return result.succeeded && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == target.bundleID
    }
}
