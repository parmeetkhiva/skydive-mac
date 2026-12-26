import Foundation

/// Controls how fast the local planner / frame capture updates.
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
        case .default: return "Balanced capture cadence & lower CPU usage"
        case .fastest: return "Lowest latency steering & faster frame refresh"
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

/// 100% offline-first engine selector (no ChatGPT / cloud required).
public enum BackendProvider: String, CaseIterable, Codable, Sendable, Identifiable {
    case offlineNative = "offline_native"
    case localOllama = "local_ollama"
    case customLocalServer = "custom_local"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .offlineNative: return "Offline Built-in Mac Engine (No Internet, Zero Setup)"
        case .localOllama: return "Offline Local Vision AI (Ollama / LM Studio on localhost)"
        case .customLocalServer: return "Custom Local / Self-Hosted VLM Endpoint"
        }
    }
}

public struct SkydiveSettings: Codable, Equatable, Sendable {
    public var provider: BackendProvider
    public var localServerBaseURL: String
    public var localVisionModelDefault: String
    public var localVisionModelFastest: String
    public var modelSpeed: ModelSpeed
    public var actionSpeed: ActionSpeed
    public var defaultMode: SkydiveMode
    public var customInstructions: String
    public var requireConfirmationForDestructiveActions: Bool
    public var autoPauseStepThreshold: Int
    public var speakResponses: Bool
    public var preferOnDeviceSpeech: Bool
    public var defaultAnnotationColorHex: String

    public init(
        provider: BackendProvider = .offlineNative,
        localServerBaseURL: String = "http://127.0.0.1:11434/v1",
        localVisionModelDefault: String = "qwen2.5vl:7b",
        localVisionModelFastest: String = "qwen2.5vl:3b",
        modelSpeed: ModelSpeed = .default,
        actionSpeed: ActionSpeed = .balanced,
        defaultMode: SkydiveMode = .act,
        customInstructions: String = "",
        requireConfirmationForDestructiveActions: Bool = true,
        autoPauseStepThreshold: Int = 25,
        speakResponses: Bool = false,
        preferOnDeviceSpeech: Bool = true,
        defaultAnnotationColorHex: String = "#38BDF8"
    ) {
        self.provider = provider
        self.localServerBaseURL = localServerBaseURL
        self.localVisionModelDefault = localVisionModelDefault
        self.localVisionModelFastest = localVisionModelFastest
        self.modelSpeed = modelSpeed
        self.actionSpeed = actionSpeed
        self.defaultMode = defaultMode
        self.customInstructions = customInstructions
        self.requireConfirmationForDestructiveActions = requireConfirmationForDestructiveActions
        self.autoPauseStepThreshold = autoPauseStepThreshold
        self.speakResponses = speakResponses
        self.preferOnDeviceSpeech = preferOnDeviceSpeech
        self.defaultAnnotationColorHex = defaultAnnotationColorHex
    }

    public var activeLocalModel: String {
        switch modelSpeed {
        case .default: return localVisionModelDefault
        case .fastest: return localVisionModelFastest
        }
    }
}
