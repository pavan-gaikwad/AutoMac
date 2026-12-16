import Foundation

public struct AgentConfiguration: Equatable, Sendable {
    public let maxSteps: Int
    public let confirmEveryAction: Bool
    public let confirmDestructiveActions: Bool
    public let speakResponses: Bool
    public let postActionDelaySeconds: Double
    public let adaptiveDestinations: Bool
    public let verifyActions: Bool
    public let microPlannerEnabled: Bool

    public init(
        maxSteps: Int = 15,
        confirmEveryAction: Bool = false,
        confirmDestructiveActions: Bool = true,
        speakResponses: Bool = true,
        postActionDelaySeconds: Double = 0.25,
        adaptiveDestinations: Bool = true,
        verifyActions: Bool = true,
        microPlannerEnabled: Bool = true
    ) {
        self.maxSteps = maxSteps
        self.confirmEveryAction = confirmEveryAction
        self.confirmDestructiveActions = confirmDestructiveActions
        self.speakResponses = speakResponses
        self.postActionDelaySeconds = postActionDelaySeconds
        self.adaptiveDestinations = adaptiveDestinations
        self.verifyActions = verifyActions
        self.microPlannerEnabled = microPlannerEnabled
    }
}

@MainActor
public final class SettingsStore: ObservableObject {
    private enum Keys {
        static let modelPrefix = "automac.model.v2."
        static let adaptiveDestinations = "automac.adaptiveDestinations"
        static let localRouting = "automac.localRouting"
        static let voiceMode = "automac.voiceMode.v2"
        static let hotkeyPreset = "automac.hotkeyPreset"
        static let maxSteps = "automac.maxSteps"
        static let confirmEveryAction = "automac.confirmEveryAction"
        static let confirmDestructiveActions = "automac.confirmDestructiveActions"
        static let speakResponses = "automac.speakResponses"
        static let postActionDelay = "automac.postActionDelay"
        static let answerModelName = "automac.answerModelName"
        static let extractorModelName = "automac.extractorModelName"
        static let plannerModelName = "automac.plannerModelName"
        static let microPlannerEnabled = "automac.microPlannerEnabled"
        static let verifyActions = "automac.verifyActions"
        static let ttsEngineMode = "automac.ttsEngineMode"
        static let ttsNeuralPresetID = "automac.ttsNeuralPresetID"
        static let ttsNativeVoiceID = "automac.ttsNativeVoiceID"
        static let ttsSpeechRate = "automac.ttsSpeechRate"
    }

    private let defaults: UserDefaults
    private let keychain: KeychainService

    public let selectedProvider: ModelProviderKind = .openRouter

    @Published public var adaptiveDestinations: Bool {
        didSet { defaults.set(adaptiveDestinations, forKey: Keys.adaptiveDestinations) }
    }
    @Published public var localRouting: Bool {
        didSet { defaults.set(localRouting, forKey: Keys.localRouting) }
    }
    @Published public var voiceMode: VoiceActivationMode {
        didSet { defaults.set(voiceMode.rawValue, forKey: Keys.voiceMode) }
    }
    @Published public var hotkeyPreset: HotkeyPreset {
        didSet { defaults.set(hotkeyPreset.rawValue, forKey: Keys.hotkeyPreset) }
    }
    @Published public var maxSteps: Int {
        didSet { defaults.set(maxSteps, forKey: Keys.maxSteps) }
    }
    @Published public var confirmEveryAction: Bool {
        didSet { defaults.set(confirmEveryAction, forKey: Keys.confirmEveryAction) }
    }
    @Published public var confirmDestructiveActions: Bool {
        didSet { defaults.set(confirmDestructiveActions, forKey: Keys.confirmDestructiveActions) }
    }
    @Published public var speakResponses: Bool {
        didSet { defaults.set(speakResponses, forKey: Keys.speakResponses) }
    }
    @Published public var postActionDelaySeconds: Double {
        didSet { defaults.set(postActionDelaySeconds, forKey: Keys.postActionDelay) }
    }

    public static let suggestedChatLLMModels: [String] = [
        "google/gemini-2.5-flash",
        "google/gemini-2.5-flash-lite",
        "google/gemini-3.5-flash-lite",
        "openai/gpt-6-luna",
        "~openai/gpt-luna-latest",
        "openai/gpt-4.1-mini",
        "openai/gpt-4.1-nano",
        "openai/gpt-4o-mini",
        "anthropic/claude-haiku-5.5"
    ]

    @Published public var activeModelName: String {
        didSet { defaults.set(activeModelName, forKey: Keys.modelPrefix + ModelProviderKind.openRouter.rawValue) }
    }
    @Published public var answerModelName: String {
        didSet { defaults.set(answerModelName, forKey: Keys.answerModelName) }
    }
    @Published public var extractorModelName: String {
        didSet { defaults.set(extractorModelName, forKey: Keys.extractorModelName) }
    }
    @Published public var plannerModelName: String {
        didSet { defaults.set(plannerModelName, forKey: Keys.plannerModelName) }
    }
    @Published public var microPlannerEnabled: Bool {
        didSet { defaults.set(microPlannerEnabled, forKey: Keys.microPlannerEnabled) }
    }
    @Published public var verifyActions: Bool {
        didSet { defaults.set(verifyActions, forKey: Keys.verifyActions) }
    }
    @Published public var ttsEngineMode: TTSEngineMode {
        didSet { defaults.set(ttsEngineMode.rawValue, forKey: Keys.ttsEngineMode) }
    }
    @Published public var ttsNeuralPresetID: String {
        didSet { defaults.set(ttsNeuralPresetID, forKey: Keys.ttsNeuralPresetID) }
    }
    @Published public var ttsNativeVoiceIdentifier: String {
        didSet { defaults.set(ttsNativeVoiceIdentifier, forKey: Keys.ttsNativeVoiceID) }
    }
    @Published public var ttsSpeechRate: Double {
        didSet { defaults.set(ttsSpeechRate, forKey: Keys.ttsSpeechRate) }
    }

    public init(defaults: UserDefaults = .standard, keychain: KeychainService = .shared) {
        self.defaults = defaults
        self.keychain = keychain

        self.adaptiveDestinations = defaults.object(forKey: Keys.adaptiveDestinations) as? Bool ?? true
        self.localRouting = defaults.object(forKey: Keys.localRouting) as? Bool ?? true
        self.voiceMode = defaults.string(forKey: Keys.voiceMode)
            .flatMap(VoiceActivationMode.init(rawValue:)) ?? .alwaysListening
        self.hotkeyPreset = defaults.string(forKey: Keys.hotkeyPreset)
            .flatMap(HotkeyPreset.init(rawValue:)) ?? .optionSpace

        let storedSteps = defaults.integer(forKey: Keys.maxSteps)
        self.maxSteps = storedSteps > 0 ? storedSteps : 15

        self.confirmEveryAction = defaults.object(forKey: Keys.confirmEveryAction) as? Bool ?? false
        self.confirmDestructiveActions = defaults.object(forKey: Keys.confirmDestructiveActions) as? Bool ?? true
        self.speakResponses = defaults.object(forKey: Keys.speakResponses) as? Bool ?? true

        let storedDelay = defaults.double(forKey: Keys.postActionDelay)
        self.postActionDelaySeconds = storedDelay > 0 ? storedDelay : 0.25

        let storedModel = defaults.string(forKey: Keys.modelPrefix + ModelProviderKind.openRouter.rawValue) ?? ""
        self.activeModelName = storedModel.isEmpty ? ModelProviderKind.openRouter.defaultModel : storedModel

        let storedAnswer = defaults.string(forKey: Keys.answerModelName) ?? ""
        self.answerModelName = storedAnswer.isEmpty ? OpenRouterCompletionSummarizer.defaultAnswerModel : storedAnswer
        let storedExtractor = defaults.string(forKey: Keys.extractorModelName) ?? ""
        self.extractorModelName = storedExtractor.isEmpty ? OpenRouterTextPayloadExtractor.defaultModel : storedExtractor
        let storedPlanner = defaults.string(forKey: Keys.plannerModelName) ?? ""
        self.plannerModelName = storedPlanner.isEmpty ? OpenRouterTextPayloadExtractor.defaultPlannerModel : storedPlanner
        self.microPlannerEnabled = defaults.object(forKey: Keys.microPlannerEnabled) as? Bool ?? true
        self.verifyActions = defaults.object(forKey: Keys.verifyActions) as? Bool ?? true

        self.ttsEngineMode = defaults.string(forKey: Keys.ttsEngineMode)
            .flatMap(TTSEngineMode.init(rawValue:)) ?? .openRouterNeural
        let storedPreset = defaults.string(forKey: Keys.ttsNeuralPresetID) ?? ""
        self.ttsNeuralPresetID = storedPreset.isEmpty ? NeuralVoicePreset.defaultPresetID : storedPreset
        self.ttsNativeVoiceIdentifier = defaults.string(forKey: Keys.ttsNativeVoiceID) ?? ""
        let storedRate = defaults.double(forKey: Keys.ttsSpeechRate)
        self.ttsSpeechRate = storedRate > 0 ? storedRate : 0.96
    }

    public func setModelName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        activeModelName = trimmed.isEmpty ? ModelProviderKind.openRouter.defaultModel : trimmed
    }

    public var availableDecisionModels: [String] {
        var list = ModelProviderKind.openRouter.suggestedModels
        if !list.contains(activeModelName) && !activeModelName.isEmpty {
            list.insert(activeModelName, at: 0)
        }
        return list
    }

    public func apiKey(for provider: ModelProviderKind = .openRouter) -> String {
        keychain.resolveAPIKey(for: provider)
    }

    public func hasStoredKeychainKey(for provider: ModelProviderKind = .openRouter) -> Bool {
        !(keychain.read(account: provider.keychainAccount) ?? "").isEmpty
    }

    public func hasEnvironmentKey(for provider: ModelProviderKind = .openRouter) -> Bool {
        !(ProcessInfo.processInfo.environment[provider.environmentVariableName] ?? "").isEmpty
    }

    public func hasActiveAPIKey(for provider: ModelProviderKind = .openRouter) -> Bool {
        !apiKey(for: provider).isEmpty
    }

    public func saveAPIKey(_ key: String, for provider: ModelProviderKind = .openRouter) throws {
        try keychain.save(key, account: provider.keychainAccount)
        objectWillChange.send()
    }

    public var agentConfiguration: AgentConfiguration {
        AgentConfiguration(
            maxSteps: maxSteps,
            confirmEveryAction: confirmEveryAction,
            confirmDestructiveActions: confirmDestructiveActions,
            speakResponses: speakResponses,
            postActionDelaySeconds: postActionDelaySeconds,
            adaptiveDestinations: adaptiveDestinations,
            verifyActions: verifyActions,
            microPlannerEnabled: microPlannerEnabled
        )
    }

    public var speechConfiguration: SpeechConfiguration {
        SpeechConfiguration(
            engineMode: ttsEngineMode,
            neuralPresetID: ttsNeuralPresetID,
            openRouterAPIKey: apiKey(for: .openRouter),
            nativeVoiceIdentifier: ttsNativeVoiceIdentifier.isEmpty ? nil : ttsNativeVoiceIdentifier,
            speechRateMultiplier: ttsSpeechRate
        )
    }

    public func makeActiveCompletionSummarizer() -> CompletionSummarizing? {
        let key = apiKey(for: .openRouter)
        guard !key.isEmpty else { return nil }
        return OpenRouterCompletionSummarizer(apiKey: key, modelName: answerModelName)
    }

    public func makeActiveVerifier() -> ActionVerifying? {
        guard verifyActions else { return nil }
        return OpenRouterActionVerifier(apiKey: apiKey(for: .openRouter), modelName: activeModelName)
    }

    public func makeActiveFastOSDecider() -> FastOSDeciding? {
        let key = apiKey(for: .openRouter)
        guard !key.isEmpty else { return nil }
        return OpenRouterFastOSDecider(apiKey: key, modelName: activeModelName)
    }

    public func makeActiveTextPayloadExtractor() -> TextPayloadExtracting? {
        let key = apiKey(for: .openRouter)
        guard !key.isEmpty else { return nil }
        return OpenRouterTextPayloadExtractor(
            apiKey: key,
            modelName: extractorModelName,
            plannerModelName: plannerModelName
        )
    }

    public func makeActiveProvider() throws -> DecisionModelProvider {
        let key = apiKey(for: .openRouter)
        guard !key.isEmpty else {
            throw DecisionProviderError.missingAPIKey(.openRouter)
        }
        return OpenRouterDecisionProvider(apiKey: key, modelName: activeModelName)
    }
}
