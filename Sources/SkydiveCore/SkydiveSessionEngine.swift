import Foundation

public enum SessionPhase: Equatable, Sendable {
    case idle
    case listening
    case thinking
    case acting(summary: String)
    case guiding(summary: String)
    case awaitingConfirmation(PendingConfirmation)
    case pausedByUser(reason: String)
    case halted(reason: String)

    public var isActing: Bool {
        if case .acting = self { return true }
        return false
    }

    public var isActiveSession: Bool {
        switch self {
        case .idle, .halted: return false
        default: return true
        }
    }

    public var statusLabel: String {
        switch self {
        case .idle: return "Ready — Say or type anything"
        case .listening: return "Listening…"
        case .thinking: return "Thinking…"
        case .acting(let summary): return summary
        case .guiding(let summary): return summary
        case .awaitingConfirmation: return "Review required before continuing"
        case .pausedByUser(let reason): return reason
        case .halted(let reason): return reason
        }
    }
}

public struct PendingConfirmation: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let action: ComputerAction
    public let reason: String
    public let severity: SafetySeverity

    public init(id: UUID = UUID(), action: ComputerAction, reason: String, severity: SafetySeverity) {
        self.id = id
        self.action = action
        self.reason = reason
        self.severity = severity
    }
}

public struct SessionMessage: Identifiable, Equatable, Sendable {
    public enum Role: String, Sendable {
        case userVoice
        case userText
        case assistant
        case action
        case system
    }

    public let id: UUID
    public let role: Role
    public let text: String
    public let timestamp: Date

    public init(id: UUID = UUID(), role: Role, text: String, timestamp: Date = Date()) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
    }
}

/// Core session state machine coordinating unified voice+text sessions, mid-task steering,
/// on-screen annotations, guardrails, and usage pause notices.
public struct SkydiveSessionState: Equatable, Sendable {
    public var phase: SessionPhase = .idle
    public var mode: SkydiveMode = .act
    public var isMicrophoneMuted: Bool = false
    public var messages: [SessionMessage] = []
    public var annotations: [ScreenAnnotation] = []
    public var pendingActionQueue: [ComputerAction] = []
    public var stepsExecutedInSession: Int = 0
    public var usageNoticeMessage: String? = nil

    public init(mode: SkydiveMode = .act) {
        self.mode = mode
    }

    public mutating func startSession(listening: Bool) {
        isMicrophoneMuted = !listening
        usageNoticeMessage = nil
        phase = listening ? .listening : .idle
    }

    public mutating func toggleMicrophone() {
        isMicrophoneMuted.toggle()
        if isMicrophoneMuted {
            if phase == .listening {
                phase = .idle
            }
        } else if phase == .idle || phase.isActiveSession == false {
            phase = .listening
        }
    }

    public mutating func submitUserUtterance(_ text: String, viaVoice: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Mid-task steering: clear queued stale actions so the agent immediately pivots
        pendingActionQueue.removeAll()

        messages.append(SessionMessage(
            role: viaVoice ? .userVoice : .userText,
            text: trimmed
        ))

        let lower = trimmed.lowercased()
        if lower == "stop" || lower == "cancel" || lower == "halt" {
            halt(reason: "Stopped by request")
            return
        }
        if lower.contains("clear marks") || lower.contains("clear annotations") || lower.contains("clear screen") {
            annotations.removeAll()
            messages.append(SessionMessage(role: .assistant, text: "Cleared on-screen marks."))
            phase = isMicrophoneMuted ? .idle : .listening
            return
        }

        phase = .thinking
    }

    public mutating func enqueuePlannedActions(_ actions: [ComputerAction]) {
        pendingActionQueue.append(contentsOf: actions)
    }

    /// Pops the next action and evaluates safety guardrails & Guide-mode constraints.
    public mutating func prepareNextAction(
        policy: DestructiveActionPolicy,
        autoPauseThreshold: Int
    ) -> ComputerAction? {
        if autoPauseThreshold > 0 && stepsExecutedInSession > 0 && stepsExecutedInSession % autoPauseThreshold == 0 && usageNoticeMessage == nil {
            usageNoticeMessage = "Paused after \(stepsExecutedInSession) steps to protect your allowance. Say \"continue\" or click Resume."
            phase = .pausedByUser(reason: "Usage checkpoint (\(stepsExecutedInSession) steps)")
            return nil
        }

        guard !pendingActionQueue.isEmpty else {
            phase = isMicrophoneMuted ? .idle : .listening
            return nil
        }

        let next = pendingActionQueue.removeFirst()

        // In Guide mode, convert input clicks into visual pointers rather than taking control.
        if mode == .guide, case .click(let point, _, _, let desc) = next {
            let annotation = ScreenAnnotation(
                kind: .pointer(at: point, label: desc ?? "Click here")
            )
            annotations.append(annotation)
            phase = .guiding(summary: "Guiding: \(desc ?? "Click here")")
            messages.append(SessionMessage(role: .action, text: "Pointed to \(desc ?? "target")"))
            return .annotate(annotation)
        }

        switch policy.evaluate(next) {
        case .allow:
            return applyApprovedActionState(next)
        case .requireConfirmation(let reason, let severity):
            let pending = PendingConfirmation(action: next, reason: reason, severity: severity)
            phase = .awaitingConfirmation(pending)
            messages.append(SessionMessage(role: .system, text: "Paused for confirmation: \(reason)"))
            return nil
        }
    }

    public mutating func approvePendingConfirmation() -> ComputerAction? {
        guard case .awaitingConfirmation(let pending) = phase else { return nil }
        return applyApprovedActionState(pending.action)
    }

    public mutating func rejectPendingConfirmation() {
        guard case .awaitingConfirmation = phase else { return }
        pendingActionQueue.removeAll()
        messages.append(SessionMessage(role: .system, text: "Action cancelled by user."))
        phase = isMicrophoneMuted ? .idle : .listening
    }

    public mutating func dismissAnnotation(id: UUID) {
        annotations.removeAll { $0.id == id }
    }

    public mutating func clearAllAnnotations() {
        annotations.removeAll()
    }

    public mutating func pauseForHumanInput(reason: String = "You have control") {
        pendingActionQueue.removeAll()
        phase = .pausedByUser(reason: reason)
        messages.append(SessionMessage(role: .system, text: "Paused — \(reason)"))
    }

    public mutating func halt(reason: String = "Halted (Esc ×2)") {
        pendingActionQueue.removeAll()
        phase = .halted(reason: reason)
        messages.append(SessionMessage(role: .system, text: reason))
    }

    public mutating func resetMemory() {
        messages.removeAll()
        annotations.removeAll()
        pendingActionQueue.removeAll()
        stepsExecutedInSession = 0
        usageNoticeMessage = nil
        phase = .idle
    }

    private mutating func applyApprovedActionState(_ action: ComputerAction) -> ComputerAction {
        stepsExecutedInSession += 1
        switch action {
        case .annotate(let annotation):
            annotations.append(annotation)
            phase = .guiding(summary: action.summary)
            messages.append(SessionMessage(role: .action, text: action.summary))
        case .clearAnnotations:
            annotations.removeAll()
            phase = .guiding(summary: "Cleared marks")
            messages.append(SessionMessage(role: .action, text: action.summary))
        case .reply(let text, _):
            messages.append(SessionMessage(role: .assistant, text: text))
            phase = isMicrophoneMuted ? .idle : .listening
        case .taskComplete(let summary):
            messages.append(SessionMessage(role: .assistant, text: summary))
            phase = isMicrophoneMuted ? .idle : .listening
        case .askUser(let question):
            messages.append(SessionMessage(role: .assistant, text: question))
            phase = .pausedByUser(reason: question)
        default:
            phase = .acting(summary: action.summary)
            messages.append(SessionMessage(role: .action, text: action.summary))
        }
        return action
    }
}
