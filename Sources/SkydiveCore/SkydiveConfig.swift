import Foundation

/// Controls how fast the backing model thinks / captures frames.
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
        case .default: return "Higher reasoning accuracy for complex multi-step workflows"
        case .fastest: return "Lowest latency steering & faster loop cadence"
        }
    }

    public var frameIntervalMs: Int {
        switch self {
        case .default: return 650
        case .fastest: return 280
        }
    }
}

/// Controls how fast Skydive moves the cursor and types.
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
        case .balanced: return 200
        case .fast: return 65
        }
    }

    public var keystrokeDelayMs: Int {
        switch self {
        case .deliberate: return 50
        case .balanced: return 14
        case .fast: return 3
        }
    }

    public var postActionSettleMs: Int {
        switch self {
        case .deliberate: return 450
        case .balanced: return 200
        case .fast: return 80
        }
    }
}

/// Interaction mode: act autonomously on screen or guide visually without taking control.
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

/// Engine selector: Google Gemini autonomous CUA, Offline Local Ollama Vision AI, or Built-in Offline Mac Engine.
public enum BackendProvider: String, CaseIterable, Codable, Sendable, Identifiable {
    case gemini = "gemini"
    case localOllama = "local_ollama"
    case offlineNative = "offline_native"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .gemini: return "Google Gemini (Autonomous Multi-Step Mouse & Keyboard Agent)"
        case .localOllama: return "Offline Local Vision AI (Ollama / LM Studio — Multi-Step Offline)"
        case .offlineNative: return "Offline Built-in Mac Engine (Instant Commands, Zero AI Setup)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .gemini: return "Gemini"
        case .localOllama: return "Local AI"
        case .offlineNative: return "Offline"
        }
    }

    /// Whether this provider supports the autonomous multi-step Observe -> Plan -> Act -> Re-observe loop.
    public var supportsAutonomousLoop: Bool {
        switch self {
        case .gemini, .localOllama: return true
        case .offlineNative: return false
        }
    }
}

public struct SkydiveSettings: Codable, Equatable, Sendable {
    public var provider: BackendProvider
    public var geminiModelDefault: String
    public var geminiModelFastest: String
    public var localServerBaseURL: String
    public var localVisionModelDefault: String
    public var localVisionModelFastest: String
    public var modelSpeed: ModelSpeed
    public var actionSpeed: ActionSpeed
    public var defaultMode: SkydiveMode
    public var customInstructions: String
    public var requireConfirmationForDestructiveActions: Bool
    public var maxAutonomousStepsPerTask: Int
    public var autoPauseStepThreshold: Int
    public var speakResponses: Bool
    public var preferOnDeviceSpeech: Bool
    public var defaultAnnotationColorHex: String

    public init(
        provider: BackendProvider = .gemini,
        geminiModelDefault: String = "gemini-3.8-flash",
        geminiModelFastest: String = "gemini-3.5-flash-lite",
        localServerBaseURL: String = "http://127.0.0.1:11434/v1",
        localVisionModelDefault: String = "qwen2.5vl:7b",
        localVisionModelFastest: String = "qwen2.5vl:3b",
        modelSpeed: ModelSpeed = .default,
        actionSpeed: ActionSpeed = .balanced,
        defaultMode: SkydiveMode = .act,
        customInstructions: String = "",
        requireConfirmationForDestructiveActions: Bool = true,
        maxAutonomousStepsPerTask: Int = 18,
        autoPauseStepThreshold: Int = 25,
        speakResponses: Bool = false,
        preferOnDeviceSpeech: Bool = true,
        defaultAnnotationColorHex: String = "#38BDF8"
    ) {
        self.provider = provider
        self.geminiModelDefault = geminiModelDefault
        self.geminiModelFastest = geminiModelFastest
        self.localServerBaseURL = localServerBaseURL
        self.localVisionModelDefault = localVisionModelDefault
        self.localVisionModelFastest = localVisionModelFastest
        self.modelSpeed = modelSpeed
        self.actionSpeed = actionSpeed
        self.defaultMode = defaultMode
        self.customInstructions = customInstructions
        self.requireConfirmationForDestructiveActions = requireConfirmationForDestructiveActions
        self.maxAutonomousStepsPerTask = maxAutonomousStepsPerTask
        self.autoPauseStepThreshold = autoPauseStepThreshold
        self.speakResponses = speakResponses
        self.preferOnDeviceSpeech = preferOnDeviceSpeech
        self.defaultAnnotationColorHex = defaultAnnotationColorHex
    }

    public var activeGeminiModel: String {
        switch modelSpeed {
        case .default: return geminiModelDefault
        case .fastest: return geminiModelFastest
        }
    }

    public var activeLocalModel: String {
        switch modelSpeed {
        case .default: return localVisionModelDefault
        case .fastest: return localVisionModelFastest
        }
    }
}
