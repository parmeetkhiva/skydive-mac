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
    case missingAPIKey
    case invalidEndpoint(String)
    case httpError(statusCode: Int, body: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "No API key configured. Open Settings (⌘,) to add your OpenAI API key, or switch to Local Interactive Demo mode."
        case .invalidEndpoint(let url):
            return "Invalid API endpoint URL: \(url)"
        case .httpError(let code, let body):
            return "API returned HTTP \(code): \(body.prefix(240))"
        case .invalidResponse:
            return "Model returned an unexpected response payload."
        }
    }
}

/// OpenAI / OpenAI-compatible Vision + Tool-Calling planner (works with OpenAI GPT-4.1/4o and local VLM servers like Skydive-Neo / vLLM).
public struct OpenAIVisionPlanner: ComputerUsePlanner {
    public init() {}

    public func planActions(
        userRequest: String,
        history: [SessionMessage],
        latestFrame: ScreenFrame?,
        mode: SkydiveMode,
        settings: SkydiveSettings,
        apiKey: String?
    ) async throws -> [ComputerAction] {
        if settings.provider == .openAI {
            guard let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                throw PlannerError.missingAPIKey
            }
        }

        let base = settings.apiBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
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

        // Include concise recent session context for mid-task steering continuity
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
                    "url": "data:image/jpeg;base64,\(b64)",
                    "detail": settings.modelSpeed == .fastest ? "low" : "high"
                ]
            ])
        }
        messages.append(["role": "user", "content": userContent])

        let body: [String: Any] = [
            "model": settings.activeVisionModel,
            "messages": messages,
            "tools": AgentToolsSchema.openAIToolsJSON(),
            "tool_choice": "auto",
            "temperature": 0.2
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PlannerError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let errText = String(decoding: data, as: UTF8.self)
            throw PlannerError.httpError(statusCode: http.statusCode, body: errText)
        }

        return try Self.parseChatCompletionResponse(data: data, defaultColorHex: settings.defaultAnnotationColorHex)
    }

    /// Parses OpenAI `chat/completions` JSON response into `ComputerAction` steps (tested on Linux & macOS).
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

/// Interactive zero-config local demo backend so users can immediately test Skydive's HUD,
/// on-screen pointers/arrows/notes, app launching, and destructive-action confirmation prompts.
public struct DemoComputerUsePlanner: ComputerUsePlanner {
    public init() {}

    public func planActions(
        userRequest: String,
        history: [SessionMessage],
        latestFrame: ScreenFrame?,
        mode: SkydiveMode,
        settings: SkydiveSettings,
        apiKey: String?
    ) async throws -> [ComputerAction] {
        let lower = userRequest.lowercased()
        let color = extractColorHex(from: lower) ?? settings.defaultAnnotationColorHex

        if lower.contains("delete") || lower.contains("trash") || lower.contains("send email") {
            return [
                .click(
                    point: NormalizedPoint(x: 0.52, y: 0.48),
                    button: .left,
                    clickCount: 1,
                    targetDescription: lower.contains("send") ? "Send Message" : "Delete Permanently"
                ),
                .reply(text: "Done — confirmed high-impact action.", speak: settings.speakResponses)
            ]
        }

        if lower.contains("note") || lower.contains("sticky") {
            return [
                .annotate(ScreenAnnotation(
                    kind: .note(at: NormalizedPoint(x: 0.68, y: 0.24), text: "Skydive Note: \(userRequest)"),
                    colorHex: color
                )),
                .reply(text: "Pinned an on-screen note. Click its × or say \"clear marks\" to dismiss.", speak: settings.speakResponses)
            ]
        }

        if lower.contains("guide") || lower.contains("point") || lower.contains("show me") || mode == .guide {
            return [
                .annotate(ScreenAnnotation(
                    kind: .highlightBox(x: 0.14, y: 0.16, width: 0.26, height: 0.14, label: "Step 1: Primary Control"),
                    colorHex: color
                )),
                .annotate(ScreenAnnotation(
                    kind: .arrow(
                        from: NormalizedPoint(x: 0.48, y: 0.36),
                        to: NormalizedPoint(x: 0.27, y: 0.23),
                        label: "Click here"
                    ),
                    colorHex: color
                )),
                .annotate(ScreenAnnotation(
                    kind: .pointer(at: NormalizedPoint(x: 0.27, y: 0.23), label: "Target"),
                    colorHex: color
                )),
                .reply(text: "Highlighted the target on screen. Say \"clear marks\" anytime.", speak: settings.speakResponses)
            ]
        }

        if lower.contains("open ") {
            let appName = userRequest
                .replacingOccurrences(of: "open ", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !appName.isEmpty {
                return [
                    .openApp(name: appName),
                    .reply(text: "Opened \(appName).", speak: settings.speakResponses)
                ]
            }
        }

        return [
            .annotate(ScreenAnnotation(
                kind: .pointer(at: NormalizedPoint(x: 0.5, y: 0.42), label: "Skydive Ready"),
                colorHex: color
            )),
            .reply(
                text: "Demo mode active. Try \"guide me\", \"pin a yellow note\", \"open Notes\", or \"delete file\" (to test guardrails) — or add an OpenAI API key in Settings (⌘,).",
                speak: settings.speakResponses
            )
        ]
    }

    private func extractColorHex(from text: String) -> String? {
        if text.contains("yellow") || text.contains("amber") { return "#F59E0B" }
        if text.contains("green") || text.contains("emerald") { return "#10B981" }
        if text.contains("red") || text.contains("coral") { return "#EF4444" }
        if text.contains("purple") || text.contains("violet") { return "#A855F7" }
        if text.contains("pink") { return "#EC4899" }
        return nil
    }
}
