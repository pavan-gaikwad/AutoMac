import AutoMacCore
import SwiftUI
import AVFoundation
import Speech

struct SetupView: View {
    @ObservedObject var model: Onboarding
    @ObservedObject var permissions: PermissionManager
    let shortcut: String
    let activate: () -> Void
    let dismiss: () -> Void
    @State private var details = false
    @State private var advanced = false
    @State private var requesting: PrivacyPane?
    @State private var attempted: Set<PrivacyPane> = []
    @State private var trying = false
    @State private var success: Bool?
    @FocusState private var keyFocused: Bool
    private let labels = ["OpenRouter", "Models", "Permissions"]

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 74, height: 74).accessibilityHidden(true)
                Text("AutoMac").font(.title2.bold()).padding(.leading, 8).padding(.bottom, 24)
                ForEach(labels.indices, id: \.self) { index in
                    let current = model.step.rawValue
                    Label(labels[index], systemImage: index < current ? "checkmark.circle.fill" : "\(index + 1).circle")
                        .font(.headline).foregroundStyle(index == current ? .primary : .secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        .background(.primary.opacity(index == current ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityLabel("\(labels[index]), \(index < current ? "complete" : index == current ? "current step" : "upcoming")")
                }
                Spacer()
                if model.step != .exercise {
                    Text("Step \(model.step.rawValue + 1) of 3").font(.headline)
                    Text(model.review ? "Cancel to discard model and voice changes." : "Quit and resume next time you open AutoMac.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(20).frame(width: 200).background(.regularMaterial)
            Divider()
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        switch model.step {
                        case .key: keyPage
                        case .models: modelPage
                        case .permissions: permissionPage.disabled(model.busy)
                        case .exercise: exercise
                        }
                        if let message = model.error {
                            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(30)
                }.id(model.step)
                Divider()
                HStack(spacing: 12) {
                    if model.step != .exercise {
                        Button(model.review ? "Cancel" : "Quit setup", action: dismiss).buttonStyle(.link)
                    }
                    Spacer()
                    if model.step == .permissions || model.step == .models {
                        Button("Back") { model.back() }
                    }
                    Group {
                        switch model.step {
                        case .key:
                            Button(model.busy ? "Verifying…" : "Verify and continue") { model.connect() }
                                .disabled(model.busy || !model.hasInput)
                        case .models:
                            Button("Continue") { model.continueToPermissions() }
                                .disabled(model.busy || !model.validModels)
                        case .permissions:
                            Button(model.busy ? "Checking…" : "Finish setup") {
                                model.confirm(permissions: {
                                    permissions.refresh()
                                    return permissions.snapshot
                                }, activate: activate)
                            }.disabled(!model.canFinish(permissions.snapshot))
                        case .exercise: Button("Done", action: dismiss)
                        }
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }.controlSize(.large).padding(20)
            }.background(Color(nsColor: .controlBackgroundColor))
        }
        .disabled(requesting != nil)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
            if model.step == .key { keyFocused = true }
        }
        .onChange(of: model.error) { _, value in if let value { announce(value) } }
        .onChange(of: model.step) { _, step in
            permissions.refresh()
            announce(step == .exercise ? "Setup complete" : labels[step.rawValue])
        }
        .onChange(of: permissions.snapshot) { _, snapshot in
            if model.step == .permissions { announce("\(4 - snapshot.missingPermissions.count) of 4 permissions allowed") }
        }
    }

    private func announce(_ value: String) {
        guard let window = NSApp.keyWindow else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: value, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(subtitle).foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var keysLink: some View {
        Link("Manage OpenRouter keys ↗", destination: URL(string: "https://openrouter.ai/settings/keys")!)
    }

    private var keyPage: some View {
        Group {
            heading("Connect OpenRouter", "You pay OpenRouter for AI requests. Commands, app context and screenshots may be sent through OpenRouter to your model providers.")
            VStack(alignment: .leading, spacing: 6) {
                Text("Start with a $5 monthly limit").font(.headline)
                Text("Create a key named AutoMac and set its monthly limit in OpenRouter. This is a suggested cap. It doesn’t add credits or start a subscription.")
                if model.draft.recommended {
                    DisclosureGroup("About $0.16 for 100 example tasks", isExpanded: $details) {
                        Text("Each example uses 5,000 input tokens on Gemini Decision 1 ($0.10 per million) and 2,000 input plus 200 output tokens on Gemini 3.5 Flash Lite ($0.30 and $2.50 per million). Rates checked Dec 16, 2026. Screenshots, retries and cloud speech can add costs. Fees and taxes excluded.")
                            .font(.callout).foregroundStyle(.secondary).padding(.top, 4)
                    }
                }
                Text("Local actions with no cloud requests incur no model charges.").font(.callout).foregroundStyle(.secondary)
            }.padding(.leading, 14).overlay(alignment: .leading) { Rectangle().fill(.tint).frame(width: 3) }
            HStack(spacing: 18) {
                keysLink
                Link("Add credits ↗", destination: URL(string: "https://openrouter.ai/settings/credits")!)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("OpenRouter API key").font(.headline)
                if let source = model.keySource {
                    Text("Using the key from \(source). Leave blank to verify it or enter a replacement.")
                }
                SecureField(model.keySource == nil ? "Paste your API key" : "Optional replacement key", text: $model.candidate)
                    .textFieldStyle(.roundedBorder).controlSize(.large).focused($keyFocused)
                    .accessibilityLabel("OpenRouter API key")
                Text("A new key is saved to macOS Keychain immediately after verification. Verification doesn’t run a model.")
                    .font(.callout).foregroundStyle(.secondary)
            }.onAppear { keyFocused = true }
        }
    }

    private func row<C: View>(_ title: String, _ subtitle: String, @ViewBuilder controls: () -> C) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                if !subtitle.isEmpty { Text(subtitle).foregroundStyle(.secondary).font(.callout) }
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            controls()
        }
    }

    private func modelPicker(_ name: String, _ selected: Binding<String>, _ values: [String]) -> some View {
        Picker(name, selection: selected) {
            ForEach(values, id: \.self) { id in Text(model.name(id)).tag(id) }
        }.labelsHidden().frame(maxWidth: 214)
    }

    private func overridePicker(_ name: String, _ selected: Binding<String?>) -> some View {
        row(name, "") {
            Picker(name, selection: selected) {
                Text("Use \(model.name(model.draft.chat))").tag(String?.none)
                ForEach(model.chatIDs, id: \.self) { id in Text(model.name(id)).tag(Optional(id)) }
            }.labelsHidden().frame(maxWidth: 245)
        }
    }

    private var modelPage: some View {
        Group {
            heading("Choose your models", "Start with the recommended pair or choose a model for each job. You can change these later in Settings.")
            if let info = model.allowance {
                Label("Connected to OpenRouter · " + info.summary, systemImage: "checkmark.circle.fill")
                if let remaining = info.limit_remaining, remaining <= 0 {
                    Text("Limit reached. Paid calls may fail.").foregroundStyle(.orange)
                }
                HStack {
                    keysLink
                    Button("Recheck key") { model.back(); model.connect() }.disabled(model.busy)
                }
            }
            if model.busy {
                ProgressView("Checking available models…").controlSize(.small)
            } else {
                if model.error == nil {
                    Divider()
                    row("Actions", "Chooses the next action and checks its result.") {
                        modelPicker("Actions", $model.draft.actions, model.actionIDs)
                    }
                    Divider()
                    row("Planning and answers", "Plans steps, drafts text and answers questions.") {
                        modelPicker("Planning and answers", $model.draft.chat, model.chatIDs)
                    }
                    Divider()
                    DisclosureGroup("Advanced model settings", isExpanded: $advanced) {
                        VStack(spacing: 10) {
                            overridePicker("Planning", $model.draft.planner)
                            overridePicker("Answers", $model.draft.answer)
                            overridePicker("Text extraction", $model.draft.extractor)
                        }.padding(.top, 8)
                    }
                    Text(model.draft.recommended ? "Recommended pair · About $0.16 for 100 example tasks." : "Custom models · Pricing may differ from the example.")
                        .foregroundStyle(.secondary)
                    Button("Restore recommended") { model.draft.restoreModels() }.buttonStyle(.link)
                    if !model.validModels { Text("A selection is unavailable or incompatible. Check advanced settings or restore the recommended pair.") }
                }
                if !model.validModels { Button("Retry model list") { model.retryModels() } }
            }
        }
    }

    private func access(_ pane: PrivacyPane, _ title: String, _ purpose: String, _ granted: Bool) -> some View {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let speech = SFSpeechRecognizer.authorizationStatus()
        let restricted = (pane == .microphone && mic == .restricted) || (pane == .speechRecognition && speech == .restricted)
        let denied = attempted.contains(pane) || (pane == .microphone && mic == .denied) || (pane == .speechRecognition && speech == .denied)
        return row(title, restricted ? "Restricted. Contact your Mac administrator." : purpose) {
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if requesting == pane {
                ProgressView().controlSize(.small)
            } else if !restricted {
                Button(denied ? "Open Settings" : "Allow") {
                    if denied {
                        permissions.openSystemSettings(pane: pane)
                        return
                    }
                    requesting = pane
                    Task { @MainActor in
                        switch pane {
                        case .accessibility: permissions.requestAccessibility()
                        case .screenRecording: permissions.requestScreenRecording()
                        case .microphone: await permissions.requestMicrophone()
                        case .speechRecognition: await permissions.requestSpeechRecognition()
                        }
                        attempted.insert(pane)
                        permissions.refresh()
                        requesting = nil
                    }
                }.accessibilityLabel("\(denied ? "Open Settings for" : "Allow") \(title)")
            }
        }
    }

    private var permissionPage: some View {
        let state = permissions.snapshot
        return VStack(alignment: .leading, spacing: 10) {
            heading("Set up access and voice", "Allow all four permissions and choose how AutoMac listens and replies.")
            access(.accessibility, "Accessibility", "Click buttons, type and use shortcuts for you.", state.accessibility)
            access(.screenRecording, "Screen Recording", "See your screen for visual tasks. Screenshots may go to your AI providers.", state.screenRecording)
            access(.microphone, "Microphone", "Hear commands in your chosen mode.", state.microphone)
            access(.speechRecognition, "Speech Recognition", "Turn speech into text. Apple may process audio if local recognition is unavailable.", state.speechRecognition)
            HStack {
                Text("\(4 - state.missingPermissions.count) of 4 allowed").font(.callout)
                Button("Check again") { permissions.refresh() }.buttonStyle(.link)
            }
            if !state.allGranted && !attempted.isEmpty && !model.review {
                Text("If access still appears off after you enable it, quit and reopen AutoMac. Your choices are saved.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            row("Listen", listeningHelp) {
                Picker("Listen", selection: $model.draft.listen) {
                    Text("Choose a mode").tag(VoiceActivationMode?.none)
                    Text("Hold shortcut").tag(Optional(VoiceActivationMode.pushToTalk))
                    Text("Press to toggle").tag(Optional(VoiceActivationMode.toggle))
                    Text("Always listen").tag(Optional(VoiceActivationMode.alwaysListening))
                }.labelsHidden().frame(width: 165)
            }
            row("Speak replies", replyHelp) {
                Picker("Speak replies", selection: $model.draft.replies) {
                    Text("Choose output").tag(SetupDraft.Replies?.none)
                    Text("Mac voice").tag(Optional(SetupDraft.Replies.mac))
                    Text("OpenRouter voice").tag(Optional(SetupDraft.Replies.cloud))
                    Text("Silent").tag(Optional(SetupDraft.Replies.silent))
                }.labelsHidden().frame(width: 165)
            }
        }
    }

    private var listeningHelp: String {
        switch model.draft.listen {
        case nil: "We recommend holding \(shortcut) while speaking."
        case .pushToTalk: "Hold \(shortcut) while speaking. Release to run."
        case .toggle: "Press \(shortcut) to start and again to run."
        case .alwaysListening: "Listens to nearby speech after setup. Pause from the menu bar."
        }
    }

    private var replyHelp: String {
        switch model.draft.replies {
        case nil: "We recommend your Mac’s built-in voice."
        case .mac: "Read replies aloud on this Mac."
        case .cloud: "Sends reply text to OpenRouter. Extra charges may apply."
        case .silent: "Read responses on screen without speech."
        }
    }

    private var exercise: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform.circle").font(.system(size: 46))
            Text("Try your first command").font(.largeTitle.bold())
            Text("Find AutoMac in the menu bar. \(listeningHelp)")
            Text("“Open Calculator”").font(.title)
            Button("Run “Open Calculator”") {
                trying = true
                Task {
                    success = await Onboarding.tryCalculator()
                    trying = false
                }
            }.controlSize(.large).disabled(trying)
            if let success {
                Text(success ? "Calculator opened locally." : "Couldn’t confirm Calculator opened. Retry or use the menu bar.")
            } else {
                Text("This button runs a local command without an AI request.").foregroundStyle(.secondary)
            }
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 52)
    }
}
