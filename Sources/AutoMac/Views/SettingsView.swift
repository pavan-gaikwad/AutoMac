import AutoMacCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var controller: AppController

    var body: some View {
        TabView {
            ModelSettingsTab(settings: controller.settings)
                .tabItem { Label("Decision Model", systemImage: "brain") }

            VoiceSettingsTab(settings: controller.settings, onTestVoice: { controller.testSpeechVoice() })
                .tabItem { Label("Voice & Hotkey", systemImage: "mic") }

            SafetySettingsTab(settings: controller.settings)
                .tabItem { Label("Safety & Agent", systemImage: "shield.lefthalf.filled") }

            ShortcutHelpTab(settings: controller.settings)
                .tabItem { Label("Shortcuts", systemImage: "text.bubble") }

            PermissionsSettingsTab(permissions: controller.permissions)
                .tabItem { Label("Permissions", systemImage: "checkmark.shield") }
        }
        .padding(20)
        .frame(width: 600, height: 600)
    }
}

struct ShortcutHelpTab: View {
    @ObservedObject var settings: SettingsStore
    @State private var query = ""
    @State private var examples: [ShortcutCatalog.Example] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What can I say?").font(.title2.bold())
            Text(settings.localRouting
                 ? "Local commands run directly on your Mac with zero model calls."
                 : "Local routing is off. Enable it in Voice & Hotkey for instant local execution.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Search apps, folders, settings or sites", text: $query)
                .textFieldStyle(.roundedBorder)
            let matches = examples.filter { $0.matches(query.trimmingCharacters(in: .whitespacesAndNewlines)) }
            List(matches) { entry in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.phrase).fontWeight(.medium)
                        Text(([entry.category] + entry.aliases.filter { !entry.phrase.contains($0) }).joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    let local = settings.localRouting && entry.local
                    Text(local ? "Local" : "Decision Model")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(local ? Color.accentColor : .secondary)
                }
                .padding(.vertical, 4)
            }
            .overlay {
                if matches.isEmpty { Text("No matching shortcuts").foregroundStyle(.secondary) }
            }
            .listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(14)
        .onAppear { examples = ShortcutCatalog.examples() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            examples = ShortcutCatalog.examples()
        }
    }
}

private struct ModelSettingsTab: View {
    @ObservedObject var settings: SettingsStore
    @State private var apiKeyDraft: String = ""
    @State private var confirmKeyRemoval = false
    @State private var customModelDraft: String = ""
    @State private var plannerModelDraft: String = ""
    @State private var answerModelDraft: String = ""
    @State private var extractorModelDraft: String = ""
    @State private var saveFeedback: String?

    var body: some View {
        Form {
            Section("OpenRouter Decision Model (/api/v1/decisions)") {
                Picker("Actions", selection: Binding(
                    get: { settings.activeModelName },
                    set: {
                        settings.setModelName($0)
                        customModelDraft = $0
                    }
                )) {
                    ForEach(settings.availableDecisionModels, id: \.self) { model in
                        Text(model).tag(model)
                    }
                }

                HStack {
                    TextField("Custom decision model slug (e.g. ~typesafe/jev-latest)", text: $customModelDraft)
                        .textFieldStyle(.roundedBorder)

                    Button("Apply") {
                        settings.setModelName(customModelDraft)
                        saveFeedback = "Active model: \(settings.activeModelName)"
                    }
                    .controlSize(.small)
                }

                Text("Low-cost single-pass decision model used for Fast OS routing and visual screen actions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Multi-Step Planner (Text-Only Micro-Decomposer)") {
                Toggle("Enable multi-step micro-planner", isOn: $settings.microPlannerEnabled)

                if settings.microPlannerEnabled {
                    Picker("Planning", selection: Binding(
                        get: { settings.plannerModelName },
                        set: {
                            settings.plannerModelName = $0
                            plannerModelDraft = $0
                        }
                    )) {
                        ForEach(availablePlannerModels, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }

                    HStack {
                        TextField("Custom Planning LLM slug (e.g. google/gemini-2.5-flash-lite)", text: $plannerModelDraft)
                            .textFieldStyle(.roundedBorder)
                        Button("Apply") {
                            let trimmed = plannerModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            settings.plannerModelName = trimmed
                            saveFeedback = "Planning LLM: \(trimmed)"
                        }
                        .controlSize(.small)
                    }
                }

                Text("Runs only for multi-step commands, follow-ups, or stall recovery (0ms on local & single-step actions). Breaks work into instant native steps plus scoped visual targets.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Text Helpers (OpenRouter Chat — Called Only When Text Is Needed)") {
                Picker("Answers", selection: Binding(
                    get: { settings.answerModelName },
                    set: {
                        settings.answerModelName = $0
                        answerModelDraft = $0
                    }
                )) {
                    ForEach(availableAnswerModels, id: \.self) { model in
                        Text(model).tag(model)
                    }
                }

                HStack {
                    TextField("Custom Answer LLM slug (e.g. google/gemini-2.5-flash)", text: $answerModelDraft)
                        .textFieldStyle(.roundedBorder)
                    Button("Apply") {
                        let trimmed = answerModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        settings.answerModelName = trimmed
                        saveFeedback = "Answer LLM: \(trimmed)"
                    }
                    .controlSize(.small)
                }

                Picker("Text extraction", selection: Binding(
                    get: { settings.extractorModelName },
                    set: {
                        settings.extractorModelName = $0
                        extractorModelDraft = $0
                    }
                )) {
                    ForEach(availableExtractorModels, id: \.self) { model in
                        Text(model).tag(model)
                    }
                }

                HStack {
                    TextField("Custom Extractor LLM slug (e.g. google/gemini-2.5-flash-lite)", text: $extractorModelDraft)
                        .textFieldStyle(.roundedBorder)
                    Button("Apply") {
                        let trimmed = extractorModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        settings.extractorModelName = trimmed
                        saveFeedback = "Extractor LLM: \(trimmed)"
                    }
                    .controlSize(.small)
                }

                Text("Answer LLM responds to screen questions. Query Micro-Extractor runs in parallel with screen capture only when typed text or follow-up resolution is required.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("API Key (OpenRouter)") {
                HStack {
                    SecureField("Paste OpenRouter API key...", text: $apiKeyDraft)
                        .textFieldStyle(.roundedBorder)
                    Button("Save to Keychain") {
                        do {
                            try settings.saveAPIKey(apiKeyDraft)
                            apiKeyDraft = ""
                            saveFeedback = "Saved to macOS Keychain."
                        } catch {
                            saveFeedback = error.localizedDescription
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                HStack(spacing: 8) {
                    statusPill
                    if settings.hasStoredKeychainKey() {
                        Button("Remove key…") { confirmKeyRemoval = true }
                            .confirmationDialog("Remove the saved OpenRouter key from this Mac?", isPresented: $confirmKeyRemoval, titleVisibility: .visible) {
                                Button("Remove key", role: .destructive) {
                                    do {
                                        try settings.saveAPIKey("")
                                        apiKeyDraft = ""
                                        saveFeedback = settings.hasStoredKeychainKey() ? "Could not remove key." : "Removed Keychain key."
                                    } catch { saveFeedback = error.localizedDescription }
                                }
                            }
                    }
                    Spacer()
                    if let saveFeedback {
                        Text(saveFeedback)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("You can also provide \(ModelProviderKind.openRouter.environmentVariableName) in your environment.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { syncFields() }
    }

    @ViewBuilder
    private var statusPill: some View {
        if settings.hasStoredKeychainKey() {
            Label("Key saved in Keychain", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        } else if settings.hasEnvironmentKey() {
            Label("Using \(ModelProviderKind.openRouter.environmentVariableName)", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.blue)
        } else {
            Label("No API key configured", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private var availablePlannerModels: [String] {
        var list = SettingsStore.suggestedChatLLMModels
        if !list.contains(settings.plannerModelName) && !settings.plannerModelName.isEmpty {
            list.insert(settings.plannerModelName, at: 0)
        }
        return list
    }

    private var availableAnswerModels: [String] {
        var list = SettingsStore.suggestedChatLLMModels
        if !list.contains(settings.answerModelName) && !settings.answerModelName.isEmpty {
            list.insert(settings.answerModelName, at: 0)
        }
        return list
    }

    private var availableExtractorModels: [String] {
        var list = SettingsStore.suggestedChatLLMModels
        if !list.contains(settings.extractorModelName) && !settings.extractorModelName.isEmpty {
            list.insert(settings.extractorModelName, at: 0)
        }
        return list
    }

    private func syncFields() {
        customModelDraft = settings.activeModelName
        plannerModelDraft = settings.plannerModelName
        answerModelDraft = settings.answerModelName
        extractorModelDraft = settings.extractorModelName
        apiKeyDraft = ""
        saveFeedback = nil
    }
}

private struct VoiceSettingsTab: View {
    @ObservedObject var settings: SettingsStore
    let onTestVoice: () -> Void

    private let nativeVoices = SpeechFeedbackService.availableNaturalNativeVoices()

    var body: some View {
        Form {
            Section("Voice Input") {
                Picker("Activation Mode", selection: $settings.voiceMode) {
                    ForEach(VoiceActivationMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)

                Toggle("Route exact commands locally (instant, $0)", isOn: $settings.localRouting)

                Picker("Global Hotkey", selection: $settings.hotkeyPreset) {
                    ForEach(HotkeyPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
            }

            Section("Spoken Feedback & Done Signal") {
                Toggle("Speak responses & done signal", isOn: $settings.speakResponses)

                if settings.speakResponses {
                    Picker("Voice Engine", selection: $settings.ttsEngineMode) {
                        ForEach(TTSEngineMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    if settings.ttsEngineMode == .openRouterNeural {
                        Picker("Neural Voice", selection: $settings.ttsNeuralPresetID) {
                            ForEach(NeuralVoicePreset.presets) { preset in
                                Text(preset.displayName).tag(preset.id)
                            }
                        }

                        if !settings.hasActiveAPIKey() {
                            Text("Add an OpenRouter API key in Decision Model settings to use neural voices; AutoMac will automatically fall back to your local macOS voice otherwise.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Text("Uses OpenRouter's /api/v1/audio/speech with instant local caching for \"Done.\" and automatic fallback to native macOS voice if offline.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Picker("macOS Voice", selection: $settings.ttsNativeVoiceIdentifier) {
                            Text("Automatic (Best Natural Voice)").tag("")
                            ForEach(nativeVoices) { voice in
                                Text(voice.displayName).tag(voice.id)
                            }
                        }

                        HStack {
                            Text("Speech Speed")
                            Slider(value: $settings.ttsSpeechRate, in: 0.82...1.12, step: 0.02)
                            Text(String(format: "%.2fx", settings.ttsSpeechRate))
                                .monospacedDigit()
                                .frame(width: 44, alignment: .trailing)
                        }

                        Text("Tip: Download Enhanced or Premium voices in macOS System Settings -> Accessibility -> Spoken Content for even warmer offline speech.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        Button {
                            onTestVoice()
                        } label: {
                            Label("Test Voice", systemImage: "speaker.wave.2.fill")
                        }
                        .controlSize(.small)
                        Spacer()
                        Text("Says \"Done.\" for actions, or answers your question directly.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct SafetySettingsTab: View {
    @ObservedObject var settings: SettingsStore

    var body: some View {
        Form {
            Stepper("Max decision steps per command: \(settings.maxSteps)", value: $settings.maxSteps, in: 3...30)

            HStack {
                Text("Pause after each action")
                Slider(value: $settings.postActionDelaySeconds, in: 0.1...1.5, step: 0.1)
                Text(String(format: "%.2fs", settings.postActionDelaySeconds))
                    .monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
            }

            Toggle("Skip the fixed pause for local links, folders and Settings", isOn: $settings.adaptiveDestinations)
            Toggle("Verify actions after execution", isOn: $settings.verifyActions)
            Toggle("Confirm potentially destructive actions (recommended)", isOn: $settings.confirmDestructiveActions)
            Toggle("Confirm before EVERY action (step-by-step approval)", isOn: $settings.confirmEveryAction)
        }
        .formStyle(.grouped)
    }
}

private struct PermissionsSettingsTab: View {
    @ObservedObject var permissions: PermissionManager

    var body: some View {
        Form {
            permissionRow(
                title: "Accessibility",
                detail: "Required to click, scroll, type, and press keyboard shortcuts via CGEvent.",
                granted: permissions.snapshot.accessibility,
                onRequest: { permissions.requestAccessibility() },
                onOpenSettings: { permissions.openSystemSettings(pane: .accessibility) }
            )

            permissionRow(
                title: "Screen Recording",
                detail: "Required to capture screenshots via ScreenCaptureKit for the decision model.",
                granted: permissions.snapshot.screenRecording,
                onRequest: { permissions.requestScreenRecording() },
                onOpenSettings: { permissions.openSystemSettings(pane: .screenRecording) }
            )

            permissionRow(
                title: "Microphone",
                detail: "Required to hear your voice commands.",
                granted: permissions.snapshot.microphone,
                onRequest: { Task { await permissions.requestMicrophone() } },
                onOpenSettings: { permissions.openSystemSettings(pane: .microphone) }
            )

            permissionRow(
                title: "Speech Recognition",
                detail: "Required for native macOS on-device speech-to-text.",
                granted: permissions.snapshot.speechRecognition,
                onRequest: { Task { await permissions.requestSpeechRecognition() } },
                onOpenSettings: { permissions.openSystemSettings(pane: .speechRecognition) }
            )

            HStack {
                Button("Request All Missing") {
                    Task { await permissions.requestAllMissing() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(permissions.snapshot.allGranted)

                Spacer()

                Button("Refresh Status") {
                    permissions.refresh()
                }
            }
            .padding(.top, 6)
        }
        .formStyle(.grouped)
        .onAppear {
            permissions.refresh()
        }
    }

    private func permissionRow(
        title: String,
        detail: String,
        granted: Bool,
        onRequest: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? .green : .orange)
                .font(.title3)

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }

            Spacer()

            if !granted {
                Button("Grant") { onRequest() }
                    .controlSize(.small)
                Button("Settings") { onOpenSettings() }
                    .controlSize(.small)
            } else {
                Text("Granted")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            }
        }
        .padding(.vertical, 2)
    }
}
