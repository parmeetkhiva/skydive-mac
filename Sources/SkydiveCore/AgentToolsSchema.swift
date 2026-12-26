import Foundation

/// Builds the system prompt and OpenAI function-calling tool definitions for Skydive computer-use and visual guidance.
public enum AgentToolsSchema {
    public static func systemPrompt(
        mode: SkydiveMode,
        screenWidth: Int,
        screenHeight: Int,
        customInstructions: String
    ) -> String {
        let modeDirective: String
        switch mode {
        case .act:
            modeDirective = """
            You are operating in ACT mode: you may directly click, type, use macOS shortcuts, and open apps to complete the user's request, OR draw on-screen guidance when helpful. Prefer fast macOS keyboard shortcuts when reliable.
            """
        case .guide:
            modeDirective = """
            You are operating in GUIDE mode: DO NOT click or type on the user's behalf. Instead, use `show_pointer`, `highlight_region`, `draw_arrow`, `pin_note`, and `reply_to_user` to visually guide the user step by step on top of their screen.
            """
        }

        let customSection = customInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ""
            : "\nUser custom instructions (always respect these):\n\(customInstructions)\n"

        return """
        You are Skydive, a real-time voice- and text-driven macOS computer-use assistant.
        The user's current screen capture is \(screenWidth)x\(screenHeight).
        Use normalized coordinates in [0.0, 1.0] where (0, 0) is top-left and (1, 1) is bottom-right.
        \(modeDirective)
        Keep responses crisp and direct so on-screen text is fast to read while iterating.
        Before irreversible actions (deleting files, sending messages/emails, submitting payments), describe the target clearly in `target_description` so the user can review it.
        When the user asks to clear marks or notes, call `clear_annotations`.
        \(customSection)
        """
    }

    public static func openAIToolsJSON() -> [[String: Any]] {
        [
            tool(
                name: "click",
                description: "Click a UI element on screen using normalized coordinates (0.0 to 1.0).",
                properties: [
                    "x": ["type": "number", "description": "Normalized X coordinate (0.0 left to 1.0 right)"],
                    "y": ["type": "number", "description": "Normalized Y coordinate (0.0 top to 1.0 bottom)"],
                    "button": ["type": "string", "enum": ["left", "right", "center"]],
                    "click_count": ["type": "integer", "description": "1 for single click, 2 for double click"],
                    "target_description": ["type": "string", "description": "Visible label of the UI element being clicked"]
                ],
                required: ["x", "y"]
            ),
            tool(
                name: "move_mouse",
                description: "Move the cursor to normalized coordinates without clicking.",
                properties: [
                    "x": ["type": "number"],
                    "y": ["type": "number"]
                ],
                required: ["x", "y"]
            ),
            tool(
                name: "drag",
                description: "Drag from one normalized coordinate to another.",
                properties: [
                    "from_x": ["type": "number"],
                    "from_y": ["type": "number"],
                    "to_x": ["type": "number"],
                    "to_y": ["type": "number"]
                ],
                required: ["from_x", "from_y", "to_x", "to_y"]
            ),
            tool(
                name: "scroll",
                description: "Scroll at normalized coordinates.",
                properties: [
                    "x": ["type": "number"],
                    "y": ["type": "number"],
                    "delta_x": ["type": "integer"],
                    "delta_y": ["type": "integer", "description": "Negative scrolls down, positive scrolls up"]
                ],
                required: ["x", "y", "delta_y"]
            ),
            tool(
                name: "type_text",
                description: "Type text into the currently focused macOS field.",
                properties: [
                    "text": ["type": "string"],
                    "press_enter": ["type": "boolean"]
                ],
                required: ["text"]
            ),
            tool(
                name: "press_hotkey",
                description: "Press a macOS keyboard shortcut such as [\"cmd\", \"space\"] or [\"cmd\", \"c\"].",
                properties: [
                    "keys": ["type": "array", "items": ["type": "string"]],
                    "description": ["type": "string"]
                ],
                required: ["keys"]
            ),
            tool(
                name: "open_app",
                description: "Launch or focus a macOS application by name (e.g. Safari, Finder, Notes, Terminal).",
                properties: [
                    "name": ["type": "string"]
                ],
                required: ["name"]
            ),
            tool(
                name: "show_pointer",
                description: "Draw an on-screen pointer badge over a target UI element without clicking.",
                properties: [
                    "x": ["type": "number"],
                    "y": ["type": "number"],
                    "label": ["type": "string"],
                    "color_hex": ["type": "string", "description": "Optional hex color like #38BDF8 or #F59E0B"]
                ],
                required: ["x", "y"]
            ),
            tool(
                name: "highlight_region",
                description: "Draw a glowing rectangle around an on-screen area to guide the user.",
                properties: [
                    "x": ["type": "number"],
                    "y": ["type": "number"],
                    "width": ["type": "number"],
                    "height": ["type": "number"],
                    "label": ["type": "string"],
                    "color_hex": ["type": "string"]
                ],
                required: ["x", "y", "width", "height"]
            ),
            tool(
                name: "draw_arrow",
                description: "Draw an on-screen arrow from one coordinate to another.",
                properties: [
                    "from_x": ["type": "number"],
                    "from_y": ["type": "number"],
                    "to_x": ["type": "number"],
                    "to_y": ["type": "number"],
                    "label": ["type": "string"],
                    "color_hex": ["type": "string"]
                ],
                required: ["from_x", "from_y", "to_x", "to_y"]
            ),
            tool(
                name: "pin_note",
                description: "Pin a floating dismissible note on top of the screen.",
                properties: [
                    "x": ["type": "number"],
                    "y": ["type": "number"],
                    "text": ["type": "string"],
                    "color_hex": ["type": "string"]
                ],
                required: ["x", "y", "text"]
            ),
            tool(
                name: "clear_annotations",
                description: "Clear all pointers, highlights, arrows, and notes drawn on screen.",
                properties: [:],
                required: []
            ),
            tool(
                name: "reply_to_user",
                description: "Send a concise on-screen text reply (and optionally speak it aloud).",
                properties: [
                    "text": ["type": "string"],
                    "speak": ["type": "boolean"]
                ],
                required: ["text"]
            )
        ]
    }

    private static func tool(
        name: String,
        description: String,
        properties: [String: Any],
        required: [String]
    ) -> [String: Any] {
        [
            "type": "function",
            "function": [
                "name": name,
                "description": description,
                "parameters": [
                    "type": "object",
                    "properties": properties,
                    "required": required
                ]
            ]
        ]
    }
}
