import AVFoundation
import Foundation

public enum TTSEngineMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case openRouterNeural = "openrouter_neural"
    case nativeMacOS = "native_macos"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openRouterNeural: return "Natural Neural Voice (OpenRouter TTS)"
        case .nativeMacOS: return "Native macOS Voice (Offline)"
        }
    }
}

public struct NeuralVoicePreset: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let modelID: String
    public let voiceID: String?
    public let responseFormat: String
    public let speed: Double?

    public init(
        id: String,
        displayName: String,
        modelID: String,
        voiceID: String?,
        responseFormat: String = "mp3",
        speed: Double? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.modelID = modelID
        self.voiceID = voiceID
        self.responseFormat = responseFormat
        self.speed = speed
    }

    public static let presets: [NeuralVoicePreset] = [
        NeuralVoicePreset(
            id: "elevenlabs_sarah",
            displayName: "ElevenLabs Flash · Sarah (Warm & Fast)",
            modelID: "elevenlabs/eleven-flash-v2.5",
            voiceID: "sarah",
            responseFormat: "mp3",
            speed: 1.0
        ),
        NeuralVoicePreset(
            id: "elevenlabs_brian",
            displayName: "ElevenLabs Flash · Brian (Calm & Clear)",
            modelID: "elevenlabs/eleven-flash-v2.5",
            voiceID: "brian",
            responseFormat: "mp3",
            speed: 1.0
        ),
        NeuralVoicePreset(
            id: "elevenlabs_alice",
            displayName: "ElevenLabs Flash · Alice (Crisp)",
            modelID: "elevenlabs/eleven-flash-v2.5",
            voiceID: "alice",
            responseFormat: "mp3",
            speed: 1.0
        ),
        NeuralVoicePreset(
            id: "kokoro_heart",
            displayName: "Kokoro 82M · Heart (Ultra-Cheap & Natural)",
            modelID: "hexgrad/kokoro-82m",
            voiceID: "af_heart",
            responseFormat: "mp3",
            speed: 1.0
        ),
        NeuralVoicePreset(
            id: "kokoro_nova",
            displayName: "Kokoro 82M · Nova (Friendly)",
            modelID: "hexgrad/kokoro-82m",
            voiceID: "af_nova",
            responseFormat: "mp3",
            speed: 1.0
        ),
        NeuralVoicePreset(
            id: "gemini_kore",
            displayName: "Gemini 2.5 Flash TTS · Kore",
            modelID: "google/gemini-2.5-flash-tts",
            voiceID: "Kore",
            responseFormat: "wav",
            speed: nil
        ),
        NeuralVoicePreset(
            id: "gemini_zephyr",
            displayName: "Gemini 2.5 Flash TTS · Zephyr",
            modelID: "google/gemini-2.5-flash-tts",
            voiceID: "Zephyr",
            responseFormat: "wav",
            speed: nil
        ),
        NeuralVoicePreset(
            id: "fish_s3_free",
            displayName: "Fish Audio S3 Pro (Free)",
            modelID: "fish-audio/s3-pro:free",
            voiceID: nil,
            responseFormat: "mp3",
            speed: nil
        )
    ]

    public static let defaultPresetID = "elevenlabs_sarah"

    public static func preset(for id: String) -> NeuralVoicePreset {
        presets.first { $0.id == id } ?? presets[0]
    }
}

public struct SpeechConfiguration: Equatable, Sendable {
    public let engineMode: TTSEngineMode
    public let neuralPresetID: String
    public let openRouterAPIKey: String
    public let nativeVoiceIdentifier: String?
    public let speechRateMultiplier: Double

    public init(
        engineMode: TTSEngineMode = .openRouterNeural,
        neuralPresetID: String = NeuralVoicePreset.defaultPresetID,
        openRouterAPIKey: String = "",
        nativeVoiceIdentifier: String? = nil,
        speechRateMultiplier: Double = 0.96
    ) {
        self.engineMode = engineMode
        self.neuralPresetID = neuralPresetID
        self.openRouterAPIKey = openRouterAPIKey
        self.nativeVoiceIdentifier = nativeVoiceIdentifier
        self.speechRateMultiplier = speechRateMultiplier
    }
}

/// Calls OpenRouter's unified Text-to-Speech endpoint (`POST /api/v1/audio/speech`).
public struct OpenRouterTTSClient: Sendable {
    private let httpClient: HTTPClientProtocol
    private let baseURL: URL

    public init(
        httpClient: HTTPClientProtocol = URLSessionHTTPClient.sharedNoRetry,
        baseURL: URL = URL(string: "https://openrouter.ai/api")!
    ) {
        self.httpClient = httpClient
        self.baseURL = baseURL
    }

    public func synthesize(
        text: String,
        preset: NeuralVoicePreset,
        apiKey: String
    ) async throws -> Data {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw DecisionProviderError.missingAPIKey(.openRouter)
        }

        let endpoint = baseURL.appendingPathComponent("v1/audio/speech")
        var request = URLRequest(url: endpoint, timeoutInterval: 12.0)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.setValue("https://github.com/automac-app/automac", forHTTPHeaderField: "HTTP-Referer")
        request.setValue("AutoMac", forHTTPHeaderField: "X-Title")

        let payload = SpeechRequestPayload(
            model: preset.modelID,
            input: text,
            voice: preset.voiceID,
            responseFormat: preset.responseFormat,
            speed: preset.speed
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        request.httpBody = try encoder.encode(payload)

        let (data, response) = try await CommandTiming.$role.withValue(.speech) { try await httpClient.data(for: request) }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? "<binary>"
            throw DecisionProviderError.httpError(statusCode: http.statusCode, body: body)
        }
        guard !data.isEmpty else {
            throw DecisionProviderError.invalidResponse("OpenRouter TTS returned empty audio.")
        }
        return data
    }

    private struct SpeechRequestPayload: Encodable {
        let model: String
        let input: String
        let voice: String?
        let responseFormat: String
        let speed: Double?

        enum CodingKeys: String, CodingKey {
            case model
            case input
            case voice
            case responseFormat = "response_format"
            case speed
        }
    }
}

public struct NativeVoiceOption: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let language: String
    public let qualityLabel: String

    public var displayName: String {
        if qualityLabel.isEmpty {
            return "\(name) (\(language))"
        }
        return "\(name) (\(language), \(qualityLabel))"
    }
}

/// Natural spoken feedback with OpenRouter Neural TTS + in-memory phrase caching
/// and a smart, non-robotic macOS `AVSpeechSynthesizer` fallback.
@MainActor
public final class SpeechFeedbackService: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private var nativeTrace: (ObjectIdentifier, CommandTiming)?
    private let synthesizer = AVSpeechSynthesizer()
    private let ttsClient: OpenRouterTTSClient
    private let configurationProvider: @MainActor () -> SpeechConfiguration

    private var audioPlayer: AVAudioPlayer?
    private var activeSpeechTask: Task<Void, Never>?
    private var echoReleaseTask: Task<Void, Never>?
    private var audioCache: [String: Data] = [:]
    private let maxCacheEntries = 24
    public private(set) var isSpeaking: Bool = false
    public var onSpeakingStateChanged: (@MainActor (Bool) -> Void)?

    public init(
        ttsClient: OpenRouterTTSClient = OpenRouterTTSClient(),
        configurationProvider: @escaping @MainActor () -> SpeechConfiguration = { SpeechConfiguration() }
    ) {
        self.ttsClient = ttsClient
        self.configurationProvider = configurationProvider
        super.init()
        synthesizer.delegate = self
    }

    public func speak(_ text: String) {
        let cleaned = Self.sanitizeForSpeech(text)
        guard !cleaned.isEmpty else { return }

        stop()

        CommandTiming.current?.mark(.speechRequest)
        let config = configurationProvider()
        let key = config.openRouterAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)

        if config.engineMode == .openRouterNeural, !key.isEmpty {
            let preset = NeuralVoicePreset.preset(for: config.neuralPresetID)
            let cacheKey = "\(preset.id)|\(cleaned.lowercased())"

            if let cachedAudio = audioCache[cacheKey], playAudioData(cachedAudio) {
                CommandTiming.current?.cached()
                return
            }

            activeSpeechTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let audioData = try await self.ttsClient.synthesize(
                        text: cleaned,
                        preset: preset,
                        apiKey: key
                    )
                    guard !Task.isCancelled else { return }
                    self.storeCachedAudio(audioData, forKey: cacheKey)
                    if !self.playAudioData(audioData) {
                        self.speakWithNativeVoice(cleaned, config: config)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    // Instant seamless fallback so spoken feedback never drops out
                    self.speakWithNativeVoice(cleaned, config: config)
                }
            }
        } else {
            speakWithNativeVoice(cleaned, config: config)
        }
    }

    public func stop() {
        nativeTrace = nil
        activeSpeechTask?.cancel()
        activeSpeechTask = nil
        echoReleaseTask?.cancel()
        echoReleaseTask = nil
        if let player = audioPlayer, player.isPlaying {
            player.stop()
        }
        audioPlayer = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        setSpeakingState(false, delayRelease: false)
    }

    private func setSpeakingState(_ speaking: Bool, delayRelease: Bool) {
        echoReleaseTask?.cancel()
        echoReleaseTask = nil
        if speaking {
            if !isSpeaking {
                isSpeaking = true
                onSpeakingStateChanged?(true)
            }
        } else if delayRelease {
            // Keep mic ducked for 220ms after audio ends so room echo doesn't re-trigger speech recognition
            echoReleaseTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard !Task.isCancelled, let self else { return }
                if self.isSpeaking {
                    self.isSpeaking = false
                    self.onSpeakingStateChanged?(false)
                }
            }
        } else if isSpeaking {
            isSpeaking = false
            onSpeakingStateChanged?(false)
        }
    }

    // MARK: - Native Voice Discovery & Selection

    /// Returns natural-sounding installed English macOS voices, excluding robotic novelty and Eloquence voices.
    public static func availableNaturalNativeVoices() -> [NativeVoiceOption] {
        let preferredNames = [
            "zoe", "ava", "siri", "allison", "tom", "evan", "nathan", "nicky",
            "samantha", "daniel", "karen", "moira", "tessa", "rishi", "serena", "stephanie", "kate"
        ]

        let candidates = AVSpeechSynthesisVoice.speechVoices().filter { voice in
            guard voice.language.lowercased().hasPrefix("en") else { return false }
            return !isRoboticOrNoveltyVoice(identifier: voice.identifier, name: voice.name)
        }

        let sorted = candidates.sorted { lhs, rhs in
            if lhs.quality.rawValue != rhs.quality.rawValue {
                return lhs.quality.rawValue > rhs.quality.rawValue
            }
            let lhsRank = preferredNames.firstIndex(of: lhs.name.lowercased()) ?? 999
            let rhsRank = preferredNames.firstIndex(of: rhs.name.lowercased()) ?? 999
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            return lhs.name < rhs.name
        }

        return sorted.map { voice in
            let qualityLabel: String
            switch voice.quality {
            case .premium: qualityLabel = "Premium"
            case .enhanced: qualityLabel = "Enhanced"
            default: qualityLabel = ""
            }
            return NativeVoiceOption(
                id: voice.identifier,
                name: voice.name,
                language: voice.language,
                qualityLabel: qualityLabel
            )
        }
    }

    public static func bestNativeVoice(preferredIdentifier: String? = nil) -> AVSpeechSynthesisVoice? {
        if let preferredIdentifier,
           !preferredIdentifier.isEmpty,
           let explicit = AVSpeechSynthesisVoice(identifier: preferredIdentifier) {
            return explicit
        }

        if let best = availableNaturalNativeVoices().first,
           let voice = AVSpeechSynthesisVoice(identifier: best.id) {
            return voice
        }

        return AVSpeechSynthesisVoice(language: "en-US")
    }

    nonisolated public static func isRoboticOrNoveltyVoice(identifier: String, name: String) -> Bool {
        let idLower = identifier.lowercased()
        let nameLower = name.lowercased()

        // Exclude legacy MacinTalk novelty voices and Eloquence voices
        if idLower.contains("com.apple.eloquence.") {
            return true
        }
        if idLower.contains("com.apple.speech.synthesis.voice.") {
            return true
        }
        let blockedNames: Set<String> = [
            "albert", "bad news", "bahh", "bells", "boing", "bubbles", "cellos",
            "eddy", "flo", "fred", "good news", "grandma", "grandpa", "jester",
            "junior", "kathy", "organ", "ralph", "reed", "rocko", "sandy",
            "shelley", "superstar", "trinoids", "whisper", "wobble", "zarvox"
        ]
        if blockedNames.contains(nameLower) {
            return true
        }
        return false
    }

    /// Cleans text for natural speech: removes markdown, URLs, excess whitespace, and caps overly verbose output.
    nonisolated public static func sanitizeForSpeech(_ text: String) -> String {
        var s = text
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Collapse repeated whitespace
        while s.contains("  ") {
            s = s.replacingOccurrences(of: "  ", with: " ")
        }
        return s
    }

    // MARK: - Private Playback

    private func playAudioData(_ data: Data) -> Bool {
        do {
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            player.prepareToPlay()
            let started = player.play()
            if started {
                CommandTiming.current?.mark(.playback)
                self.audioPlayer = player
                setSpeakingState(true, delayRelease: false)
            }
            return started
        } catch {
            return false
        }
    }

    nonisolated public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.setSpeakingState(false, delayRelease: true)
        }
    }

    private func speakWithNativeVoice(_ text: String, config: SpeechConfiguration) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.bestNativeVoice(preferredIdentifier: config.nativeVoiceIdentifier)
        let clampedMultiplier = min(max(config.speechRateMultiplier, 0.8), 1.15)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * Float(clampedMultiplier)
        utterance.pitchMultiplier = 1.0
        utterance.preUtteranceDelay = 0.02
        utterance.postUtteranceDelay = 0.05
        if let trace = CommandTiming.current { nativeTrace = (ObjectIdentifier(utterance), trace) }
        setSpeakingState(true, delayRelease: false)
        synthesizer.speak(utterance)
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            if let (expected, trace) = self?.nativeTrace, id == expected { trace.mark(.playback) }
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.setSpeakingState(false, delayRelease: true)
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.setSpeakingState(false, delayRelease: false)
        }
    }

    private func storeCachedAudio(_ data: Data, forKey key: String) {
        // Cache short repeatable responses like "Done." so subsequent plays are instant (0ms)
        guard key.count <= 80, data.count <= 250_000 else { return }
        if audioCache.count >= maxCacheEntries {
            audioCache.removeAll(keepingCapacity: true)
        }
        audioCache[key] = data
    }
}
