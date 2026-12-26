import Foundation

/// Controls how fast the backing model thinks / streams responses (matches Skydive's Model Speed).
public enum ModelSpeed: String, CaseIterable, Codable, Sendable, Identifiable {
    case `default` = "default"
    case fastest = "fastest"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .default: return "Default"
        case .fastest: return "Fastest"
        }
    }

    public var subtitle: String {
        switch self {
        case .default: return "Balanced reasoning & lower token usage"
        case .fastest: return "Lowest latency steering & faster frame cadence"
        }
    }

    /// Suggested screen capture interval in milliseconds during active sessions.
    public var frameIntervalMs: Int {
        switch self {
        case .default: return 700
        case .fastest: return 300
        }
    }
}

/// Controls how fast Skydive moves the cursor and types (matches Skydive's Action Speed).
public enum ActionSpeed: String, CaseIterable, Codable, Sendable, Identifiable {
    case deliberate = "deliberate"
    case balanced = "balanced"
    case fast = "fast"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .deliberate: return "Deliberate"
        case .balanced: return "Balanced"
        case .fast: return "Fast"
        }
    }

    public var subtitle: String {
        switch self {
        case .deliberate: return "Slow, easy to follow every click"
        case .balanced: return "Smooth default speed"
        case .fast: return "Rapid execution for power workflows"
        }
    }

    public var cursorMoveDurationMs: Int {
        switch self {
        case .deliberate: return 550
        case .balanced: return 220
        case .fast: return 70
        }
    }

    public var keystrokeDelayMs: Int {
        switch self {
        case .deliberate: return 55
        case .balanced: return 18
        case .fast: return 4
        }
    }

    public var postActionSettleMs: Int {
        switch self {
        case .deliberate: return 450
        case .balanced: return 180
        case .fast: return 60
        }
    }
}

/// Interaction mode: act autonomously on screen or guide the user visually without taking control.
public enum SkydiveMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case act = "act"
    case guide = "guide"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .act: return "Act"
        case .guide: return "Guide"
        }
    }
}

/// Pluggable AI provider backend.
public enum BackendProvider: String, CaseIterable, Codable, Sendable, Identifiable {
    case openAI = "openai"
    case customOpenAICompatible = "custom"
    case demo = "demo"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAI: return "OpenAI (Realtime Voice + Vision)"
        case .customOpenAICompatible: return "Custom OpenAI-Compatible (e.g. Skydive-Neo / vLLM)"
        case .demo: return "Local Interactive Demo (No API Key)"
        }
    }
}

public struct SkydiveSettings: Codable, Equatable, Sendable {
    public var provider: BackendProvider
    public var apiBaseURL: String
    public var realtimeWebSocketURL: String
    public var visionModelDefault: String
    public var visionModelFastest: String
    public var realtimeVoiceModel: String
    public var realtimeVoiceName: String
    public var modelSpeed: ModelSpeed
    public var actionSpeed: ActionSpeed
    public var defaultMode: SkydiveMode
    public var customInstructions: String
    public var requireConfirmationForDestructiveActions: Bool
    public var autoPauseStepThreshold: Int
    public var speakResponses: Bool
    public var defaultAnnotationColorHex: String

    public init(
        provider: BackendProvider = .openAI,
        apiBaseURL: String = "https://api.openai.com/v1",
        realtimeWebSocketURL: String = "wss://api.openai.com/v1/realtime",
        visionModelDefault: String = "gpt-4.1",
        visionModelFastest: String = "gpt-4.1-mini",
        realtimeVoiceModel: String = "gpt-4o-realtime-preview",
        realtimeVoiceName: String = "alloy",
        modelSpeed: ModelSpeed = .default,
        actionSpeed: ActionSpeed = .balanced,
        defaultMode: SkydiveMode = .act,
        customInstructions: String = "",
        requireConfirmationForDestructiveActions: Bool = true,
        autoPauseStepThreshold: Int = 25,
        speakResponses: Bool = false,
        defaultAnnotationColorHex: String = "#38BDF8"
    ) {
        self.provider = provider
        self.apiBaseURL = apiBaseURL
        self.realtimeWebSocketURL = realtimeWebSocketURL
        self.visionModelDefault = visionModelDefault
        self.visionModelFastest = visionModelFastest
        self.realtimeVoiceModel = realtimeVoiceModel
        self.realtimeVoiceName = realtimeVoiceName
        self.modelSpeed = modelSpeed
        self.actionSpeed = actionSpeed
        self.defaultMode = defaultMode
        self.customInstructions = customInstructions
        self.requireConfirmationForDestructiveActions = requireConfirmationForDestructiveActions
        self.autoPauseStepThreshold = autoPauseStepThreshold
        self.speakResponses = speakResponses
        self.defaultAnnotationColorHex = defaultAnnotationColorHex
    }

    public var activeVisionModel: String {
        switch modelSpeed {
        case .default: return visionModelDefault
        case .fastest: return visionModelFastest
        }
    }
}
