import Foundation

/// Magic value stamped onto CGEvent userData for Skydive-generated synthetic events
/// so Hardware Priority immediately distinguishes human mouse/keyboard input from agent actions.
public let kSkydiveSyntheticEventTag: Int64 = 0x534B_5944_4956_4501

/// Detects Skydive's Double-Escape emergency halt (pressing Escape twice within `windowSeconds`).
public struct DoubleEscapeDetector: Sendable {
    public let windowSeconds: TimeInterval
    private var lastEscapeTimestamp: TimeInterval?

    public init(windowSeconds: TimeInterval = 1.0) {
        self.windowSeconds = windowSeconds
    }

    /// Call on every global Escape key-down event. Returns `true` when Double-Escape halt triggers.
    public mutating func registerEscape(at timestamp: TimeInterval) -> Bool {
        guard let previous = lastEscapeTimestamp else {
            lastEscapeTimestamp = timestamp
            return false
        }
        if (timestamp - previous) <= windowSeconds && (timestamp - previous) >= 0 {
            lastEscapeTimestamp = nil
            return true
        }
        lastEscapeTimestamp = timestamp
        return false
    }

    public mutating func reset() {
        lastEscapeTimestamp = nil
    }
}

/// Evaluates whether physical mouse movement or typing should immediately supersede agent control.
public struct HardwarePriorityGuard: Sendable {
    public let mouseOverrideThresholdPx: Double
    private var lastPhysicalMousePosition: (x: Double, y: Double)?

    public init(mouseOverrideThresholdPx: Double = 14.0) {
        self.mouseOverrideThresholdPx = mouseOverrideThresholdPx
    }

    public mutating func shouldYieldToHumanMouse(
        x: Double,
        y: Double,
        eventUserData: Int64,
        agentIsActing: Bool
    ) -> Bool {
        // Ignore our own synthetic pointer moves
        guard eventUserData != kSkydiveSyntheticEventTag else { return false }
        guard agentIsActing else {
            lastPhysicalMousePosition = (x, y)
            return false
        }
        defer { lastPhysicalMousePosition = (x, y) }
        guard let prev = lastPhysicalMousePosition else { return false }
        let dx = x - prev.x
        let dy = y - prev.y
        return hypot(dx, dy) >= mouseOverrideThresholdPx
    }

    public func shouldYieldToHumanKey(eventUserData: Int64, agentIsActing: Bool) -> Bool {
        guard agentIsActing else { return false }
        return eventUserData != kSkydiveSyntheticEventTag
    }

    public mutating func reset() {
        lastPhysicalMousePosition = nil
    }
}

public enum SafetyDecision: Equatable, Sendable {
    case allow
    case requireConfirmation(reason: String, severity: SafetySeverity)
}

public enum SafetySeverity: String, Codable, Equatable, Sendable {
    case medium
    case high
}

/// Skydive's destructive-action guardrail: pauses before high-impact operations like deleting files,
/// sending outbound messages/emails, submitting payments, or executing destructive commands.
public struct DestructiveActionPolicy: Sendable {
    public var enabled: Bool
    public var customBlockedKeywords: [String]

    private static let highRiskButtonTerms: [String] = [
        "delete", "remove permanently", "empty trash", "erase", "format",
        "send", "publish", "post", "submit payment", "pay now", "purchase",
        "transfer", "wire", "confirm order", "uninstall", "reset all"
    ]

    private static let highRiskTypedPatterns: [String] = [
        "rm -rf", "rm -r ", "sudo rm", "mkfs", "dd if=", "shutdown", "reboot",
        "drop table", "drop database", "git push --force", "git reset --hard"
    ]

    public init(enabled: Bool = true, customBlockedKeywords: [String] = []) {
        self.enabled = enabled
        self.customBlockedKeywords = customBlockedKeywords
    }

    public func evaluate(_ action: ComputerAction) -> SafetyDecision {
        guard enabled else { return .allow }

        let extraTerms = customBlockedKeywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }

        switch action {
        case .click(_, _, _, let description):
            guard let desc = description?.lowercased(), !desc.isEmpty else { return .allow }
            for term in Self.highRiskButtonTerms + extraTerms {
                if desc.contains(term) {
                    return .requireConfirmation(
                        reason: "This click targets \"\(description ?? term)\", which may send data or permanently modify items.",
                        severity: .high
                    )
                }
            }
            return .allow

        case .hotkey(let keys, let description):
            let normalized = Set(keys.map { $0.lowercased() })
            let hasCmd = normalized.contains("cmd") || normalized.contains("command") || normalized.contains("⌘")
            let hasShift = normalized.contains("shift") || normalized.contains("⇧")
            let hasDelete = normalized.contains("delete") || normalized.contains("backspace") || normalized.contains("⌫")
            let hasReturn = normalized.contains("return") || normalized.contains("enter") || normalized.contains("↩")

            if hasCmd && hasDelete {
                return .requireConfirmation(
                    reason: hasShift
                        ? "Empty Trash shortcut (⌘⇧⌫) permanently deletes files."
                        : "Move to Trash / Delete shortcut (⌘⌫) removes selected items.",
                    severity: .high
                )
            }
            if hasCmd && hasReturn {
                if let desc = description?.lowercased(), desc.contains("send") || desc.contains("post") || desc.contains("submit") {
                    return .requireConfirmation(
                        reason: "Shortcut ⌘↩ will \(description ?? "send or submit").",
                        severity: .high
                    )
                }
            }
            return .allow

        case .typeText(let text, let pressEnter):
            let lower = text.lowercased()
            for pattern in Self.highRiskTypedPatterns + extraTerms {
                if lower.contains(pattern) {
                    return .requireConfirmation(
                        reason: "Typed command contains high-impact operation \"\(pattern)\".",
                        severity: .high
                    )
                }
            }
            if pressEnter && (lower.contains("delete") && lower.contains("confirm")) {
                return .requireConfirmation(
                    reason: "Typing a delete confirmation and pressing Return.",
                    severity: .medium
                )
            }
            return .allow

        case .clickElementNamed(let query, _, _):
            let desc = query.lowercased()
            for term in Self.highRiskButtonTerms + extraTerms {
                if desc.contains(term) {
                    return .requireConfirmation(
                        reason: "This click targets \"\(query)\", which may send data or permanently modify items.",
                        severity: .high
                    )
                }
            }
            return .allow

        case .systemCommand(let cmd):
            switch cmd {
            case .emptyTrash:
                return .requireConfirmation(
                    reason: "Emptying the Trash permanently deletes all files inside it.",
                    severity: .high
                )
            case .sleepMac:
                return .requireConfirmation(
                    reason: "This will put your Mac to sleep immediately.",
                    severity: .medium
                )
            case .runShellCommand(let command):
                let lower = command.lowercased()
                for pattern in Self.highRiskTypedPatterns + ["sudo ", "diskutil erase", "killall "] + extraTerms {
                    if lower.contains(pattern) {
                        return .requireConfirmation(
                            reason: "Shell command contains high-impact operation \"\(pattern)\".",
                            severity: .high
                        )
                    }
                }
                return .allow
            default:
                return .allow
            }

        case .moveMouse, .drag, .scroll, .openApp, .wait, .annotate, .clearAnnotations, .reply, .highlightElementNamed, .taskComplete, .askUser:
            return .allow
        }
    }
}
