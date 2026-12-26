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
    private let openAIPlanner = OpenAIVisionPlanner()
    private let demoPlanner = DemoComputerUsePlanner()

    private var activeTask: Task<Void, Never>?
    private var isBootstrapped = false

    private static let settingsStorageKey = "com.skydive.mac.settings.v1"

    init() {
        let loadedSettings: SkydiveSettings
        if let data = UserDefaults.standard.data(forKey: Self.settingsStorageKey),
           let decoded = try? JSONDecoder().decode(SkydiveSettings.self, from: data) {
            loadedSettings = decoded
        } else {
            // Default to Demo mode if no API key exists yet so first launch works immediately.
            let existingKey = KeychainStore.loadAPIKey()
            loadedSettings = SkydiveSettings(provider: existingKey.isEmpty ? .demo : .openAI)
        }
        self.settings = loadedSettings
        self.apiKey = KeychainStore.loadAPIKey()
        self.session = SkydiveSessionState(mode: loadedSettings.defaultMode)
    }

    func bootstrap(onToggleHUD: @escaping () -> Void) {
        guard !isBootstrapped else { return }
        isBootstrapped = true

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
        audioService.onRealtimeToolCall = { [weak self] toolName, argsJSON in
            guard let self else { return }
            if let action = ComputerActionParser.parse(
                toolName: toolName,
                argumentsJSON: argsJSON,
                defaultColorHex: self.settings.defaultAnnotationColorHex
            ) {
                self.session.enqueuePlannedActions([action])
                self.runQueuedActions()
            }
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

    func toggleMicrophone() {
        lastErrorMessage = nil
        permissions.refresh()

        let willUnmute = session.isMicrophoneMuted || !session.phase.isActiveSession
        session.toggleMicrophone()

        if willUnmute && !session.isMicrophoneMuted {
            if !permissions.hasMicrophone {
                permissions.requestMicrophone()
            }
            if settings.provider != .openAI && !permissions.hasSpeechRecognition {
                permissions.requestSpeechRecognition()
            }
            audioService.startListening(settings: settings, apiKey: apiKey)
            startScreenCaptureIfPermitted()
        } else {
            audioService.stopListening()
        }
    }

    func submitUtterance(_ text: String, viaVoice: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        lastErrorMessage = nil
        activeTask?.cancel()
        audioService.stopSpeaking()

        if !viaVoice && audioService.isRealtimeConnected {
            audioService.sendTextIntoRealtimeSession(trimmed)
        }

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
                let planner: any ComputerUsePlanner = (currentSettings.provider == .demo)
                    ? self.demoPlanner
                    : self.openAIPlanner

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
        audioService.cancelRealtimeResponse()
        audioService.stopSpeaking()
        session.halt(reason: reason)
    }

    func yieldControlToHuman(reason: String) {
        activeTask?.cancel()
        audioService.cancelRealtimeResponse()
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
            if !permissions.hasAccessibility && settings.provider != .demo {
                lastErrorMessage = "Accessibility permission required to control mouse & keyboard."
                permissions.requestAccessibility()
                session.pauseForHumanInput(reason: "Grant Accessibility permission in System Settings")
                return
            }
            do {
                try await inputExecutor.execute(action, speed: settings.actionSpeed)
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
