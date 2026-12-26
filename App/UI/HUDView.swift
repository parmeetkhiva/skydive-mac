import SkydiveCore
import SwiftUI

struct HUDView: View {
    @ObservedObject var coordinator: SkydiveCoordinator
    @State private var inputText = ""
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 8) {
            if coordinator.isDrawerExpanded {
                transcriptDrawer
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if let notice = coordinator.session.usageNoticeMessage {
                usageNoticeBanner(notice)
            }

            if case .awaitingConfirmation(let pending) = coordinator.session.phase {
                confirmationBanner(pending)
            }

            mainCapsuleBar
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .preferredColorScheme(.dark)
    }

    private var mainCapsuleBar: some View {
        HStack(spacing: 10) {
            // Live voice waveform / microphone mute toggle
            Button {
                coordinator.toggleMicrophone()
            } label: {
                WaveformButtonView(
                    level: coordinator.audioService.inputLevel,
                    isMuted: coordinator.session.isMicrophoneMuted || !coordinator.session.phase.isActiveSession,
                    isListening: coordinator.session.phase == .listening
                )
            }
            .buttonStyle(.plain)
            .help(coordinator.session.isMicrophoneMuted ? "Unmute voice (click to talk)" : "Mute microphone")

            // Unified voice + text input field
            VStack(alignment: .leading, spacing: 2) {
                TextField(
                    coordinator.audioService.livePartialTranscript.isEmpty
                        ? "Speak or type what you want done…"
                        : coordinator.audioService.livePartialTranscript,
                    text: $inputText
                )
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
                .onSubmit(sendTypedInput)

                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 6, height: 6)
                    Text(coordinator.lastErrorMessage ?? coordinator.session.phase.statusLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(coordinator.lastErrorMessage == nil ? Color.white.opacity(0.68) : Color.orange)
                        .lineLimit(1)
                }
            }

            // Act vs Guide toggle pill
            Picker("", selection: Binding(
                get: { coordinator.session.mode },
                set: { coordinator.setMode($0) }
            )) {
                Text("Act").tag(SkydiveMode.act)
                Text("Guide").tag(SkydiveMode.guide)
            }
            .pickerStyle(.segmented)
            .frame(width: 108)
            .help("Act executes actions; Guide draws visual pointers & notes on screen")

            if !coordinator.session.annotations.isEmpty {
                Button {
                    coordinator.clearAnnotations()
                } label: {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.cyan)
                        .padding(6)
                        .background(Color.cyan.opacity(0.16), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Clear on-screen marks")
            }

            if coordinator.session.phase.isActing || coordinator.session.phase == .thinking {
                Button {
                    coordinator.emergencyHalt(reason: "Stopped")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .bold))
                        Text("Stop")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.88), in: Capsule())
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help("Stop immediately (or press Esc twice)")
            } else if !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(action: sendTypedInput) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Color.cyan)
                }
                .buttonStyle(.plain)
            }

            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    coordinator.isDrawerExpanded.toggle()
                }
            } label: {
                Image(systemName: coordinator.isDrawerExpanded ? "chevron.down" : "text.bubble")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .help("Toggle live activity & transcript")

            Button {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .help("Skydive Settings (⌘,)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(
                    Capsule()
                        .fill(Color.black.opacity(0.56))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [statusColor.opacity(0.75), Color.white.opacity(0.18)],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            lineWidth: 1.2
                        )
                )
        )
        .shadow(color: .black.opacity(0.42), radius: 18, y: 8)
    }

    private func confirmationBanner(_ pending: PendingConfirmation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 16))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Review High-Impact Action")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                    Text(pending.reason)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(2)
                }
                Spacer()
            }

            HStack {
                Text(pending.action.summary)
                    .font(.system(size: 11, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.white.opacity(0.9))

                Spacer()

                Button("Cancel") {
                    coordinator.rejectPendingAction()
                }
                .buttonStyle(.bordered)

                Button("Approve & Continue") {
                    coordinator.approvePendingAction()
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.72)))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.orange.opacity(0.65), lineWidth: 1.2))
        )
    }

    private func usageNoticeBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "pause.circle.fill")
                .foregroundStyle(.cyan)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.9))
            Spacer()
            Button("Resume") {
                coordinator.resumeAfterUsagePause()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.black.opacity(0.78))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.cyan.opacity(0.5), lineWidth: 1))
        )
    }

    private var transcriptDrawer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Live Session")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
                Spacer()
                Text("Esc ×2 to halt • Move mouse to take over")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.48))
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if coordinator.session.messages.isEmpty {
                        Text("Try speaking or typing: \"guide me\", \"pin a yellow note\", \"open Notes\", or \"delete file\".")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.5))
                            .padding(.vertical, 8)
                    } else {
                        ForEach(coordinator.session.messages.suffix(20)) { msg in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: icon(for: msg.role))
                                    .font(.system(size: 11))
                                    .foregroundStyle(color(for: msg.role))
                                    .frame(width: 14)
                                Text(msg.text)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
            .frame(height: 155)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.68)))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        )
    }

    private var statusColor: Color {
        switch coordinator.session.phase {
        case .idle: return .gray
        case .listening: return .cyan
        case .thinking: return .purple
        case .acting: return .green
        case .guiding: return .blue
        case .awaitingConfirmation: return .orange
        case .pausedByUser: return .yellow
        case .halted: return .red
        }
    }

    private func sendTypedInput() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        inputText = ""
        coordinator.submitUtterance(text, viaVoice: false)
    }

    private func icon(for role: SessionMessage.Role) -> String {
        switch role {
        case .userVoice: return "waveform"
        case .userText: return "keyboard"
        case .assistant: return "sparkles"
        case .action: return "cursorarrow.click.2"
        case .system: return "shield"
        }
    }

    private func color(for role: SessionMessage.Role) -> Color {
        switch role {
        case .userVoice, .userText: return .cyan
        case .assistant: return .white
        case .action: return .green
        case .system: return .orange
        }
    }
}

private struct WaveformButtonView: View {
    let level: Double
    let isMuted: Bool
    let isListening: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(isMuted ? Color.white.opacity(0.12) : Color.cyan.opacity(0.22))
                .frame(width: 38, height: 38)
                .overlay(
                    Circle()
                        .strokeBorder(isMuted ? Color.white.opacity(0.2) : Color.cyan.opacity(0.85), lineWidth: 1.2)
                )

            if isMuted {
                Image(systemName: "mic.slash.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
            } else {
                HStack(spacing: 2.5) {
                    ForEach(0..<4, id: \.self) { idx in
                        let weight = [0.6, 1.0, 0.85, 0.55][idx]
                        let height = max(5, min(18, (isListening ? 8 : 5) + level * 14 * weight))
                        Capsule()
                            .fill(Color.cyan)
                            .frame(width: 2.8, height: height)
                    }
                }
                .animation(.easeOut(duration: 0.08), value: level)
            }
        }
    }
}
