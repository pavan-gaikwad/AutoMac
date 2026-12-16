import AVFoundation
import Foundation
import Speech

public enum VoiceRecognitionError: LocalizedError, Sendable {
    case recognizerUnavailable
    case permissionDenied(String)
    case audioEngineFailed(String)

    public var errorDescription: String? {
        switch self {
        case .recognizerUnavailable:
            return "macOS Speech Recognizer is not available for the current locale."
        case .permissionDenied(let detail):
            return detail
        case .audioEngineFailed(let detail):
            return "Could not start microphone capture: \(detail)"
        }
    }
}

/// @impl LOW_LATENCY.commit
/// Recognition and the user's stop signal can arrive in either order.
struct SpeechCommitGate {
    enum State { case starting, listening, finishing, ended }
    private(set) var state = State.starting
    private(set) var text = ""
    private(set) var final = false
    enum Outcome: Equatable { case submit(String), review(String), empty }
    mutating func ready() { if state == .starting { state = .listening } }
    mutating func update(_ value: String, final: Bool) -> Outcome? {
        guard state == .listening || state == .finishing, !self.final else { return nil }
        text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        self.final = final
        return state == .finishing && final ? resolve() : nil
    }
    mutating func stop() -> Outcome? {
        guard state == .starting || state == .listening else { return nil }
        if state == .starting { state = .ended; return .empty }
        state = .finishing
        return final ? resolve() : nil
    }
    var unstable: Bool {
        let words = text.lowercased().split { !$0.isLetter }
        return ["actually", "instead", "and", "then", "for", "but", "no", "the", "in", "to"].contains(words.last ?? "")
    }
    mutating func resolve() -> Outcome? {
        guard state != .ended else { return nil }
        state = .ended
        if text.isEmpty { return .empty }
        // Submit complete transcripts cleanly even if SFSpeechRecognizer didn't emit isFinal before the grace window;
        // only hold for manual review when the transcript stopped mid-phrase on an unstable trailing word.
        return !unstable ? .submit(text) : .review(text)
    }
}

/// Captures microphone audio and performs native macOS speech recognition (preferring on-device).
@MainActor
public final class VoiceRecognitionService: ObservableObject {
    @Published public private(set) var isListening = false
    @Published public private(set) var liveTranscript = ""
    @Published public private(set) var audioLevel: Float = 0
    @Published public private(set) var lastError: String?

    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let speechRecognizer: SFSpeechRecognizer?

    public init(locale: Locale = .current) {
        self.speechRecognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    public enum Result { case submit(String), review(String), empty, failure(String) }
    public var onFinish: ((UUID, Result) -> Void)?
    public var onRevision: ((UUID, String) -> Void)?
    private var session: CommandTiming?
    private var gate = SpeechCommitGate()
    private var timeout: Task<Void, Never>?
    private var silenceTimer: Task<Void, Never>?
    private var rotationTimer: Task<Void, Never>?
    private var autoCommitOnSilence = false
    private var silenceTimeoutMs = 780
    private let echoDuckFlag = AtomicBoolBox()
    private let voiceActivityGate = AudioVoiceActivityGate()
    private var audioConfigObserver: NSObjectProtocol?
    public private(set) var isEchoCancellationActive = false
    public var isFinishing: Bool { gate.state == .finishing }

    /// Temporarily ignores mic audio while AutoMac's own TTS is speaking (prevents echo feedback loops).
    public func setEchoDucking(_ ducked: Bool) {
        echoDuckFlag.set(ducked)
        if ducked {
            voiceActivityGate.reset()
            audioLevel = 0
        }
    }

    public func startListening(
        trace: CommandTiming,
        autoCommitOnSilence: Bool = false,
        silenceTimeoutMs: Int = 780
    ) {
        cancelListening()
        session = trace
        gate = SpeechCommitGate()
        self.autoCommitOnSilence = autoCommitOnSilence
        self.silenceTimeoutMs = silenceTimeoutMs
        isListening = true
        lastError = nil
        Task { [weak self] in
            guard let self, self.session === trace else { return }
            do { try await self.startAudio(trace) }
            catch { self.finish(trace, .failure(error.localizedDescription)) }
        }
    }

    private func startAudio(_ trace: CommandTiming) async throws {
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            throw VoiceRecognitionError.recognizerUnavailable
        }

        let micAuthorized = await ensureMicrophoneAccess()
        guard session === trace else { return }
        guard micAuthorized else {
            throw VoiceRecognitionError.permissionDenied(
                "Microphone permission is required. Enable AutoMac in System Settings > Privacy & Security > Microphone."
            )
        }

        let speechAuthorized = await ensureSpeechAccess()
        guard session === trace else { return }
        guard speechAuthorized else {
            throw VoiceRecognitionError.permissionDenied(
                "Speech Recognition permission is required. Enable AutoMac in System Settings > Privacy & Security > Speech Recognition."
            )
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.recognitionRequest = request
        self.voiceActivityGate.reset()

        let inputNode = audioEngine.inputNode
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        inputNode.removeTap(onBus: 0)

        // Enable macOS hardware Acoustic Echo Cancellation (VoiceProcessingIO) so audio playing out of
        // the MacBook speakers (YouTube, Apple Music, Spotify, Zoom, etc.) is subtracted from the mic feed
        // before speech recognition ever sees it, while keeping background media un-ducked.
        configureVoiceProcessing(on: inputNode, enable: true)

        let useNoiseGate = autoCommitOnSilence
        let onAudioLevel: @Sendable (Float) -> Void = { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, self.session === trace, self.gate.state == .listening else { return }
                trace.mark(.audio)
                if level > 0.08 { trace.mark(.lastVoice) }
                self.audioLevel = level
            }
        }

        // Install audio tap with format: nil so Apple Silicon 9-channel VPIO formats never throw a format mismatch;
        // the tap extracts channel 0 into a clean 1-channel mono PCM buffer for SFSpeechAudioBufferRecognitionRequest.
        Self.installAudioTap(
            on: inputNode,
            request: request,
            echoDuckFlag: echoDuckFlag,
            voiceGate: useNoiseGate ? voiceActivityGate : nil,
            onLevel: onAudioLevel
        )

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            if inputNode.isVoiceProcessingEnabled {
                // Graceful fallback for unusual Bluetooth/virtual audio devices that reject VoiceProcessingIO start
                inputNode.removeTap(onBus: 0)
                audioEngine.stop()
                configureVoiceProcessing(on: inputNode, enable: false)
                audioEngine.reset()
                Self.installAudioTap(
                    on: audioEngine.inputNode,
                    request: request,
                    echoDuckFlag: echoDuckFlag,
                    voiceGate: useNoiseGate ? voiceActivityGate : nil,
                    onLevel: onAudioLevel
                )
                audioEngine.prepare()
                do {
                    try audioEngine.start()
                } catch {
                    throw VoiceRecognitionError.audioEngineFailed(error.localizedDescription)
                }
            } else {
                throw VoiceRecognitionError.audioEngineFailed(error.localizedDescription)
            }
        }
        isEchoCancellationActive = audioEngine.inputNode.isVoiceProcessingEnabled
        installAudioConfigObserver(for: trace)

        gate.ready()

        // In continuous Always-Listening mode, transparently rotate Apple's ~60s SFSpeechRecognizer task
        // during quiet moments at 48s so ambient listening stays alive indefinitely.
        if autoCommitOnSilence {
            rotationTimer?.cancel()
            rotationTimer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 48_000_000_000)
                guard !Task.isCancelled, let self, self.session === trace, self.gate.state == .listening else { return }
                if self.liveTranscript.isEmpty {
                    self.finish(trace, .empty)
                }
            }
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errorMessage = error?.localizedDescription

            Task { @MainActor [weak self] in
                guard let self, self.session === trace, !self.gate.final else { return }
                if let transcript {
                    trace.mark(isFinal ? .final : .partial)
                    let outcome = self.gate.update(transcript, final: isFinal)
                    self.liveTranscript = self.gate.text
                    if isFinal {
                        self.silenceTimer?.cancel()
                        self.endAudio()
                    } else if self.gate.state == .listening {
                        self.onRevision?(trace.id, self.liveTranscript)
                        if self.autoCommitOnSilence && !self.liveTranscript.isEmpty {
                            self.armSilenceCommitTimer(for: trace)
                        }
                    }
                    if let outcome { self.deliver(trace, outcome) }
                }
                if let errorMessage, !self.gate.final {
                    // In continuous always-listening mode, silence/no-speech errors simply rotate cleanly
                    if self.autoCommitOnSilence && self.liveTranscript.isEmpty {
                        self.finish(trace, .empty)
                    } else {
                        self.finish(trace, .failure(errorMessage))
                    }
                }
            }
        }
    }

    private func armSilenceCommitTimer(for trace: CommandTiming) {
        silenceTimer?.cancel()
        let waitMs = gate.unstable ? max(silenceTimeoutMs + 550, 1350) : silenceTimeoutMs
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(waitMs))
            guard !Task.isCancelled, let self, self.session === trace, self.gate.state == .listening else { return }
            guard !self.liveTranscript.isEmpty else { return }
            self.stopListening()
        }
    }

    /// Filters out short non-command ambient filler utterances (e.g. "okay", "yeah", "hmm") in Always-Listening mode
    /// while preserving single-word direct commands like "pause", "resume", "stop", "mute", "cancel".
    nonisolated public static func isAmbientFillerUtterance(_ text: String) -> Bool {
        let cleaned = text.lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        guard !cleaned.isEmpty else { return true }

        let singleWordCommands: Set<String> = [
            "pause", "resume", "unpause", "play", "stop", "mute", "unmute", "cancel", "undo", "redo", "back", "forward", "reload", "refresh"
        ]
        let words = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count == 1 {
            return !singleWordCommands.contains(words[0])
        }
        let fillerPhrases: Set<String> = [
            "thank you", "thanks", "okay", "ok", "oh okay", "all right", "alright",
            "yeah", "yes", "no", "nope", "uh huh", "mm hmm", "hey", "hello", "hi",
            "one second", "hold on", "wait a second", "done", "nice", "cool", "got it"
        ]
        return fillerPhrases.contains(cleaned)
    }

    public func stopListening() {
        guard let trace = session, !isFinishing else { return }
        trace.mark(.release)
        let outcome = gate.stop()
        endAudio()
        if let outcome { deliver(trace, outcome); return }
        let delay = gate.unstable || gate.text.isEmpty ? 500 : 200
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled, let self, self.session === trace,
                  let outcome = self.gate.resolve() else { return }
            self.deliver(trace, outcome)
        }
    }

    private func deliver(_ trace: CommandTiming, _ outcome: SpeechCommitGate.Outcome) {
        switch outcome {
        case .submit(let text): finish(trace, .submit(text))
        case .review(let text): finish(trace, .review(text))
        case .empty: finish(trace, .empty)
        }
    }

    private func finish(_ trace: CommandTiming, _ result: Result) {
        guard session === trace else { return }
        cancelListening()
        if case .failure(let message) = result { lastError = message }
        onFinish?(trace.id, result)
    }

    public func cancelListening() {
        session = nil
        timeout?.cancel()
        timeout = nil
        silenceTimer?.cancel()
        silenceTimer = nil
        rotationTimer?.cancel()
        rotationTimer = nil
        endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        isListening = false
        liveTranscript = ""
    }

    private func endAudio() {
        if let observer = audioConfigObserver {
            NotificationCenter.default.removeObserver(observer)
            audioConfigObserver = nil
        }
        if audioEngine.isRunning { audioEngine.stop() }
        if recognitionRequest != nil { audioEngine.inputNode.removeTap(onBus: 0) }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        voiceActivityGate.reset()
        audioLevel = 0
    }

    private func configureVoiceProcessing(on inputNode: AVAudioInputNode, enable: Bool) {
        if inputNode.isVoiceProcessingEnabled != enable {
            do {
                try inputNode.setVoiceProcessingEnabled(enable)
            } catch {
                return
            }
        }
        guard enable, inputNode.isVoiceProcessingEnabled else { return }
        inputNode.isVoiceProcessingBypassed = false
        // Keep AGC disabled so VPIO does not pump quiet residual speaker bleed up to speech volume during pauses.
        inputNode.isVoiceProcessingAGCEnabled = false
        // Keep user's music/videos at normal volume while hardware AEC cancels speaker playback from the mic feed.
        inputNode.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
            enableAdvancedDucking: false,
            duckingLevel: .min
        )
    }

    private func installAudioConfigObserver(for trace: CommandTiming) {
        if let existing = audioConfigObserver {
            NotificationCenter.default.removeObserver(existing)
        }
        audioConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.session === trace, self.gate.state == .listening else { return }
                // Audio device route changed (e.g. headphones plugged/unplugged); rotate cleanly to re-bind AEC
                if self.autoCommitOnSilence && self.liveTranscript.isEmpty {
                    self.finish(trace, .empty)
                }
            }
        }
    }

    nonisolated private static func installAudioTap(
        on node: AVAudioInputNode,
        request: SFSpeechAudioBufferRecognitionRequest,
        echoDuckFlag: AtomicBoolBox,
        voiceGate: AudioVoiceActivityGate?,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            if echoDuckFlag.get() {
                voiceGate?.reset()
                onLevel(0)
                return
            }
            guard let monoBuffer = extractMonoPCMBuffer(from: buffer) else { return }
            let rms = computeRawRMS(from: monoBuffer)
            if let voiceGate {
                let forwarded = voiceGate.process(buffer: monoBuffer, rms: rms)
                if forwarded.isEmpty {
                    onLevel(0)
                    return
                }
                for buf in forwarded {
                    request.append(buf)
                }
            } else {
                request.append(monoBuffer)
            }
            onLevel(normalizeRMSLevel(rms))
        }
    }

    /// Extracts channel 0 from multi-channel VoiceProcessingIO buffers (such as 9-channel aggregate
    /// buffers on Apple Silicon) into an owned 1-channel mono Float32 PCM buffer for SFSpeechRecognizer.
    nonisolated public static func extractMonoPCMBuffer(from buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frameCount = buffer.frameLength
        guard frameCount > 0, buffer.format.sampleRate > 0 else { return nil }
        guard let monoFormat = AVAudioFormat(
            standardFormatWithSampleRate: buffer.format.sampleRate,
            channels: 1
        ) else {
            return nil
        }
        guard let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: frameCount) else {
            return nil
        }
        monoBuffer.frameLength = frameCount
        guard let src = buffer.floatChannelData?[0],
              let dst = monoBuffer.floatChannelData?[0] else {
            return nil
        }
        memcpy(dst, src, Int(frameCount) * MemoryLayout<Float>.size)
        return monoBuffer
    }

    nonisolated static func computeRawRMS(from buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<frameCount {
            let sample = channelData[i]
            sum += sample * sample
        }
        return sqrt(sum / Float(frameCount))
    }

    nonisolated private static func normalizeRMSLevel(_ rms: Float) -> Float {
        // Map typical voice RMS (0.0025 .. 0.14) smoothly into 0..1
        return min(max((rms - 0.0025) / 0.12, 0), 1)
    }

    private func ensureMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    private func ensureSpeechAccess() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }
}

private final class AtomicBoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

/// Pre-roll + hangover RMS voice activity gate used in continuous Always-Listening mode
/// to suppress faint residual speaker bleed without clipping the start or end of user speech.
public final class AudioVoiceActivityGate: @unchecked Sendable {
    private let lock = NSLock()
    private let openThresholdRMS: Float
    private let hangoverSeconds: Double
    private let preRollCapacity: Int
    private var preRoll: [AVAudioPCMBuffer] = []
    private var remainingHangoverSeconds: Double = 0
    private var isOpen = false

    public init(
        openThresholdRMS: Float = 0.0025,
        hangoverSeconds: Double = 1.35,
        preRollCapacity: Int = 3
    ) {
        self.openThresholdRMS = openThresholdRMS
        self.hangoverSeconds = hangoverSeconds
        self.preRollCapacity = max(0, preRollCapacity)
    }

    public func reset() {
        lock.lock()
        preRoll.removeAll(keepingCapacity: true)
        remainingHangoverSeconds = 0
        isOpen = false
        lock.unlock()
    }

    /// Processes an owned mono PCM buffer and returns the ordered buffers (if any) to feed to speech recognition.
    public func process(buffer: AVAudioPCMBuffer, rms: Float) -> [AVAudioPCMBuffer] {
        lock.lock()
        defer { lock.unlock() }

        let duration = buffer.format.sampleRate > 0
            ? Double(buffer.frameLength) / buffer.format.sampleRate
            : 0.1

        if rms >= openThresholdRMS {
            remainingHangoverSeconds = hangoverSeconds
            if !isOpen {
                isOpen = true
                var flushed = preRoll
                preRoll.removeAll(keepingCapacity: true)
                flushed.append(buffer)
                return flushed
            }
            return [buffer]
        }

        if isOpen {
            remainingHangoverSeconds -= duration
            if remainingHangoverSeconds <= 0 {
                isOpen = false
                remainingHangoverSeconds = 0
            }
            return [buffer]
        }

        if preRollCapacity > 0 {
            if preRoll.count >= preRollCapacity {
                preRoll.removeFirst(preRoll.count - preRollCapacity + 1)
            }
            preRoll.append(buffer)
        }
        return []
    }
}
