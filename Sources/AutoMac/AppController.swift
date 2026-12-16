import AutoMacCore
import Combine
import Foundation
import SwiftUI

public struct AgentResponseCard: Identifiable, Equatable {
    public let id = UUID()
    public let text: String
    public let isInformational: Bool
}

@MainActor
public final class AppController: ObservableObject {
    @Published private(set) var settingUp: Bool
    private var resumeListening = false
    public let settings: SettingsStore
    public let permissions: PermissionManager
    public let voice: VoiceRecognitionService
    public let orchestrator: AgentOrchestrator

    @Published public var commandInputText: String = ""
    @Published public var hudVisible: Bool = false
    @Published public var hudExpanded: Bool = false
    @Published public var alwaysListeningActive: Bool = false
    @Published public var activeResponseCard: AgentResponseCard?
    @Published public var voiceErrorMessage: String?
    @Published public private(set) var history: [CommandTiming] = []

    private var submitTask: Task<Void, Never>?
    private var autoResumeTask: Task<Void, Never>?
    private var responseDismissTask: Task<Void, Never>?
    private var listeningID: UUID?
    private var heldID: UUID?

    private let speechFeedback: SpeechFeedbackService
    private let hotkeyManager: GlobalHotkeyManager
    private let cursorOverlay: AgentCursorOverlay
    private var hudController: FloatingHUDController?
    private var cancellables: Set<AnyCancellable> = []

    public init() {
        let settings = SettingsStore()
        let permissions = PermissionManager()
        let voice = VoiceRecognitionService()
        let speechFeedback = SpeechFeedbackService(configurationProvider: { settings.speechConfiguration })
        let hotkeyManager = GlobalHotkeyManager()
        let cursorOverlay = AgentCursorOverlay()

        self.settingUp = Onboarding.required(settings)
        self.settings = settings
        self.permissions = permissions
        self.voice = voice
        self.speechFeedback = speechFeedback
        self.hotkeyManager = hotkeyManager
        self.cursorOverlay = cursorOverlay

        self.orchestrator = AgentOrchestrator(
            screenCapture: ScreenCaptureService(),
            actionExecutor: MacActionExecutor(),
            configurationProvider: { settings.agentConfiguration },
            decisionProviderBuilder: { try settings.makeActiveProvider() },
            actionVerifierBuilder: { settings.makeActiveVerifier() },
            completionSummarizerBuilder: { settings.makeActiveCompletionSummarizer() },
            fastOSDeciderBuilder: { settings.makeActiveFastOSDecider() },
            textPayloadExtractorBuilder: { settings.makeActiveTextPayloadExtractor() },
            onSpeak: { text in speechFeedback.speak(text) },
            onCursorCue: { cue in cursorOverlay.perform(cue) }
        )

        self.orchestrator.onBeginActionExecution = { [weak self] points in
            self?.hudController?.beginExecutionPassThrough(pointerScreenPoints: points) ?? false
        }
        self.orchestrator.onEndActionExecution = { [weak self] in
            guard let self else { return }
            self.hudController?.endExecutionPassThrough(shouldBeVisible: self.hudVisible)
        }

        // Duck mic ingestion while AutoMac itself speaks TTS so Always-Listening never triggers on its own voice
        self.speechFeedback.onSpeakingStateChanged = { [weak self] speaking in
            guard let self else { return }
            self.voice.setEchoDucking(speaking)
            if !speaking && self.alwaysListeningActive && !self.voice.isListening && !self.orchestrator.phase.isActive {
                self.scheduleAlwaysListeningResume(delayMs: 180)
            }
        }

        setupBindings()
    }

    public func attachHUDController(_ controller: FloatingHUDController) {
        self.hudController = controller
        if !settingUp { activateCommands(listen: settings.voiceMode == .alwaysListening) }
    }

    func beginReview() {
        resumeListening = alwaysListeningActive
        settingUp = true
        hotkeyManager.unregister()
        pauseAlwaysListening()
        cancelEverything()
        hideHUD()
    }

    func endSetup(cancelled: Bool = false) {
        settingUp = false
        activateCommands(listen: cancelled ? resumeListening : settings.voiceMode == .alwaysListening)
    }

    private func activateCommands(listen: Bool) {
        _ = TargetAppTracker.shared
        setupHotkey()
        if listen { startAlwaysListening() }
    }

    public func startAlwaysListening() {
        guard !settingUp else { return }
        alwaysListeningActive = true
        if !hudVisible {
            hudExpanded = false
        }
        showHUD()
        if !orchestrator.phase.isActive && !voice.isListening {
            startVoiceListening(pushToTalk: false, continuous: true)
        }
    }

    public func pauseAlwaysListening() {
        alwaysListeningActive = false
        autoResumeTask?.cancel()
        autoResumeTask = nil
        if voice.isListening {
            cancelEverything()
        }
    }

    public func toggleAlwaysListening() {
        if alwaysListeningActive {
            pauseAlwaysListening()
        } else {
            settings.voiceMode = .alwaysListening
            startAlwaysListening()
        }
    }

    public func dismissResponseCard() {
        responseDismissTask?.cancel()
        responseDismissTask = nil
        activeResponseCard = nil
    }

    public func clearConversation() {
        orchestrator.clearConversation()
        dismissResponseCard()
    }

    public func replayResponseCard() {
        guard let card = activeResponseCard else { return }
        speechFeedback.speak(card.text)
    }

    private func presentResponseCard(text: String, isInformational: Bool) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        responseDismissTask?.cancel()
        activeResponseCard = AgentResponseCard(text: cleaned, isInformational: isInformational)
        let extraSeconds = min(12, max(0, (cleaned.count - 140) / 35))
        let dismissSeconds = UInt64(14 + extraSeconds)
        responseDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: dismissSeconds * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.activeResponseCard = nil
        }
    }

    private func scheduleAlwaysListeningResume(delayMs: UInt64 = 350) {
        autoResumeTask?.cancel()
        guard alwaysListeningActive else { return }
        autoResumeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            guard !Task.isCancelled, let self, self.alwaysListeningActive else { return }
            guard !self.voice.isListening, !self.orchestrator.phase.isActive, !self.speechFeedback.isSpeaking else { return }
            self.startVoiceListening(pushToTalk: false, continuous: true)
        }
    }

    public func showHUD() {
        guard !settingUp else { return }
        hudVisible = true
        hudController?.show()
    }

    public func hideHUD() {
        hudVisible = false
        hudExpanded = false
        hudController?.hide()
    }

    public func toggleHUD() {
        if hudVisible {
            hideHUD()
        } else {
            showHUD()
        }
    }

    public func toggleVoiceListening() {
        if voice.isListening && !voice.isFinishing {
            finishListeningAndExecute()
        } else {
            startVoiceListening()
        }
    }

    private func begin(_ input: CommandTiming.Input) -> CommandTiming {
        submitTask?.cancel()
        submitTask = nil
        if let listeningID, history.first?.id == listeningID { history.first?.mark(.cancelled) }
        listeningID = nil
        heldID = nil
        voiceErrorMessage = nil
        voice.cancelListening()
        speechFeedback.stop()
        orchestrator.stop()
        cursorOverlay.hideImmediately()
        hudController?.endExecutionPassThrough(shouldBeVisible: hudVisible)
        let trace = CommandTiming(input)
        history = [trace] + history.prefix(99)
        showHUD()
        return trace
    }

    public func startVoiceListening(pushToTalk: Bool = false, continuous: Bool = false) {
        guard !settingUp else { return }
        autoResumeTask?.cancel()
        let trace = begin(pushToTalk ? .pushToTalk : .toggle)
        listeningID = trace.id
        if pushToTalk { heldID = trace.id }
        orchestrator.setListeningPhase()
        let useAutoCommit = continuous || (settings.voiceMode == .alwaysListening && !pushToTalk)
        voice.startListening(trace: trace, autoCommitOnSilence: useAutoCommit)
    }

    public func finishListeningAndExecute() {
        voice.stopListening()
    }

    private func finishVoice(_ id: UUID, _ result: VoiceRecognitionService.Result) {
        guard let trace = history.first, trace.id == id, listeningID == id else { return }
        heldID = nil
        listeningID = nil
        orchestrator.resetToIdle()

        switch result {
        case .submit(let text):
            if alwaysListeningActive && VoiceRecognitionService.isAmbientFillerUtterance(text) {
                trace.mark(.empty)
                scheduleAlwaysListeningResume(delayMs: 120)
                return
            }
            commandInputText = text
            hudController?.resignFocus()
            orchestrator.run(
                goal: text,
                trace: trace,
                localRouting: settings.localRouting
            )
        case .review(let text):
            trace.mark(.review)
            commandInputText = text
            voiceErrorMessage = "Check the last words and press Return to run."
            if alwaysListeningActive { scheduleAlwaysListeningResume(delayMs: 1800) }
        case .empty:
            trace.mark(.empty)
            if alwaysListeningActive {
                scheduleAlwaysListeningResume(delayMs: 120)
            }
        case .failure(let message):
            trace.mark(.failed)
            voiceErrorMessage = message
            permissions.refresh()
            if alwaysListeningActive {
                scheduleAlwaysListeningResume(delayMs: 1600)
            }
        }
    }

    public func cancelEverything() {
        if listeningID != nil { history.first?.mark(.cancelled) }
        submitTask?.cancel()
        submitTask = nil
        listeningID = nil
        heldID = nil
        voice.cancelListening()
        speechFeedback.stop()
        orchestrator.stop()
        cursorOverlay.hideImmediately()
        hudController?.endExecutionPassThrough(shouldBeVisible: hudVisible)
    }

    public func testSpeechVoice() {
        speechFeedback.speak("Done. Everything is set up and ready.")
    }

    public func submitCommand(_ text: String? = nil) {
        guard !settingUp else { return }
        let goal = (text ?? commandInputText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { return }
        let trace = begin(.typed)
        trace.mark(.release, at: 0)
        commandInputText = goal
        submitTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.history.first === trace else { return }
            self.hudController?.resignFocus()
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                _ = await TargetAppTracker.shared.ensureTargetAppFocused()
            }
            guard !Task.isCancelled, self.history.first === trace else { return }
            self.orchestrator.run(goal: goal, trace: trace, localRouting: self.settings.localRouting)
        }
    }

    public var menuBarSymbolName: String {
        switch orchestrator.phase {
        case .idle:
            return "waveform.circle"
        case .listening:
            return "mic.circle.fill"
        case .capturingScreen, .deciding:
            return "brain.head.profile"
        case .awaitingConfirmation:
            return "exclamationmark.shield.fill"
        case .executing, .verifying:
            return "bolt.circle.fill"
        case .completed:
            return "checkmark.circle.fill"
        case .failed:
            return "exclamationmark.triangle.fill"
        }
    }

    // MARK: - Private Setup

    private func setupBindings() {
        voice.onRevision = { [weak self] id, text in
            guard let self, self.listeningID == id else { return }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && self.activeResponseCard != nil {
                self.dismissResponseCard()
            }
        }
        voice.onFinish = { [weak self] id, result in self?.finishVoice(id, result) }

        settings.$hotkeyPreset
            .dropFirst()
            .sink { [weak self] preset in
                guard let self, !self.settingUp else { return }
                self.hotkeyManager.register(preset: preset)
            }
            .store(in: &cancellables)

        settings.$voiceMode
            .dropFirst()
            .sink { [weak self] mode in
                guard let self, !self.settingUp else { return }
                if mode == .alwaysListening {
                    self.startAlwaysListening()
                } else {
                    self.pauseAlwaysListening()
                }
            }
            .store(in: &cancellables)

        orchestrator.$lastCompletionResult
            .compactMap { $0 }
            .sink { [weak self] completion in
                guard let self, completion.isInformational else { return }
                self.presentResponseCard(text: completion.displaySummary, isInformational: true)
                self.showHUD()
            }
            .store(in: &cancellables)

        orchestrator.$phase
            .dropFirst()
            .sink { [weak self] newPhase in
                guard let self else { return }
                if case .awaitingConfirmation = newPhase {
                    self.showHUD()
                }
                switch newPhase {
                case .completed, .failed:
                    if self.alwaysListeningActive {
                        let delay: UInt64 = self.speechFeedback.isSpeaking ? 900 : 350
                        self.scheduleAlwaysListeningResume(delayMs: delay)
                    }
                default:
                    break
                }
            }
            .store(in: &cancellables)

        orchestrator.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        voice.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        permissions.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        settings.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    private func setupHotkey() {
        hotkeyManager.onKeyDown = { [weak self] in
            guard let self, !self.settingUp else { return }
            switch self.settings.voiceMode {
            case .alwaysListening:
                if !self.hudVisible {
                    self.hudExpanded = false
                    if self.alwaysListeningActive {
                        self.showHUD()
                        if !self.orchestrator.phase.isActive && !self.voice.isListening {
                            self.startVoiceListening(pushToTalk: false, continuous: true)
                        }
                    } else {
                        self.startAlwaysListening()
                    }
                } else if self.orchestrator.phase.isActive && !self.voice.isListening {
                    self.cancelEverything()
                } else {
                    self.hudExpanded = false
                    self.toggleAlwaysListening()
                }
            case .pushToTalk:
                self.hudExpanded = false
                if !self.voice.isListening || self.voice.isFinishing {
                    self.startVoiceListening(pushToTalk: true)
                }
            case .toggle:
                if !self.hudVisible {
                    self.hudExpanded = false
                }
                if self.voice.isFinishing {
                    self.hudExpanded = false
                    self.startVoiceListening()
                } else if self.voice.isListening {
                    self.finishListeningAndExecute()
                } else if self.orchestrator.phase.isActive {
                    self.cancelEverything()
                } else {
                    self.hudExpanded = false
                    self.startVoiceListening()
                }
            }
        }

        hotkeyManager.onKeyUp = { [weak self] in
            guard let self else { return }
            guard let held = self.heldID, held == self.listeningID else { return }
            self.heldID = nil
            self.voice.stopListening()
        }

        hotkeyManager.register(preset: settings.hotkeyPreset)
    }
}
