import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ScreenFrame: Sendable {
    public let jpegData: Data
    public let width: Int
    public let height: Int
    public let capturedAt: Date

    public init(jpegData: Data, width: Int, height: Int, capturedAt: Date = Date()) {
        self.jpegData = jpegData
        self.width = width
        self.height = height
        self.capturedAt = capturedAt
    }
}

/// Captures a single planning request for one step of the autonomous computer-use loop.
public struct AgentStepInput: Sendable {
    public let goal: String
    public let stepNumber: Int
    public let maxSteps: Int
    public let completedStepLogs: [String]
    public let history: [SessionMessage]
    public let latestFrame: ScreenFrame?
    public let uiContext: DesktopUIContext?
    public let mode: SkydiveMode
    public let settings: SkydiveSettings
    public let apiKey: String?

    public init(
        goal: String,
        stepNumber: Int = 1,
        maxSteps: Int = 18,
        completedStepLogs: [String] = [],
        history: [SessionMessage] = [],
        latestFrame: ScreenFrame? = nil,
        uiContext: DesktopUIContext? = nil,
        mode: SkydiveMode = .act,
        settings: SkydiveSettings = SkydiveSettings(),
        apiKey: String? = nil
    ) {
        self.goal = goal
        self.stepNumber = stepNumber
        self.maxSteps = maxSteps
        self.completedStepLogs = completedStepLogs
        self.history = history
        self.latestFrame = latestFrame
        self.uiContext = uiContext
        self.mode = mode
        self.settings = settings
        self.apiKey = apiKey
    }
}

public protocol ComputerUsePlanner: Sendable {
    func planNextStep(_ input: AgentStepInput) async throws -> [ComputerAction]
}

public enum PlannerError: Error, LocalizedError {
    case missingGeminiAPIKey
    case invalidEndpoint(String)
    case localServerUnavailable(String)
    case httpError(statusCode: Int, body: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .missingGeminiAPIKey:
            return "Add your Google Gemini API key in Settings (⌘,) — get one at aistudio.google.com/apikey — or switch to Offline Built-in Mac Engine / Local Ollama."
        case .invalidEndpoint(let url):
            return "Invalid API endpoint URL: \(url)"
        case .localServerUnavailable(let url):
            return "Local Vision AI server at \(url) is not running. Start Ollama (e.g. `ollama run qwen2.5vl:7b`), switch to Google Gemini, or use Offline Built-in Mac Engine."
        case .httpError(let code, let body):
            return "Model API returned HTTP \(code): \(body.prefix(260))"
        case .invalidResponse:
            return "Model returned an unexpected response."
        }
    }
}

/// Native Google Gemini Vision + Function Calling autonomous computer-use planner.
/// Uses `https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent`
/// with live desktop screenshots + macOS Accessibility UI element maps.
public struct GeminiComputerUsePlanner: ComputerUsePlanner {
    public init() {}

    public func planNextStep(_ input: AgentStepInput) async throws -> [ComputerAction] {
        guard let key = input.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw PlannerError.missingGeminiAPIKey
        }

        let model = input.settings.activeGeminiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent"
        guard let url = URL(string: urlString) else {
            throw PlannerError.invalidEndpoint(urlString)
        }

        let body = Self.buildRequestBody(for: input)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PlannerError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let errBody = String(decoding: data, as: UTF8.self)
            throw PlannerError.httpError(statusCode: http.statusCode, body: errBody)
        }

        return try Self.parseGeminiResponse(data: data, defaultColorHex: input.settings.defaultAnnotationColorHex)
    }

    public static func buildRequestBody(for input: AgentStepInput) -> [String: Any] {
        let frameW = input.latestFrame?.width ?? 1280
        let frameH = input.latestFrame?.height ?? 720
        let sysPrompt = AgentToolsSchema.systemPrompt(
            mode: input.mode,
            screenWidth: frameW,
            screenHeight: frameH,
            customInstructions: input.settings.customInstructions
        )

        var userTextLines: [String] = [
            "USER GOAL: \(input.goal)",
            "CURRENT STEP: \(input.stepNumber) of \(input.maxSteps)"
        ]
        if !input.completedStepLogs.isEmpty {
            userTextLines.append("ACTIONS ALREADY EXECUTED:")
            for (idx, log) in input.completedStepLogs.suffix(12).enumerated() {
                userTextLines.append("  \(idx + 1). \(log)")
            }
        }
        if let ui = input.uiContext {
            userTextLines.append(ui.formattedForPrompt())
        }
        userTextLines.append("Observe the current screenshot carefully. Decide the next 1–3 actions to make progress, or call `task_complete` if the goal is already satisfied on screen.")

        var parts: [[String: Any]] = [
            ["text": userTextLines.joined(separator: "\n")]
        ]
        if let frame = input.latestFrame, !frame.jpegData.isEmpty {
            parts.append([
                "inlineData": [
                    "mimeType": "image/jpeg",
                    "data": frame.jpegData.base64EncodedString()
                ]
            ])
        }

        return [
            "systemInstruction": [
                "parts": [["text": sysPrompt]]
            ],
            "contents": [
                [
                    "role": "user",
                    "parts": parts
                ]
            ],
            "tools": AgentToolsSchema.geminiToolsJSON(),
            "toolConfig": [
                "functionCallingConfig": [
                    "mode": "AUTO"
                ]
            ],
            "generationConfig": [
                "temperature": 0.15
            ]
        ]
    }

    /// Parses Gemini `generateContent` JSON response (`candidates[0].content.parts`) into `ComputerAction`s.
    public static func parseGeminiResponse(data: Data, defaultColorHex: String = "#38BDF8") throws -> [ComputerAction] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            throw PlannerError.invalidResponse
        }

        var actions: [ComputerAction] = []
        var textSegments: [String] = []

        for part in parts {
            if let fnCall = part["functionCall"] as? [String: Any],
               let name = fnCall["name"] as? String {
                let args = fnCall["args"] as? [String: Any] ?? [:]
                if let parsed = ComputerActionParser.parse(
                    toolName: name,
                    arguments: args,
                    defaultColorHex: defaultColorHex
                ) {
                    actions.append(parsed)
                }
            } else if let text = part["text"] as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    textSegments.append(trimmed)
                }
            }
        }

        if actions.isEmpty && !textSegments.isEmpty {
            actions.append(.taskComplete(summary: textSegments.joined(separator: " ")))
        } else if !textSegments.isEmpty {
            // Surface brief assistant narration before or alongside actions
            actions.insert(.reply(text: textSegments.joined(separator: " "), speak: false), at: 0)
        }

        return actions
    }
}

/// Offline Local Vision AI client for Ollama (`http://127.0.0.1:11434/v1`), LM Studio (`http://127.0.0.1:1234/v1`),
/// or any local OpenAI-compatible VLM server running the same multi-step Observe -> Act loop.
public struct LocalVisionAIPlanner: ComputerUsePlanner {
    private let fallbackOffline = OfflineMacCommandPlanner()

    public init() {}

    public func planNextStep(_ input: AgentStepInput) async throws -> [ComputerAction] {
        let base = input.settings.localServerBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/chat/completions") else {
            throw PlannerError.invalidEndpoint(base)
        }

        let frameW = input.latestFrame?.width ?? 1280
        let frameH = input.latestFrame?.height ?? 720

        var userTextLines: [String] = [
            "USER GOAL: \(input.goal)",
            "CURRENT STEP: \(input.stepNumber) of \(input.maxSteps)"
        ]
        if !input.completedStepLogs.isEmpty {
            userTextLines.append("ACTIONS ALREADY EXECUTED:")
            for (idx, log) in input.completedStepLogs.suffix(10).enumerated() {
                userTextLines.append("  \(idx + 1). \(log)")
            }
        }
        if let ui = input.uiContext {
            userTextLines.append(ui.formattedForPrompt())
        }

        var userContent: [[String: Any]] = [
            ["type": "text", "text": userTextLines.joined(separator: "\n")]
        ]
        if let frame = input.latestFrame, !frame.jpegData.isEmpty {
            userContent.append([
                "type": "image_url",
                "image_url": ["url": "data:image/jpeg;base64,\(frame.jpegData.base64EncodedString())"]
            ])
        }

        let messages: [[String: Any]] = [
            [
                "role": "system",
                "content": AgentToolsSchema.systemPrompt(
                    mode: input.mode,
                    screenWidth: frameW,
                    screenHeight: frameH,
                    customInstructions: input.settings.customInstructions
                )
            ],
            ["role": "user", "content": userContent]
        ]

        let body: [String: Any] = [
            "model": input.settings.activeLocalModel,
            "messages": messages,
            "tools": AgentToolsSchema.openAIToolsJSON(),
            "tool_choice": "auto",
            "temperature": 0.15
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 35
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = input.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            if input.stepNumber == 1 {
                let offlineActions = try await fallbackOffline.planNextStep(input)
                if offlineActions.contains(where: { $0.isInputAction }) {
                    return offlineActions
                }
            }
            throw PlannerError.localServerUnavailable(base)
        }

        guard let http = response as? HTTPURLResponse else {
            throw PlannerError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let errText = String(decoding: data, as: UTF8.self)
            throw PlannerError.httpError(statusCode: http.statusCode, body: errText)
        }

        return try Self.parseChatCompletionResponse(data: data, defaultColorHex: input.settings.defaultAnnotationColorHex)
    }

    public static func parseChatCompletionResponse(data: Data, defaultColorHex: String = "#38BDF8") throws -> [ComputerAction] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw PlannerError.invalidResponse
        }

        var actions: [ComputerAction] = []

        if let toolCalls = message["tool_calls"] as? [[String: Any]] {
            for call in toolCalls {
                guard let fn = call["function"] as? [String: Any],
                      let name = fn["name"] as? String else { continue }
                if let argStr = fn["arguments"] as? String,
                   let parsed = ComputerActionParser.parse(toolName: name, argumentsJSON: argStr, defaultColorHex: defaultColorHex) {
                    actions.append(parsed)
                } else if let argDict = fn["arguments"] as? [String: Any],
                          let parsed = ComputerActionParser.parse(toolName: name, arguments: argDict, defaultColorHex: defaultColorHex) {
                    actions.append(parsed)
                }
            }
        }

        if let text = message["content"] as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if actions.isEmpty {
                    actions.append(.taskComplete(summary: trimmed))
                } else {
                    actions.insert(.reply(text: trimmed, speak: false), at: 0)
                }
            }
        }

        return actions
    }
}
