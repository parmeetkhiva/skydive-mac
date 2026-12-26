import Foundation

/// Events exchanged with the OpenAI Realtime API (`wss://api.openai.com/v1/realtime`).
public enum RealtimeServerEvent: Equatable, Sendable {
    case sessionCreated(sessionId: String)
    case speechStarted
    case speechStopped
    case userTranscriptCompleted(text: String)
    case assistantTranscriptDelta(delta: String)
    case assistantTranscriptDone(text: String)
    case audioDelta(base64PCM16: String)
    case toolCall(callId: String, name: String, argumentsJSON: String)
    case error(message: String)
    case unknown(type: String)
}

public enum RealtimeVoiceProtocol {
    /// Builds the initial `session.update` payload enabling server VAD, Whisper transcription,
    /// and Skydive computer-use tools over a single full-duplex WebSocket.
    public static func makeSessionUpdateJSON(
        instructions: String,
        voice: String = "alloy",
        enableTools: Bool = true
    ) throws -> String {
        var session: [String: Any] = [
            "modalities": ["text", "audio"],
            "instructions": instructions,
            "voice": voice,
            "input_audio_format": "pcm16",
            "output_audio_format": "pcm16",
            "input_audio_transcription": [
                "model": "whisper-1"
            ],
            "turn_detection": [
                "type": "server_vad",
                "threshold": 0.5,
                "prefix_padding_ms": 250,
                "silence_duration_ms": 420
            ]
        ]

        if enableTools {
            // Realtime API expects flattened tool definitions with `name`, `description`, `parameters`.
            let realtimeTools = AgentToolsSchema.openAIToolsJSON().compactMap { item -> [String: Any]? in
                guard let fn = item["function"] as? [String: Any] else { return nil }
                var flat: [String: Any] = ["type": "function"]
                for (k, v) in fn { flat[k] = v }
                return flat
            }
            session["tools"] = realtimeTools
            session["tool_choice"] = "auto"
        }

        let payload: [String: Any] = [
            "type": "session.update",
            "session": session
        ]
        return try serializeJSON(payload)
    }

    public static func makeAudioAppendJSON(base64PCM16: String) throws -> String {
        try serializeJSON([
            "type": "input_audio_buffer.append",
            "audio": base64PCM16
        ])
    }

    /// Injects a typed text message into the same active voice session (Skydive's unified voice+text flow).
    public static func makeTextInputJSON(text: String) throws -> String {
        try serializeJSON([
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [
                    ["type": "input_text", "text": text]
                ]
            ]
        ])
    }

    public static func makeResponseCreateJSON() throws -> String {
        try serializeJSON(["type": "response.create"])
    }

    /// Cancels an in-flight response immediately upon voice barge-in or Double-Escape halt.
    public static func makeResponseCancelJSON() throws -> String {
        try serializeJSON(["type": "response.cancel"])
    }

    public static func parseServerEvent(jsonString: String) -> RealtimeServerEvent {
        guard let data = jsonString.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = dict["type"] as? String else {
            return .unknown(type: "invalid_json")
        }

        switch type {
        case "session.created":
            let session = dict["session"] as? [String: Any]
            return .sessionCreated(sessionId: session?["id"] as? String ?? "")

        case "input_audio_buffer.speech_started":
            return .speechStarted

        case "input_audio_buffer.speech_stopped":
            return .speechStopped

        case "conversation.item.input_audio_transcription.completed":
            let transcript = dict["transcript"] as? String ?? ""
            return .userTranscriptCompleted(text: transcript.trimmingCharacters(in: .whitespacesAndNewlines))

        case "response.audio_transcript.delta", "response.text.delta":
            return .assistantTranscriptDelta(delta: dict["delta"] as? String ?? "")

        case "response.audio_transcript.done", "response.text.done":
            let text = (dict["transcript"] as? String) ?? (dict["text"] as? String) ?? ""
            return .assistantTranscriptDone(text: text)

        case "response.audio.delta":
            return .audioDelta(base64PCM16: dict["delta"] as? String ?? "")

        case "response.function_call_arguments.done":
            let callId = dict["call_id"] as? String ?? ""
            let name = dict["name"] as? String ?? ""
            let args = dict["arguments"] as? String ?? "{}"
            return .toolCall(callId: callId, name: name, argumentsJSON: args)

        case "error":
            let errObj = dict["error"] as? [String: Any]
            return .error(message: errObj?["message"] as? String ?? "Unknown Realtime API error")

        default:
            return .unknown(type: type)
        }
    }

    private static func serializeJSON(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [])
        return String(decoding: data, as: UTF8.self)
    }
}
