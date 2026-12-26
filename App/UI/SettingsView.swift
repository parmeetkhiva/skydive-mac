import SkydiveCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var coordinator: SkydiveCoordinator
    @ObservedObject var permissions: PermissionsManager

    var body: some View {
        TabView {
            speedAndGeneralTab
                .tabItem { Label("Speed & Behavior", systemImage: "gauge.with.dots.needle.67percent") }

            providerAndKeysTab
                .tabItem { Label("AI Provider", systemImage: "key.fill") }

            safetyAndInstructionsTab
                .tabItem { Label("Safety & Memory", systemImage: "shield.checkered") }

            permissionsTab
                .tabItem { Label("Permissions", systemImage: "lock.shield") }
        }
        .padding(18)
        .frame(width: 560, height: 430)
    }

    private var speedAndGeneralTab: some View {
        Form {
            Section("Model Speed (How Fast Skydive Thinks)") {
                Picker("Model Speed", selection: $coordinator.settings.modelSpeed) {
                    ForEach(ModelSpeed.allCases) { speed in
                        Text("\(speed.displayName) — \(speed.subtitle)").tag(speed)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section("Action Speed (How Fast Skydive Clicks & Types)") {
                Picker("Action Speed", selection: $coordinator.settings.actionSpeed) {
                    ForEach(ActionSpeed.allCases) { speed in
                        Text("\(speed.displayName) — \(speed.subtitle)").tag(speed)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section("Session Defaults") {
                Picker("Default Mode", selection: $coordinator.settings.defaultMode) {
                    Text("Act (Control mouse & keyboard)").tag(SkydiveMode.act)
                    Text("Guide (On-screen pointers & notes only)").tag(SkydiveMode.guide)
                }

                Toggle("Speak assistant replies aloud", isOn: $coordinator.settings.speakResponses)
            }
        }
        .formStyle(.grouped)
    }

    private var providerAndKeysTab: some View {
        Form {
            Section("Backend") {
                Picker("Provider", selection: $coordinator.settings.provider) {
                    ForEach(BackendProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }

                if coordinator.settings.provider != .demo {
                    SecureField("API Key (stored in macOS Keychain)", text: $coordinator.apiKey)
                    TextField("API Base URL", text: $coordinator.settings.apiBaseURL)
                    TextField("Default Vision Model", text: $coordinator.settings.visionModelDefault)
                    TextField("Fastest Vision Model", text: $coordinator.settings.visionModelFastest)
                }

                if coordinator.settings.provider == .openAI {
                    TextField("Realtime Voice WebSocket URL", text: $coordinator.settings.realtimeWebSocketURL)
                    TextField("Realtime Voice Model", text: $coordinator.settings.realtimeVoiceModel)
                    TextField("Voice Name", text: $coordinator.settings.realtimeVoiceName)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var safetyAndInstructionsTab: some View {
        Form {
            Section("Oversight Guardrails") {
                Toggle(
                    "Pause and ask confirmation before destructive or outbound actions",
                    isOn: $coordinator.settings.requireConfirmationForDestructiveActions
                )

                Stepper(
                    "Usage checkpoint pause every \(coordinator.settings.autoPauseStepThreshold) steps",
                    value: $coordinator.settings.autoPauseStepThreshold,
                    in: 5...100,
                    step: 5
                )

                LabeledContent("Emergency Halt", value: "Press Esc twice within 1 second")
                LabeledContent("Human Priority", value: "Moving mouse or typing yields control immediately")
                LabeledContent("Toggle HUD", value: "⌥ Space from any app")
            }

            Section("Custom Instructions") {
                TextEditor(text: $coordinator.settings.customInstructions)
                    .font(.system(size: 12))
                    .frame(height: 82)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                HStack {
                    Spacer()
                    Button("Reset Agent Memory", role: .destructive) {
                        coordinator.resetMemory()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var permissionsTab: some View {
        Form {
            Section("macOS Privacy Permissions") {
                permissionRow(
                    title: "Screen Recording",
                    detail: "Allows Skydive to see your desktop in real time via ScreenCaptureKit.",
                    granted: permissions.hasScreenRecording,
                    action: permissions.requestScreenRecording
                )

                permissionRow(
                    title: "Accessibility",
                    detail: "Allows Skydive to click, type, and detect Double-Escape / hardware priority.",
                    granted: permissions.hasAccessibility,
                    action: permissions.requestAccessibility
                )

                permissionRow(
                    title: "Microphone",
                    detail: "Enables real-time voice commands and live mid-task steering.",
                    granted: permissions.hasMicrophone,
                    action: permissions.requestMicrophone
                )

                permissionRow(
                    title: "Speech Recognition (Optional Local Fallback)",
                    detail: "Used when speaking in Demo or Custom OpenAI-Compatible mode.",
                    granted: permissions.hasSpeechRecognition,
                    action: permissions.requestSpeechRecognition
                )

                HStack {
                    Spacer()
                    Button("Refresh Status") {
                        permissions.refresh()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { permissions.refresh() }
    }

    private func permissionRow(title: String, detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
                .font(.system(size: 16))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button("Grant…", action: action)
                    .controlSize(.small)
            } else {
                Text("Granted").font(.caption).foregroundStyle(.green)
            }
        }
    }
}
