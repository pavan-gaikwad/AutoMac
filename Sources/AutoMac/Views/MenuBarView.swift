import AutoMacCore
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var controller: AppController
    let onReviewSetup: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("AutoMac")
                        .font(.headline)
                    Text("\(controller.settings.selectedProvider.displayName) · \(controller.settings.activeModelName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(controller.orchestrator.phase.statusLabel)
                    .font(.caption2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.primary.opacity(0.08), in: Capsule())
            }

            Divider()

            HStack(spacing: 8) {
                Button {
                    controller.toggleAlwaysListening()
                } label: {
                    Label(
                        controller.alwaysListeningActive ? "Always Listening: On" : "Start Always Listening",
                        systemImage: controller.alwaysListeningActive ? "waveform.circle.fill" : "mic.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.alwaysListeningActive ? .cyan : .accentColor)

                Button {
                    controller.toggleHUD()
                } label: {
                    Label(controller.hudVisible ? "Hide HUD" : "Show HUD", systemImage: "macwindow")
                }
                .buttonStyle(.bordered)
            }

            Picker("Model", selection: Binding(
                get: { controller.settings.activeModelName },
                set: { controller.settings.setModelName($0) }
            )) {
                ForEach(controller.settings.availableDecisionModels, id: \.self) { model in
                    Text(model).tag(model)
                }
            }
            .labelsHidden()
            .controlSize(.small)

            Text("Hotkey: \(controller.settings.hotkeyPreset.displayName) (\(controller.settings.voiceMode.displayName))")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if !controller.permissions.snapshot.allGranted {
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(.orange)
                    Text("Missing permissions: \(controller.permissions.snapshot.missingPermissions.joined(separator: ", "))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if !controller.orchestrator.conversationHistory.isEmpty {
                Button {
                    controller.clearConversation()
                } label: {
                    Label(
                        "New Conversation (\(controller.orchestrator.conversationHistory.count) turns remembered)",
                        systemImage: "bubble.left.and.bubble.right"
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if !controller.orchestrator.recentGoals.isEmpty {
                Divider()
                Text("Recent Commands")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(controller.orchestrator.recentGoals.prefix(5), id: \.self) { goal in
                    Button {
                        controller.submitCommand(goal)
                    } label: {
                        HStack {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(goal)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                }
            }

            Divider()

            Button("Review setup…", action: onReviewSetup)
                .disabled(controller.orchestrator.phase.isActive)
            HStack {
                Button {
                    onOpenSettings()
                } label: {
                    Label("Settings...", systemImage: "gear")
                }
                .buttonStyle(.plain)

                Spacer()

                if controller.orchestrator.phase.isActive {
                    Button("Stop Agent") {
                        controller.cancelEverything()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.red)
                }

                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .padding(14)
        .frame(width: 310)
        .onAppear {
            controller.permissions.refresh()
        }
    }
}
