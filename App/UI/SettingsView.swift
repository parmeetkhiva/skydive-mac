import AppKit
import SkydiveCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var coordinator: SkydiveCoordinator
    @ObservedObject var permissions: PermissionsManager

    var body: some View {
        TabView {
            aiEngineTab
                .tabItem { Label("AI & Offline Engine", systemImage: "sparkles") }

            speedAndGeneralTab
                .tabItem { Label("Speed & Voice", systemImage: "gauge.with.dots.needle.67percent") }

            safetyAndInstructionsTab
                .tabItem { Label("Safety & Memory", systemImage: "shield.checkered") }

            permissionsTab
                .tabItem { Label("Permissions", systemImage: "lock.shield") }
        }
        .padding(18)
        .frame(width: 600, height: 470)
    }

    private var aiEngineTab: some View {
        Form {
            Section("Autonomous Computer-Use Engine") {
                Picker("Engine", selection: $coordinator.settings.provider) {
                    ForEach(BackendProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .pickerStyle(.radioGroup)

                switch coordinator.settings.provider {
                case .gemini:
                    SecureField("Google Gemini API Key (saved in macOS Keychain)", text: $coordinator.apiKey)
                    TextField("Default Gemini Model", text: $coordinator.settings.geminiModelDefault)
                    TextField("Fastest Gemini Model", text: $coordinator.settings.geminiModelFastest)
                    Stepper(
                        "Max autonomous steps per task: \(coordinator.settings.maxAutonomousStepsPerTask)",
                        value: $coordinator.settings.maxAutonomousStepsPerTask,
                        in: 5...40,
                        step: 1
                    )
                    HStack {
                        Text("Supports gemini-3.8-flash, gemini-3.5-flash-lite, gemini-helium, gemini-4-neon.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Get Gemini API Key ↗") {
                            if let url = URL(string: "https://aistudio.google.com/apikey") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }

                case .localOllama:
                    TextField("Local Server Base URL", text: $coordinator.settings.localServerBaseURL)
                    TextField("Default Local Vision Model", text: $coordinator.settings.localVisionModelDefault)
                    TextField("Fastest Local Vision Model", text: $coordinator.settings.localVisionModelFastest)
                    Stepper(
                        "Max autonomous steps per task: \(coordinator.settings.maxAutonomousStepsPerTask)",
                        value: $coordinator.settings.maxAutonomousStepsPerTask,
                        in: 5...40,
                        step: 1
                    )
                    Text("100% offline multi-step vision loop via Ollama (`ollama pull qwen2.5vl:7b`) or LM Studio. Falls back to built-in offline Mac commands if Ollama is stopped.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                case .offlineNative:
                    Text("Zero internet & zero setup. Uses macOS Accessibility UI tree, on-device Apple Vision OCR, AppleScript, and CGEvent for instant local app, window, click, typing, volume, and system control.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var speedAndGeneralTab: some View {
        Form {
            Section("Model & Capture Speed") {
                Picker("Model Speed", selection: $coordinator.settings.modelSpeed) {
                    ForEach(ModelSpeed.allCases) { speed in
                        Text("\(speed.displayName) — \(speed.subtitle)").tag(speed)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section("Action Speed (Cursor & Typing)") {
                Picker("Action Speed", selection: $coordinator.settings.actionSpeed) {
                    ForEach(ActionSpeed.allCases) { speed in
                        Text("\(speed.displayName) — \(speed.subtitle)").tag(speed)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section("Voice & Defaults") {
                Picker("Default Mode", selection: $coordinator.settings.defaultMode) {
                    Text("Act (Autonomous mouse, keyboard & apps)").tag(SkydiveMode.act)
                    Text("Guide (Highlight elements on screen only)").tag(SkydiveMode.guide)
                }

                Toggle("Prefer 100% on-device offline speech recognition", isOn: $coordinator.settings.preferOnDeviceSpeech)
                Toggle("Speak assistant replies aloud", isOn: $coordinator.settings.speakResponses)
            }
        }
        .formStyle(.grouped)
    }

    private var safetyAndInstructionsTab: some View {
        Form {
            Section("Oversight Guardrails") {
                Toggle(
                    "Pause and ask confirmation before destructive or high-impact actions",
                    isOn: $coordinator.settings.requireConfirmationForDestructiveActions
                )

                Stepper(
                    "Pause checkpoint every \(coordinator.settings.autoPauseStepThreshold) steps",
                    value: $coordinator.settings.autoPauseStepThreshold,
                    in: 5...100,
                    step: 5
                )

                LabeledContent("Emergency Halt", value: "Press Esc twice within 1 second")
                LabeledContent("Human Priority", value: "Moving mouse or typing yields control immediately")
                LabeledContent("Toggle HUD / Quit", value: "⌥ Space to toggle • ⌘Q or red × button to quit")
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
                    detail: "Allows Skydive to capture fresh screenshots (excluding its HUD) for Gemini / Ollama / Vision OCR.",
                    granted: permissions.hasScreenRecording,
                    action: permissions.requestScreenRecording
                )

                permissionRow(
                    title: "Accessibility",
                    detail: "Allows Skydive to read UI buttons, control mouse & keyboard, snap windows, and detect Esc ×2.",
                    granted: permissions.hasAccessibility,
                    action: permissions.requestAccessibility
                )

                permissionRow(
                    title: "Microphone",
                    detail: "Enables real-time voice commands via your Mac's microphone.",
                    granted: permissions.hasMicrophone,
                    action: permissions.requestMicrophone
                )

                permissionRow(
                    title: "Speech Recognition",
                    detail: "Powers on-device macOS voice transcription.",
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
