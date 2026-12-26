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

public protocol ComputerUsePlanner: Sendable {
    func planActions(
        userRequest: String,
        history: [SessionMessage],
        latestFrame: ScreenFrame?,
        mode: SkydiveMode,
        settings: SkydiveSettings,
        apiKey: String?
    ) async throws -> [ComputerAction]
}

public enum PlannerError: Error, LocalizedError {
    case invalidEndpoint(String)
    case localServerUnavailable(String)
    case httpError(statusCode: Int, body: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let url):
            return "Invalid local server URL: \(url)"
        case .localServerUnavailable(let url):
            return "Local Vision AI server at \(url) is not running. Start Ollama (e.g. `ollama run qwen2.5vl:7b`) or use the Built-in Offline Mac Engine."
        case .httpError(let code, let body):
            return "Local AI server returned HTTP \(code): \(body.prefix(220))"
        case .invalidResponse:
            return "Local AI server returned an unexpected response."
        }
    }
}

/// Offline Local Vision AI client for Ollama (`http://127.0.0.1:11434/v1`), LM Studio (`http://127.0.0.1:1234/v1`),
/// MLX-VLM, or any local OpenAI-compatible VLM server — zero cloud / zero ChatGPT required.
public struct LocalVisionAIPlanner: ComputerUsePlanner {
    private let fallbackOffline = OfflineMacCommandPlanner()

    public init() {}

    public func planActions(
        userRequest: String,
        history: [SessionMessage],
        latestFrame: ScreenFrame?,
        mode: SkydiveMode,
        settings: SkydiveSettings,
        apiKey: String?
    ) async throws -> [ComputerAction] {
        let base = settings.localServerBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/chat/completions") else {
            throw PlannerError.invalidEndpoint(base)
        }

        let frameW = latestFrame?.width ?? 1280
        let frameH = latestFrame?.height ?? 720

        var messages: [[String: Any]] = [
            [
                "role": "system",
                "content": AgentToolsSchema.systemPrompt(
                    mode: mode,
                    screenWidth: frameW,
                    screenHeight: frameH,
                    customInstructions: settings.customInstructions
                )
            ]
        ]

        for msg in history.suffix(8) {
            switch msg.role {
            case .userVoice, .userText:
                messages.append(["role": "user", "content": msg.text])
            case .assistant:
                messages.append(["role": "assistant", "content": msg.text])
            case .action:
                messages.append(["role": "assistant", "content": "[Executed] \(msg.text)"])
            case .system:
                break
            }
        }

        var userContent: [[String: Any]] = [
            ["type": "text", "text": userRequest]
        ]
        if let frame = latestFrame, !frame.jpegData.isEmpty {
            let b64 = frame.jpegData.base64EncodedString()
            userContent.append([
                "type": "image_url",
                "image_url": [
                    "url": "data:image/jpeg;base64,\(b64)"
                ]
            ])
        }
        messages.append(["role": "user", "content": userContent])

        let body: [String: Any] = [
            "model": settings.activeLocalModel,
            "messages": messages,
            "tools": AgentToolsSchema.openAIToolsJSON(),
            "tool_choice": "auto",
            "temperature": 0.2
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            // Gracefully fall back to the built-in offline Mac command engine if Ollama isn't running!
            let offlineActions = try await fallbackOffline.planActions(
                userRequest: userRequest,
                history: history,
                latestFrame: latestFrame,
                mode: mode,
                settings: settings,
                apiKey: nil
            )
            if offlineActions.contains(where: { $0.isInputAction }) {
                return offlineActions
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

        return try Self.parseChatCompletionResponse(data: data, defaultColorHex: settings.defaultAnnotationColorHex)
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
                let args = fn["arguments"] as? String ?? "{}"
                if let parsed = ComputerActionParser.parse(
                    toolName: name,
                    argumentsJSON: args,
                    defaultColorHex: defaultColorHex
                ) {
                    actions.append(parsed)
                }
            }
        }

        if let text = message["content"] as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                actions.append(.reply(text: trimmed, speak: false))
            }
        }

        return actions
    }
}
