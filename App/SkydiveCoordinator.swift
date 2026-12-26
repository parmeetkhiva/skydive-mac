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
    /// Manually entered API key stored in plain app UserDefaults (NO macOS Keychain access).
    @Published var apiKey: String {
        didSet { APIKeyLocalStore.save(apiKey) }
    }
    @Published var isHUDVisible: Bool = true
    @Published var isDrawerExpanded: Bool = false
    @Published var lastErrorMessage: String? = nil
    @Published var activeAutonomousStep: Int = 0
    @Published var activeAutonomousMaxSteps: Int = 0
    @Published var screenTestStatus: String? = nil
    @Published var geminiTestStatus: String? = nil

    let permissions = PermissionsManager()
    let audioService = RealtimeAudioService()

    private let screenCapture = ScreenCaptureService()
    private let inputExecutor = MacOSInputExecutor()
    private let oversightMonitor = GlobalOversightMonitor()
    private let geminiPlanner = GeminiComputerUsePlanner()
    private let localVisionPlanner = LocalVisionAIPlanner()
    private let offlinePlanner = OfflineMacCommandPlanner()

    private var activeTask: Task<Void, Never>?
    private var activeGoal: String? = nil
    private var completedStepLogs: [String] = []
    private var isBootstrapped = false
    var onHideHUDRequested: () -> Void = {}

    private static let settingsStorageKey = "com.skydive.mac.settings.v3"

    init() {
        let existingKey = APIKeyLocalStore.load()
        let loadedSettings: SkydiveSettings
        if let data = UserDefaults.standard.data(forKey: Self.settingsStorageKey),
           let decoded = try? JSONDecoder().decode(SkydiveSettings.self, from: data) {
            loadedSettings = decoded
        } else {
            loadedSettings = SkydiveSettings(provider: existingKey.isEmpty ? .offlineNative : .gemini)
        }
        self.settings = loadedSettings
        self.apiKey = existingKey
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

    // MARK: - Live Diagnostics (Settings Buttons)

    func testScreenCaptureNow() {
        screenTestStatus = "Testing live screen capture…"
        Task { [weak self] in
            guard let self else { return }
            let result = await self.screenCapture.captureFreshFrameWithDiagnostics()
            if let frame = result.frame {
                self.permissions.markScreenRecordingVerified()
                self.screenTestStatus = "✓ Working — captured \(frame.width)×\(frame.height) via \(result.method) (\(frame.jpegData.count / 1024) KB)"
            } else {
                self.screenTestStatus = "✗ \(result.errorMessage ?? "Screen capture failed.")"
            }
        }
    }

    func resetStalePermissions() {
        screenTestStatus = "Resetting stale macOS permissions…"
        Task { [weak self] in
            guard let self else { return }
            let msg = await self.permissions.resetStalePermissions()
            self.screenTestStatus = msg
        }
    }

    func testGeminiAPIKey() {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            geminiTestStatus = "✗ Paste your Gemini API key above first."
            return
        }
        let model = settings.activeGeminiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        geminiTestStatus = "Testing \(model)…"

        Task { [weak self] in
            guard let self else { return }
            do {
                let testInput = AgentStepInput(
                    goal: "Respond with task_complete saying 'Gemini connection OK'. Do not click anything.",
                    stepNumber: 1,
                    maxSteps: 1,
                    mode: .guide,
                    settings: self.settings,
                    apiKey: trimmedKey
                )
                let actions = try await self.geminiPlanner.planNextStep(testInput)
                self.geminiTestStatus = "✓ Connected to \(model) (\(actions.count) action(s) parsed)"
            } catch {
                self.geminiTestStatus = "✗ \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Voice & Text Input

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
            startBackgroundScreenStream()
        } else {
            audioService.stopListening()
        }
    }

    func submitUtterance(_ text: String, viaVoice: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let lower = trimmed.lowercased()
        if lower == "quit skydive" || lower == "close skydive" || lower == "exit skydive" {
            quitApp()
            return
        }

        if (lower == "continue" || lower == "resume" || lower == "keep going"), let goal = activeGoal {
            lastErrorMessage = nil
            session.usageNoticeMessage = nil
            startAutonomousLoop(goal: goal, startingStep: max(1, activeAutonomousStep + 1))
            return
        }

        lastErrorMessage = nil
        activeTask?.cancel()
        audioService.stopSpeaking()

        session.submitUserUtterance(trimmed, viaVoice: viaVoice)
        guard session.phase == .thinking else {
            clearAutonomousGoalState()
            return
        }

        startBackgroundScreenStream()

        let hasKey = !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if settings.provider == .gemini && !hasKey {
            runSingleShotOffline(goal: trimmed, showGeminiHint: true)
            return
        }

        if settings.provider.supportsAutonomousLoop {
            completedStepLogs.removeAll()
            startAutonomousLoop(goal: trimmed, startingStep: 1)
        } else {
            runSingleShotOffline(goal: trimmed, showGeminiHint: false)
        }
    }

    func approvePendingAction() {
        guard let approved = session.approvePendingConfirmation() else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            let didStop = await self.executeSingleAction(approved)
            guard !didStop, !Task.isCancelled else { return }

            let pausedOrEnded = await self.drainPendingQueue()
            guard !pausedOrEnded, !Task.isCancelled else { return }

            if let goal = self.activeGoal, self.settings.provider.supportsAutonomousLoop {
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                await self.executeAutonomousSteps(goal: goal, startingStep: self.activeAutonomousStep + 1)
            }
        }
    }

    func rejectPendingAction() {
        activeTask?.cancel()
        clearAutonomousGoalState()
        session.rejectPendingConfirmation()
    }

    func resumeAfterUsagePause() {
        session.usageNoticeMessage = nil
        if let goal = activeGoal, settings.provider.supportsAutonomousLoop {
            startAutonomousLoop(goal: goal, startingStep: max(1, activeAutonomousStep))
        } else {
            activeTask?.cancel()
            activeTask = Task { [weak self] in
                _ = await self?.drainPendingQueue()
            }
        }
    }

    func emergencyHalt(reason: String = "Halted (Esc ×2)") {
        activeTask?.cancel()
        clearAutonomousGoalState()
        audioService.stopSpeaking()
        session.halt(reason: reason)
    }

    func yieldControlToHuman(reason: String) {
        activeTask?.cancel()
        audioService.stopSpeaking()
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
        clearAutonomousGoalState()
        session.resetMemory()
        lastErrorMessage = nil
    }

    func setMode(_ mode: SkydiveMode) {
        session.mode = mode
        settings.defaultMode = mode
    }

    // MARK: - Autonomous Multi-Step Observe -> Plan -> Act -> Re-observe Loop

    private func startAutonomousLoop(goal: String, startingStep: Int) {
        activeTask?.cancel()
        activeGoal = goal
        activeAutonomousMaxSteps = max(1, settings.maxAutonomousStepsPerTask)
        activeTask = Task { [weak self] in
            await self?.executeAutonomousSteps(goal: goal, startingStep: startingStep)
        }
    }

    private func executeAutonomousSteps(goal: String, startingStep: Int) async {
        let maxSteps = max(startingStep, settings.maxAutonomousStepsPerTask)
        activeAutonomousMaxSteps = maxSteps

        for step in startingStep...maxSteps {
            if Task.isCancelled { return }

            activeAutonomousStep = step
            session.phase = .thinking

            // 1. Observe: directly attempt live capture (ScreenCaptureKit -> screencapture CLI fallback).
            // Never hard-block on stale CGPreflightScreenCaptureAccess()!
            let captureResult = await screenCapture.captureFreshFrameWithDiagnostics()
            if captureResult.frame != nil {
                permissions.markScreenRecordingVerified()
            } else if let errMsg = captureResult.errorMessage {
                lastErrorMessage = errMsg
                session.messages.append(SessionMessage(role: .system, text: errMsg))
                session.pauseForHumanInput(reason: "Screen capture blocked — open Settings (⌘,) → Permissions")
                return
            }

            let uiContext = inputExecutor.captureDesktopUIContext()

            // 2. Plan: send live screenshot + Accessibility UI map to Google Gemini or Local Ollama
            let input = AgentStepInput(
                goal: goal,
                stepNumber: step,
                maxSteps: maxSteps,
                completedStepLogs: completedStepLogs,
                history: session.messages,
                latestFrame: captureResult.frame,
                uiContext: uiContext,
                mode: session.mode,
                settings: settings,
                apiKey: apiKey
            )

            let plannedActions: [ComputerAction]
            do {
                let planner: any ComputerUsePlanner = (settings.provider == .gemini)
                    ? geminiPlanner
                    : localVisionPlanner
                plannedActions = try await planner.planNextStep(input)
            } catch is CancellationError {
                return
            } catch {
                lastErrorMessage = error.localizedDescription
                session.messages.append(SessionMessage(role: .system, text: error.localizedDescription))
                session.phase = session.isMicrophoneMuted ? .idle : .listening
                clearAutonomousGoalState()
                return
            }

            if Task.isCancelled { return }

            guard !plannedActions.isEmpty else {
                clearAutonomousGoalState()
                session.phase = session.isMicrophoneMuted ? .idle : .listening
                return
            }

            // 3. Act: execute queued actions with safety guardrails
            session.enqueuePlannedActions(plannedActions)
            let stoppedOrPaused = await drainPendingQueue()
            if stoppedOrPaused || Task.isCancelled {
                return
            }

            // 4. Re-observe settle delay before capturing next frame
            let settleMs: UInt64 = settings.modelSpeed == .fastest ? 260 : 480
            try? await Task.sleep(nanoseconds: settleMs * 1_000_000)
        }

        session.phase = .pausedByUser(reason: "Paused after \(maxSteps) steps — say \"continue\" to keep going")
        session.messages.append(SessionMessage(role: .system, text: "Paused after \(maxSteps) autonomous steps. Type or say \"continue\" to run more steps."))
    }

    private func runSingleShotOffline(goal: String, showGeminiHint: Bool) {
        activeTask?.cancel()
        clearAutonomousGoalState()
        activeTask = Task { [weak self] in
            guard let self else { return }
            let captureResult = await self.screenCapture.captureFreshFrameWithDiagnostics()
            if captureResult.frame != nil {
                self.permissions.markScreenRecordingVerified()
            }
            let input = AgentStepInput(
                goal: goal,
                stepNumber: 1,
                maxSteps: 1,
                history: self.session.messages,
                latestFrame: captureResult.frame,
                uiContext: self.inputExecutor.captureDesktopUIContext(),
                mode: self.session.mode,
                settings: self.settings,
                apiKey: nil
            )
            do {
                let actions = try await self.offlinePlanner.planNextStep(input)
                try Task.checkCancellation()
                if showGeminiHint {
                    self.lastErrorMessage = "Enter your Gemini API key in Settings (⌘,) for complex multi-step tasks (ran offline fallback)."
                }
                self.session.enqueuePlannedActions(actions)
                _ = await self.drainPendingQueue()
            } catch is CancellationError {
                return
            } catch {
                self.lastErrorMessage = error.localizedDescription
                self.session.phase = self.session.isMicrophoneMuted ? .idle : .listening
            }
        }
    }

    private func drainPendingQueue() async -> Bool {
        let policy = DestructiveActionPolicy(
            enabled: settings.requireConfirmationForDestructiveActions
        )

        while !Task.isCancelled {
            guard let nextAction = session.prepareNextAction(
                policy: policy,
                autoPauseThreshold: settings.autoPauseStepThreshold
            ) else {
                if case .awaitingConfirmation = session.phase { return true }
                if case .pausedByUser = session.phase { return true }
                return false
            }

            let stopped = await executeSingleAction(nextAction)
            if stopped { return true }

            if nextAction.terminatesAutonomousLoop {
                clearAutonomousGoalState()
                return true
            }
        }
        return true
    }

    private func executeSingleAction(_ action: ComputerAction) async -> Bool {
        switch action {
        case .reply(let text, let speak):
            if speak || settings.speakResponses {
                audioService.speak(text)
            }
            return false

        case .taskComplete(let summary):
            if settings.speakResponses {
                audioService.speak(summary)
            }
            return false

        case .askUser(let question):
            if settings.speakResponses {
                audioService.speak(question)
            }
            return false

        case .annotate, .clearAnnotations:
            completedStepLogs.append(action.summary)
            return false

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
                lastErrorMessage = "Grant Accessibility in System Settings (or click Reset Stale Permissions in Settings → Permissions)."
                permissions.requestAccessibility()
                session.pauseForHumanInput(reason: "Grant Accessibility permission in System Settings")
                return true
            }

            do {
                let frame = await screenCapture.captureFreshFrame()
                let outcome = try await inputExecutor.execute(
                    action,
                    speed: settings.actionSpeed,
                    latestFrame: frame
                )
                if let ann = outcome.producedAnnotation {
                    session.annotations.append(ann)
                }
                if let msg = outcome.feedbackMessage, !msg.isEmpty {
                    completedStepLogs.append("\(action.summary) -> \(msg)")
                    session.messages.append(SessionMessage(role: .assistant, text: msg))
                    if settings.speakResponses {
                        audioService.speak(msg)
                    }
                } else {
                    completedStepLogs.append(action.summary)
                }
                return false
            } catch is CancellationError {
                return true
            } catch {
                lastErrorMessage = error.localizedDescription
                completedStepLogs.append("\(action.summary) FAILED: \(error.localizedDescription)")
                return false
            }
        }
    }

    private func clearAutonomousGoalState() {
        activeGoal = nil
        activeAutonomousStep = 0
        activeAutonomousMaxSteps = 0
    }

    private func startBackgroundScreenStream() {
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
