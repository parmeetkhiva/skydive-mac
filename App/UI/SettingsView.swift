import SkydiveCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var coordinator: SkydiveCoordinator
    @ObservedObject var permissions: PermissionsManager

    var body: some View {
        TabView {
            offlineEngineTab
                .tabItem { Label("Offline Engine", systemImage: "desktopcomputer") }

            speedAndGeneralTab
                .tabItem { Label("Speed & Voice", systemImage: "gauge.with.dots.needle.67percent") }

            safetyAndInstructionsTab
                .tabItem { Label("Safety & Memory", systemImage: "shield.checkered") }

            permissionsTab
                .tabItem { Label("Permissions", systemImage: "lock.shield") }
        }
        .padding(18)
        .frame(width: 580, height: 450)
    }

    private var offlineEngineTab: some View {
        Form {
            Section("100% Offline Mac Control (No ChatGPT / Cloud Required)") {
                Picker("Control Engine", selection: $coordinator.settings.provider) {
                    ForEach(BackendProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .pickerStyle(.radioGroup)

                if coordinator.settings.provider == .offlineNative {
                    Text("Uses native macOS Accessibility UI tree, on-device Apple Vision OCR, AppleScript, and CGEvent to click any visible element, manage apps/windows, adjust volume/dark mode/media, type, and run local commands with zero internet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    TextField("Local Server Base URL", text: $coordinator.settings.localServerBaseURL)
                    TextField("Default Local Vision Model", text: $coordinator.settings.localVisionModelDefault)
                    TextField("Fastest Local Vision Model", text: $coordinator.settings.localVisionModelFastest)
                    SecureField("Optional Local Server Token (leave blank for Ollama)", text: $coordinator.apiKey)
                    Text("Tip: Install Ollama locally and run `ollama pull qwen2.5vl:7b` for 100% offline visual AI reasoning. If Ollama is stopped, Skydive automatically falls back to the built-in offline Mac engine.")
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
                    Text("Act (Control mouse, keyboard & system)").tag(SkydiveMode.act)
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
            Section("macOS Privacy Permissions (All Processing Stays On-Device)") {
                permissionRow(
                    title: "Screen Recording",
                    detail: "Allows on-device Vision OCR & local screen capture to find buttons on screen.",
                    granted: permissions.hasScreenRecording,
                    action: permissions.requestScreenRecording
                )

                permissionRow(
                    title: "Accessibility",
                    detail: "Allows Skydive to read UI buttons, snap windows, click/type, and detect Esc ×2.",
                    granted: permissions.hasAccessibility,
                    action: permissions.requestAccessibility
                )

                permissionRow(
                    title: "Microphone",
                    detail: "Enables offline voice control via your Mac's microphone.",
                    granted: permissions.hasMicrophone,
                    action: permissions.requestMicrophone
                )

                permissionRow(
                    title: "Speech Recognition",
                    detail: "Powers 100% on-device macOS voice transcription (no cloud required).",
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
