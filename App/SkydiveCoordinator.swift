import AppKit
import Combine
import Foundation
import SkydiveCore

@MainActor
final class SkydiveCoordinator: ObservableObject {
    @Published var session = SkydiveSessionState()
    @Published var settings: SkydiveSettings {
        didSet { saveSettings() }
    }
    @Published var apiKey: String {
        didSet { KeychainStore.saveAPIKey(apiKey) }
    }
    @Published var isHUDVisible: Bool = true
    @Published var isDrawerExpanded: Bool = false
    @Published var lastErrorMessage: String? = nil

    let permissions = PermissionsManager()
    let audioService = RealtimeAudioService()

    private let screenCapture = ScreenCaptureService()
    private let inputExecutor = MacOSInputExecutor()
    private let oversightMonitor = GlobalOversightMonitor()
    private let offlinePlanner = OfflineMacCommandPlanner()
    private let localVisionPlanner = LocalVisionAIPlanner()

    private var activeTask: Task<Void, Never>?
    private var isBootstrapped = false
    var onHideHUDRequested: () -> Void = {}

    private static let settingsStorageKey = "com.skydive.mac.settings.v2"

    init() {
        let loadedSettings: SkydiveSettings
        if let data = UserDefaults.standard.data(forKey: Self.settingsStorageKey),
           let decoded = try? JSONDecoder().decode(SkydiveSettings.self, from: data) {
            loadedSettings = decoded
        } else {
            loadedSettings = SkydiveSettings(provider: .offlineNative)
        }
        self.settings = loadedSettings
        self.apiKey = KeychainStore.loadAPIKey()
        self.session = SkydiveSessionState(mode: loadedSettings.defaultMode)
    }

    func bootstrap(onToggleHUD: @escaping () -> Void) {
        guard !isBootstrapped else { return }
        isBootstrapped = true
        onHideHUDRequested = onToggleHUD

        oversightMonitor.isAgentActingProvider = { [weak self] in
            self?.session.phase.isActing ?? false
        }
        oversightMonitor.onDoubleEscapeHalt = { [weak self] in
            self?.emergencyHalt(reason: "Halted (Esc ×2)")
        }
        oversightMonitor.onHumanOverride = { [weak self] reason in
            self?.yieldControlToHuman(reason: reason)
        }
        oversightMonitor.onToggleHUDHotkey = onToggleHUD
        oversightMonitor.start()

        audioService.onFinalTranscript = { [weak self] transcript in
            self?.submitUtterance(transcript, viaVoice: true)
        }
        audioService.onVoiceBargeIn = { [weak self] in
            guard let self else { return }
            if self.session.phase.isActing {
                self.activeTask?.cancel()
                self.session.pendingActionQueue.removeAll()
                self.audioService.stopSpeaking()
            }
        }
        audioService.onError = { [weak self] msg in
            self?.lastErrorMessage = msg
        }
    }

    func shutdown() {
        activeTask?.cancel()
        audioService.stopListening()
        oversightMonitor.stop()
        Task { await screenCapture.stop() }
    }

    func quitApp() {
        shutdown()
        NSApplication.shared.terminate(nil)
    }

    func hideHUD() {
        onHideHUDRequested()
    }

    func toggleMicrophone() {
        lastErrorMessage = nil
        permissions.refresh()

        let willUnmute = session.isMicrophoneMuted || !session.phase.isActiveSession
        session.toggleMicrophone()

        if willUnmute && !session.isMicrophoneMuted {
            if !permissions.hasMicrophone {
                permissions.requestMicrophone()
            }
            if !permissions.hasSpeechRecognition {
                permissions.requestSpeechRecognition()
            }
            audioService.startListening(settings: settings)
            startScreenCaptureIfPermitted()
        } else {
            audioService.stopListening()
        }
    }

    func submitUtterance(_ text: String, viaVoice: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Allow quitting Skydive cleanly by voice or text
        let lower = trimmed.lowercased()
        if lower == "quit skydive" || lower == "close skydive" || lower == "exit skydive" {
            quitApp()
            return
        }

        lastErrorMessage = nil
        activeTask?.cancel()
        audioService.stopSpeaking()

        session.submitUserUtterance(trimmed, viaVoice: viaVoice)
        guard session.phase == .thinking else { return }

        startScreenCaptureIfPermitted()

        let currentHistory = session.messages
        let currentMode = session.mode
        let currentSettings = settings
        let currentKey = apiKey

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let frame = self.screenCapture.currentFrame()
                let planner: any ComputerUsePlanner = (currentSettings.provider == .offlineNative)
                    ? self.offlinePlanner
                    : self.localVisionPlanner

                let actions = try await planner.planActions(
                    userRequest: trimmed,
                    history: currentHistory,
                    latestFrame: frame,
                    mode: currentMode,
                    settings: currentSettings,
                    apiKey: currentKey
                )

                try Task.checkCancellation()
                self.session.enqueuePlannedActions(actions)
                self.runQueuedActions()
            } catch is CancellationError {
                return
            } catch {
                self.lastErrorMessage = error.localizedDescription
                self.session.messages.append(SessionMessage(role: .system, text: error.localizedDescription))
                self.session.phase = self.session.isMicrophoneMuted ? .idle : .listening
            }
        }
    }

    func approvePendingAction() {
        guard let approved = session.approvePendingConfirmation() else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.executeSingleAction(approved)
            self.runQueuedActions()
        }
    }

    func rejectPendingAction() {
        activeTask?.cancel()
        session.rejectPendingConfirmation()
    }

    func resumeAfterUsagePause() {
        session.usageNoticeMessage = nil
        runQueuedActions()
    }

    func emergencyHalt(reason: String = "Halted (Esc ×2)") {
        activeTask?.cancel()
        audioService.stopSpeaking()
        session.halt(reason: reason)
    }

    func yieldControlToHuman(reason: String) {
        activeTask?.cancel()
        session.pauseForHumanInput(reason: reason)
    }

    func dismissAnnotation(id: UUID) {
        session.dismissAnnotation(id: id)
    }

    func clearAnnotations() {
        session.clearAllAnnotations()
    }

    func resetMemory() {
        activeTask?.cancel()
        session.resetMemory()
        lastErrorMessage = nil
    }

    func setMode(_ mode: SkydiveMode) {
        session.mode = mode
        settings.defaultMode = mode
    }

    // MARK: - Execution Loop

    private func runQueuedActions() {
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            let policy = DestructiveActionPolicy(
                enabled: self.settings.requireConfirmationForDestructiveActions
            )

            while !Task.isCancelled {
                guard let nextAction = self.session.prepareNextAction(
                    policy: policy,
                    autoPauseThreshold: self.settings.autoPauseStepThreshold
                ) else {
                    break
                }
                await self.executeSingleAction(nextAction)
            }
        }
    }

    private func executeSingleAction(_ action: ComputerAction) async {
        switch action {
        case .reply(let text, let speak):
            if speak || settings.speakResponses {
                audioService.speak(text)
            }
        case .annotate, .clearAnnotations:
            break
        default:
            let needsAccessibility: Bool
            switch action {
            case .moveMouse, .click, .clickElementNamed, .drag, .scroll, .typeText, .hotkey:
                needsAccessibility = true
            default:
                needsAccessibility = false
            }

            permissions.refresh()
            if needsAccessibility && !permissions.hasAccessibility {
                lastErrorMessage = "Grant Accessibility in System Settings to control mouse & keyboard."
                permissions.requestAccessibility()
                session.pauseForHumanInput(reason: "Grant Accessibility permission in System Settings")
                return
            }

            do {
                let frame = screenCapture.currentFrame()
                let outcome = try await inputExecutor.execute(
                    action,
                    speed: settings.actionSpeed,
                    latestFrame: frame
                )
                if let ann = outcome.producedAnnotation {
                    session.annotations.append(ann)
                }
                if let msg = outcome.feedbackMessage, !msg.isEmpty {
                    session.messages.append(SessionMessage(role: .assistant, text: msg))
                    if settings.speakResponses {
                        audioService.speak(msg)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }
    }

    private func startScreenCaptureIfPermitted() {
        permissions.refresh()
        guard permissions.hasScreenRecording else { return }
        let interval = settings.modelSpeed.frameIntervalMs
        Task {
            try? await screenCapture.start(frameIntervalMs: interval)
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsStorageKey)
        }
    }
}
