import AppKit
import SkydiveCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var coordinator: SkydiveCoordinator
    @ObservedObject var permissions: PermissionsManager
    @State private var showAPIKey = false

    private let geminiPresets = [
        "gemini-3.8-flash",
        "gemini-3.5-flash-lite",
        "gemini-flash-latest",
        "gemini-helium",
        "gemini-4-neon"
    ]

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
        .frame(width: 620, height: 500)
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
                    HStack(spacing: 8) {
                        if showAPIKey {
                            TextField("Paste Google Gemini API Key (AIza…)", text: $coordinator.apiKey)
                                .textFieldStyle(.roundedBorder)
                        } else {
                            SecureField("Paste Google Gemini API Key (AIza…)", text: $coordinator.apiKey)
                                .textFieldStyle(.roundedBorder)
                        }

                        Button(showAPIKey ? "Hide" : "Show") {
                            showAPIKey.toggle()
                        }
                        .controlSize(.small)

                        if !coordinator.apiKey.isEmpty {
                            Button("Clear") {
                                coordinator.apiKey = ""
                                coordinator.geminiTestStatus = nil
                            }
                            .controlSize(.small)
                        }
                    }

                    Text("Stored locally in app preferences — NO macOS Keychain prompt.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        TextField("Default Gemini Model", text: $coordinator.settings.geminiModelDefault)
                        Menu("Presets") {
                            ForEach(geminiPresets, id: \.self) { model in
                                Button(model) {
                                    coordinator.settings.geminiModelDefault = model
                                }
                            }
                        }
                        .frame(width: 90)
                    }

                    TextField("Fastest Gemini Model", text: $coordinator.settings.geminiModelFastest)

                    Stepper(
                        "Max autonomous steps per task: \(coordinator.settings.maxAutonomousStepsPerTask)",
                        value: $coordinator.settings.maxAutonomousStepsPerTask,
                        in: 5...40,
                        step: 1
                    )

                    HStack(spacing: 10) {
                        Button("Test Gemini API") {
                            coordinator.testGeminiAPIKey()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("Get Gemini API Key ↗") {
                            if let url = URL(string: "https://aistudio.google.com/apikey") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }

                    if let status = coordinator.geminiTestStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(status.hasPrefix("✓") ? .green : .orange)
                            .textSelection(.enabled)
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
                    Text("100% offline multi-step vision loop via Ollama (`ollama pull qwen2.5vl:7b`) or LM Studio.")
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
                    detail: "Allows Skydive to see your desktop (ScreenCaptureKit + screencapture fallback).",
                    granted: permissions.hasScreenRecording,
                    action: permissions.requestScreenRecording
                )

                permissionRow(
                    title: "Accessibility",
                    detail: "Allows Skydive to control mouse cursor, keyboard, UI buttons, and detect Esc ×2.",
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

                HStack(spacing: 10) {
                    Button("Test Screen Capture Now") {
                        coordinator.testScreenCaptureNow()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("Reset Stale Permissions") {
                        coordinator.resetStalePermissions()
                    }
                    .controlSize(.small)
                    .help("Fixes macOS ignoring Screen Recording / Accessibility after replacing an older version of Skydive")

                    Spacer()

                    Button("Refresh") {
                        permissions.refresh()
                    }
                    .controlSize(.small)
                }

                if let status = coordinator.screenTestStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(status.hasPrefix("✓") ? .green : .orange)
                        .textSelection(.enabled)
                }

                Text("Tip: After replacing Skydive with a newer .dmg, click \"Reset Stale Permissions\", toggle Skydive ON in Screen Recording & Accessibility, then quit & reopen Skydive once.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
