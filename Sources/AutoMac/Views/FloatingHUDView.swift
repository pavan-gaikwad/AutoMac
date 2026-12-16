import AutoMacCore
import SwiftUI

struct FloatingHUDView: View {
    @ObservedObject var controller: AppController
    let onOpenSettings: () -> Void

    @State private var showStepHistory = true
    @State private var showTiming = false
    @State private var showScreenPreview = false

    private let hudControlSize: CGFloat = 26

    var body: some View {
        Group {
            if controller.hudExpanded || isConfirmationPending {
                expandedHUD
            } else {
                VStack(alignment: .trailing, spacing: 8) {
                    compactAmbientPill
                    if let card = controller.activeResponseCard {
                        ambientResponsePopup(card)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.28, dampingFraction: 0.85), value: controller.activeResponseCard?.id)
            }
        }
    }

    /// Readable pop-up card that slides out directly below the Always-Listening bar
    /// whenever the user asks a question, always displaying the full text without truncation.
    private func ambientResponsePopup(_ card: AgentResponseCard) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.cyan)
                .padding(.top, 2)

            ViewThatFits(in: .vertical) {
                responseCardText(card.text)
                ScrollView(.vertical, showsIndicators: true) {
                    responseCardText(card.text)
                }
                .frame(maxHeight: 440)
            }
            .frame(maxWidth: .infinity, maxHeight: 440, alignment: .leading)

            VStack(spacing: 6) {
                Button {
                    controller.dismissResponseCard()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(.primary.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")

                Button {
                    controller.replayResponseCard()
                } label: {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.cyan)
                        .frame(width: 22, height: 22)
                        .background(Color.cyan.opacity(0.14), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Speak response again")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: 396)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.cyan.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
    }

    private func responseCardText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    private func expandedResponseBanner(_ card: AgentResponseCard) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.cyan)
                .padding(.top, 2)

            ViewThatFits(in: .vertical) {
                responseCardText(card.text)
                ScrollView(.vertical, showsIndicators: true) {
                    responseCardText(card.text)
                }
                .frame(maxHeight: 280)
            }
            .frame(maxWidth: .infinity, maxHeight: 280, alignment: .leading)

            HStack(spacing: 6) {
                Button {
                    controller.replayResponseCard()
                } label: {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.cyan)
                        .frame(width: 22, height: 22)
                        .background(Color.cyan.opacity(0.14), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Speak response again")

                Button {
                    controller.dismissResponseCard()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(.primary.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.cyan.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.cyan.opacity(0.32), lineWidth: 1)
        )
    }

    // MARK: - Shared Header Controls (Consistent Across Contracted & Expanded HUD)

    private var hudConversationBadge: some View {
        Button {
            controller.clearConversation()
        } label: {
            HStack(spacing: 2.5) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                Text("\(controller.orchestrator.conversationHistory.count)")
                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
            }
            .foregroundStyle(.cyan)
            .padding(.horizontal, 7)
            .frame(height: hudControlSize)
            .background(Color.cyan.opacity(0.14), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Conversation memory active (\(controller.orchestrator.conversationHistory.count) turns) — click to start a new conversation")
    }

    private var hudAlwaysListeningButton: some View {
        Button {
            controller.toggleAlwaysListening()
        } label: {
            Image(systemName: controller.alwaysListeningActive ? "waveform" : "mic.slash")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(controller.alwaysListeningActive ? .cyan : .secondary)
                .frame(width: hudControlSize, height: hudControlSize)
                .background(
                    (controller.alwaysListeningActive ? Color.cyan : Color.primary).opacity(0.14),
                    in: Circle()
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(controller.alwaysListeningActive ? "Pause Always Listening (\(controller.settings.hotkeyPreset.displayName))" : "Resume Always Listening")
    }

    private var hudStopButton: some View {
        Button {
            controller.cancelEverything()
        } label: {
            Image(systemName: "stop.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.red)
                .frame(width: hudControlSize, height: hudControlSize)
                .background(Color.red.opacity(0.15), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Stop current action")
    }

    private func hudExpandToggleButton(isExpanded: Bool) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                controller.hudExpanded = !isExpanded
            }
        } label: {
            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: hudControlSize, height: hudControlSize)
                .background(.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isExpanded && isConfirmationPending)
        .opacity(isExpanded && isConfirmationPending ? 0.45 : 1.0)
        .help(isExpanded ? "Collapse to Ambient Pill" : "Expand AutoMac HUD")
    }

    private func hudIconButton(
        systemName: String,
        iconSize: CGFloat = 11,
        foreground: Color = .secondary,
        background: Color = .primary.opacity(0.08),
        disabled: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: hudControlSize, height: hudControlSize)
                .background(background, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1.0)
        .help(help)
    }

    private var isConfirmationPending: Bool {
        if case .awaitingConfirmation = controller.orchestrator.phase { return true }
        return false
    }

    /// Sleek, unobtrusive always-listening ambient pill tucked at top-right.
    private var compactAmbientPill: some View {
        HStack(spacing: 10) {
            ambientOrb

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text(ambientPrimaryText)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if controller.alwaysListeningActive && controller.voice.isListening && controller.voice.liveTranscript.isEmpty {
                        Text("LIVE")
                            .font(.system(size: 8.5, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.cyan.opacity(0.22), in: Capsule())
                            .foregroundStyle(.cyan)
                    }
                }

                if let secondary = ambientSecondaryText, !secondary.isEmpty {
                    Text(secondary)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if !controller.orchestrator.conversationHistory.isEmpty {
                    hudConversationBadge
                }

                hudAlwaysListeningButton

                if controller.orchestrator.phase.isActive && !controller.voice.isListening {
                    hudStopButton
                }

                hudExpandToggleButton(isExpanded: false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(width: 396)
        .background(.ultraThinMaterial, in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(ambientBorderColor, lineWidth: 1.1)
        )
        .shadow(color: .black.opacity(0.24), radius: 14, y: 6)
    }

    @ViewBuilder
    private var ambientOrb: some View {
        ZStack {
            if controller.voice.isListening {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.cyan.opacity(0.55), Color.blue.opacity(0.15)],
                            center: .center,
                            startRadius: 2,
                            endRadius: 18
                        )
                    )
                    .frame(
                        width: 26 + CGFloat(controller.voice.audioLevel) * 12,
                        height: 26 + CGFloat(controller.voice.audioLevel) * 12
                    )
                    .animation(.easeOut(duration: 0.08), value: controller.voice.audioLevel)
                Image(systemName: "mic.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.cyan)
            } else if controller.orchestrator.phase.isActive {
                ProgressView()
                    .controlSize(.small)
            } else if case .completed = controller.orchestrator.phase {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.green)
            } else if case .failed = controller.orchestrator.phase {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.orange)
            } else {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 30, height: 30)
    }

    private var ambientPrimaryText: String {
        if controller.voice.isListening {
            if !controller.voice.liveTranscript.isEmpty {
                return controller.voice.liveTranscript
            }
            return controller.alwaysListeningActive ? "Listening…" : "Speak your command…"
        }
        switch controller.orchestrator.phase {
        case .idle:
            return controller.alwaysListeningActive ? "Listening…" : "AutoMac paused"
        case .listening:
            return "Listening…"
        case .capturingScreen:
            return "Looking at screen…"
        case .deciding:
            return "Deciding next move…"
        case .executing(let action):
            return action.humanReadableSummary
        case .verifying(let action):
            return "Checking \(action.humanReadableSummary)…"
        case .completed(let summary):
            return summary
        case .failed(let message):
            return message
        case .awaitingConfirmation(let action, _):
            return "Confirm: \(action.humanReadableSummary)"
        }
    }

    private var ambientSecondaryText: String? {
        if let err = controller.voiceErrorMessage, !err.isEmpty {
            return err
        }
        if controller.voice.isListening && !controller.voice.liveTranscript.isEmpty {
            return "Listening · pause to run"
        }
        if !controller.alwaysListeningActive && !controller.orchestrator.phase.isActive {
            return "Press \(controller.settings.hotkeyPreset.displayName) or tap mic to listen"
        }
        return nil
    }

    private var ambientBorderColor: Color {
        if controller.voice.isListening {
            return controller.voice.audioLevel > 0.12 ? .cyan.opacity(0.85) : .cyan.opacity(0.45)
        }
        if controller.orchestrator.phase.isActive {
            return .blue.opacity(0.6)
        }
        if case .completed = controller.orchestrator.phase {
            return .green.opacity(0.45)
        }
        if case .failed = controller.orchestrator.phase {
            return .orange.opacity(0.55)
        }
        return .white.opacity(0.18)
    }

    private var expandedHUD: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar
            commandBar

            if let voiceErr = controller.voiceErrorMessage {
                alertBanner(text: voiceErr, tint: .red, showSettingsButton: true)
            }

            if case let .completed(summary) = controller.orchestrator.phase {
                completedBanner(summary: summary)
            } else if let card = controller.activeResponseCard {
                expandedResponseBanner(card)
            }

            if case let .failed(errorMessage) = controller.orchestrator.phase {
                alertBanner(text: errorMessage, tint: .red, showSettingsButton: errorMessage.contains("API key") || errorMessage.contains("permission"))
            }

            if case let .awaitingConfirmation(action, thought) = controller.orchestrator.phase {
                confirmationCard(action: action, thought: thought)
            }

            if let lastDiag = controller.orchestrator.diagnosticLog.last,
               controller.orchestrator.phase.isActive || controller.orchestrator.steps.isEmpty {
                Text(lastDiag)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if showScreenPreview,
               let imgData = controller.orchestrator.lastAnnotatedScreenshot,
               let nsImage = NSImage(data: imgData) {
                screenPreviewCard(image: nsImage, predictedBox: controller.orchestrator.lastPredictedBox)
            }

            if !controller.orchestrator.steps.isEmpty && showStepHistory {
                stepList
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 9)
        .padding(.bottom, 14)
        .frame(width: 540)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1.1)
        )
        .shadow(color: .black.opacity(0.24), radius: 16, y: 6)
    }

    private var borderColor: Color {
        if case .awaitingConfirmation = controller.orchestrator.phase {
            return .orange.opacity(0.75)
        }
        return ambientBorderColor
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            statusBadge

            VStack(alignment: .leading, spacing: 1.5) {
                Text("AutoMac")
                    .font(.system(size: 13, weight: .semibold))
                if case .deciding(let step) = controller.orchestrator.phase,
                   let started = controller.orchestrator.decidingStartedAt {
                    TimelineView(.periodic(from: .now, by: 0.25)) { context in
                        let elapsed = max(0, context.date.timeIntervalSince(started))
                        Text(String(format: "Thinking (Step %d)... %.1fs", step, elapsed))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text(controller.orchestrator.phase.statusLabel)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 5) {
                if !controller.orchestrator.conversationHistory.isEmpty {
                    hudConversationBadge
                }

                Menu {
                    ForEach(controller.settings.availableDecisionModels, id: \.self) { model in
                        Button {
                            controller.settings.setModelName(model)
                        } label: {
                            if model == controller.settings.activeModelName {
                                Label(model, systemImage: "checkmark")
                            } else {
                                Text(model)
                            }
                        }
                    }
                    Divider()
                    Button("Manage Models in Settings...") {
                        onOpenSettings()
                    }
                } label: {
                    Text(shortModelLabel(controller.settings.activeModelName))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 112)
                        .padding(.horizontal, 8)
                        .frame(height: hudControlSize)
                        .background(.primary.opacity(0.08), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Active decision model: \(controller.settings.activeModelName)")

                if !controller.history.isEmpty {
                    Button { showTiming.toggle() } label: {
                        Image(systemName: "stopwatch")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(showTiming ? Color.accentColor : Color.secondary)
                            .frame(width: hudControlSize, height: hudControlSize)
                            .background((showTiming ? Color.accentColor : Color.primary).opacity(showTiming ? 0.14 : 0.08), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Command timings")
                    .popover(isPresented: $showTiming) {
                        TimingDetails(history: controller.history)
                    }
                }

                if controller.orchestrator.lastAnnotatedScreenshot != nil {
                    hudIconButton(
                        systemName: showScreenPreview ? "eye.fill" : "eye",
                        iconSize: 11,
                        foreground: showScreenPreview ? Color.accentColor : Color.secondary,
                        background: (showScreenPreview ? Color.accentColor : Color.primary).opacity(showScreenPreview ? 0.14 : 0.08),
                        help: showScreenPreview ? "Hide annotated screenshot" : "Inspect annotated screenshot & Jev box"
                    ) {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showScreenPreview.toggle()
                        }
                    }
                }

                if !controller.orchestrator.steps.isEmpty {
                    hudIconButton(
                        systemName: "list.bullet",
                        iconSize: 11,
                        foreground: showStepHistory ? Color.accentColor : Color.secondary,
                        background: (showStepHistory ? Color.accentColor : Color.primary).opacity(showStepHistory ? 0.14 : 0.08),
                        help: showStepHistory ? "Hide steps" : "Show steps"
                    ) {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showStepHistory.toggle()
                        }
                    }
                }

                if controller.orchestrator.phase.isActive || controller.voice.isListening {
                    hudStopButton
                }

                hudAlwaysListeningButton

                hudIconButton(
                    systemName: "xmark",
                    iconSize: 10.5,
                    help: "Hide HUD"
                ) {
                    controller.hideHUD()
                }

                hudExpandToggleButton(isExpanded: true)
            }
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch controller.orchestrator.phase {
        case .listening:
            ambientOrb
        case .capturingScreen, .deciding, .executing, .verifying:
            ProgressView()
                .controlSize(.small)
                .frame(width: 30, height: 30)
        case .awaitingConfirmation:
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 16))
                .foregroundStyle(.orange)
                .frame(width: 30, height: 30)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(.green)
                .frame(width: 30, height: 30)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15))
                .foregroundStyle(.orange)
                .frame(width: 30, height: 30)
        case .idle:
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(controller.alwaysListeningActive ? .cyan : .secondary)
                .frame(width: 30, height: 30)
        }
    }

    private var commandBar: some View {
        HStack(spacing: 8) {
            Button {
                controller.toggleVoiceListening()
            } label: {
                Image(systemName: controller.voice.isListening ? "mic.fill" : "mic")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(controller.voice.isListening ? .white : .primary)
                    .frame(width: 32, height: 32)
                    .background(
                        controller.voice.isListening ? Color.red : Color.primary.opacity(0.08),
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .help("Start / stop voice input (\(controller.settings.hotkeyPreset.displayName))")

            if controller.voice.isListening {
                Text(controller.voice.liveTranscript.isEmpty ? "Speak your command..." : controller.voice.liveTranscript)
                    .font(.body)
                    .foregroundStyle(controller.voice.liveTranscript.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            } else {
                TextField("Ask AutoMac anything (or press \(controller.settings.hotkeyPreset.displayName))...", text: $controller.commandInputText)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                    .onSubmit {
                        controller.submitCommand()
                    }

                Button {
                    controller.submitCommand()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .disabled(controller.commandInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func confirmationCard(action: MacAction, thought: String) -> some View {
        let id = controller.orchestrator.runID
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: action.symbolName)
                    .foregroundStyle(.orange)
                Text("Confirm Action")
                    .font(.subheadline.weight(.semibold))
            }

            Text(action.humanReadableSummary)
                .font(.callout.weight(.medium))

            if !thought.isEmpty && thought != action.humanReadableSummary {
                Text(thought)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            HStack {
                Spacer()
                Button("Deny") {
                    controller.orchestrator.denyPendingAction(for: id)
                }
                .buttonStyle(.bordered)

                Button("Approve & Run") {
                    controller.orchestrator.approvePendingAction(for: id)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.orange.opacity(0.45), lineWidth: 1)
        )
    }

    private var stepList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(controller.orchestrator.steps) { step in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: step.action.symbolName)
                            .font(.caption)
                            .foregroundStyle(stepTint(step.status))
                            .frame(width: 18, height: 18)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("#\(step.stepNumber)  \(step.action.humanReadableSummary)")
                                    .font(.caption.weight(.medium))
                                if step.modelName == "shortcut" {
                                    Text("FAST")
                                        .font(.system(size: 8, weight: .bold))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(.blue.opacity(0.18), in: Capsule())
                                        .foregroundStyle(.blue)
                                }
                                if let conf = step.confidence {
                                    Text("\(Int((conf * 100).rounded()))%")
                                        .font(.caption2.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                if let latency = step.decisionLatencyMs {
                                    Text(formatLatency(latency))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                }
                                if let cost = step.costUSD, cost > 0 {
                                    Text(String(format: "$%.5f", cost))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                }
                                if let isVerified = step.verified {
                                    Text(isVerified ? "Verified" : "Unverified")
                                        .font(.system(size: 9, weight: .semibold))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(
                                            (isVerified ? Color.green : Color.orange).opacity(0.18),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(isVerified ? .green : .orange)
                                }
                            }
                            if let note = step.verificationNote {
                                Text(note)
                                    .font(.caption2)
                                    .foregroundStyle(step.verified == false ? .orange : .secondary)
                                    .lineLimit(2)
                            } else if !step.thought.isEmpty {
                                Text(step.thought)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            if let result = step.result, !result.succeeded, result.message != step.verificationNote {
                                Text(result.message)
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                                    .lineLimit(2)
                            }
                        }

                        Spacer()

                        statusIcon(for: step.status)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 8)
                    .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .frame(height: min(200, CGFloat(controller.orchestrator.steps.count) * 56))
    }

    private func stepTint(_ status: StepStatus) -> Color {
        switch status {
        case .succeeded: return .green
        case .failed, .denied: return .red
        case .awaitingConfirmation: return .orange
        case .executing: return .accentColor
        }
    }

    @ViewBuilder
    private func statusIcon(for status: StepStatus) -> some View {
        switch status {
        case .succeeded:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
        case .failed, .denied:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red).font(.caption)
        case .awaitingConfirmation:
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange).font(.caption)
        case .executing:
            ProgressView().controlSize(.mini)
        }
    }

    private func shortModelLabel(_ modelID: String) -> String {
        if let slashIndex = modelID.firstIndex(of: "/") {
            return String(modelID[modelID.index(after: slashIndex)...])
        }
        return modelID
    }

    private func formatLatency(_ ms: Int) -> String {
        if ms >= 1000 {
            return String(format: "%.1fs", Double(ms) / 1000.0)
        }
        return "\(ms)ms"
    }

    private func screenPreviewCard(image: NSImage, predictedBox: CGRect?) -> some View {
        ZStack(alignment: .topLeading) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .overlay {
                    if let box = predictedBox {
                        GeometryReader { geo in
                            let rect = CGRect(
                                x: (box.origin.x / 1000.0) * geo.size.width,
                                y: (box.origin.y / 1000.0) * geo.size.height,
                                width: (box.width / 1000.0) * geo.size.width,
                                height: (box.height / 1000.0) * geo.size.height
                            )
                            Rectangle()
                                .strokeBorder(Color.green, lineWidth: 2)
                                .background(Color.green.opacity(0.14))
                                .frame(width: max(rect.width, 6), height: max(rect.height, 6))
                                .position(x: rect.midX, y: rect.midY)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(.white.opacity(0.16), lineWidth: 1)
                )
        }
        .frame(maxHeight: 170)
    }

    private func completedBanner(summary: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.callout)
            Text(summary)
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(.green.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.green.opacity(0.28), lineWidth: 1)
        )
    }

    private func alertBanner(text: String, tint: Color, showSettingsButton: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(tint)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if showSettingsButton {
                Button("Settings") {
                    onOpenSettings()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(8)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct TimingDetails: View {
    let history: [CommandTiming]
    @State private var selected: UUID?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.4)) { _ in
            let reports = history.map(\.report)
            let index = history.firstIndex { $0.id == selected } ?? 0
            VStack(alignment: .leading, spacing: 10) {
                Text("Command timings").font(.headline)
                if reports.indices.contains(index) {
                    let report = reports[index]
                    Picker("Run", selection: $selected) {
                        Text("Latest").tag(UUID?.none)
                        ForEach(Array(history.enumerated().dropFirst()), id: \.element.id) { offset, trace in
                            Text("\(offset) ago · \(reports[offset].route)").tag(Optional(trace.id))
                        }
                    }
                    Text(report.summary).font(.callout.weight(.medium))
                    Text("Effect and HUD times start at release or submit. Negative means early. — means unknown.")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Text(report.cohort(reports)).font(.caption)
                    ScrollView {
                        Text(report.details).font(.caption.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                    Text("Timeline starts at invocation · Stored in memory only")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }.padding().frame(width: 410, height: 440)
        }
    }
}
