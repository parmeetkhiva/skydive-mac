import Foundation

/// Builds the autonomous multi-step system prompt and tool schemas for BOTH Google Gemini (`functionDeclarations`)
/// and OpenAI-compatible Local VLMs (Ollama / LM Studio).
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
            You are operating in AUTONOMOUS ACT mode inside a closed Observe -> Act -> Re-observe loop on macOS.
            You can see the live desktop screenshot AND a list of real macOS Accessibility UI elements with exact coordinates.
            Break complex requests into small, reliable steps (1 to 3 closely coupled actions per turn, then wait to observe the updated screen).
            - Prefer `click` with exact normalized coordinates (0.0 to 1.0) from the screenshot or Accessibility list, OR `click_element` by visible button label.
            - Use `open_app`, `open_url`, `press_hotkey` (macOS Cmd shortcuts like ["cmd","l"], ["cmd","n"], ["cmd","t"], ["cmd","s"]), `type_text`, `drag`, and `scroll` to drive any app effortlessly.
            - If a page or app is still loading, call `wait(milliseconds: 800)` so you get a fresh screenshot next turn.
            - When you have VISUALLY VERIFIED on the screenshot that the user's goal is fully finished, call `task_complete(summary: "...")`.
            - If you need a password, 2FA code, login, or user decision, call `ask_user(question: "...")`.
            """
        case .guide:
            modeDirective = """
            You are operating in GUIDE mode: DO NOT click or type on the user's behalf.
            Use `show_pointer`, `highlight_region`, `draw_arrow`, `pin_note`, and `task_complete` to visually guide the user on screen.
            """
        }

        let customSection = customInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ""
            : "\nUser custom instructions (always follow):\n\(customInstructions)\n"

        return """
        You are Skydive, an autonomous macOS computer-use agent controlling mouse, keyboard, and apps.
        The current screenshot resolution is \(screenWidth)x\(screenHeight).
        Coordinate system: normalized floats in [0.0, 1.0] where (0.0, 0.0) is top-left and (1.0, 1.0) is bottom-right.
        \(modeDirective)
        Before irreversible actions (deleting files, sending messages/emails, submitting payments), include an explicit `target_description` so Skydive's safety guardrail pauses for user review.
        \(customSection)
        """
    }

    /// Standard OpenAI-compatible tool list (for Ollama / LM Studio).
    public static func openAIToolsJSON() -> [[String: Any]] {
        rawFunctionSpecs().map { spec in
            [
                "type": "function",
                "function": spec
            ]
        }
    }

    /// Native Google Gemini `tools: [{ functionDeclarations: [...] }]` payload.
    public static func geminiToolsJSON() -> [[String: Any]] {
        let declarations = rawFunctionSpecs().map { spec -> [String: Any] in
            var decl = spec
            if let params = spec["parameters"] as? [String: Any] {
                decl["parameters"] = convertSchemaToGeminiTypes(params)
            }
            return decl
        }
        return [
            ["functionDeclarations": declarations]
        ]
    }

    private static func convertSchemaToGeminiTypes(_ node: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in node {
            if key == "type", let t = value as? String {
                out[key] = t.uppercased()
            } else if key == "properties", let props = value as? [String: Any] {
                var convertedProps: [String: Any] = [:]
                for (pKey, pVal) in props {
                    if let pDict = pVal as? [String: Any] {
                        convertedProps[pKey] = convertSchemaToGeminiTypes(pDict)
                    } else {
                        convertedProps[pKey] = pVal
                    }
                }
                out[key] = convertedProps
            } else if key == "items", let itemDict = value as? [String: Any] {
                out[key] = convertSchemaToGeminiTypes(itemDict)
            } else {
                out[key] = value
            }
        }
        return out
    }

    private static func rawFunctionSpecs() -> [[String: Any]] {
        [
            spec(
                name: "click",
                description: "Move mouse cursor and click at normalized screen coordinates (0.0...1.0).",
                properties: [
                    "x": ["type": "number", "description": "Normalized X (0.0 left to 1.0 right)"],
                    "y": ["type": "number", "description": "Normalized Y (0.0 top to 1.0 bottom)"],
                    "button": ["type": "string", "enum": ["left", "right", "center"]],
                    "click_count": ["type": "integer", "description": "1 for single click, 2 for double click"],
                    "target_description": ["type": "string", "description": "Visible label of what is being clicked"]
                ],
                required: ["x", "y"]
            ),
            spec(
                name: "click_element",
                description: "Locate a visible macOS button, menu, tab, or text by label via Accessibility/OCR and click it.",
                properties: [
                    "label": ["type": "string", "description": "Exact or partial visible text of the UI element"],
                    "button": ["type": "string", "enum": ["left", "right", "center"]],
                    "click_count": ["type": "integer"]
                ],
                required: ["label"]
            ),
            spec(
                name: "move_mouse",
                description: "Hover the mouse cursor at normalized coordinates without clicking.",
                properties: [
                    "x": ["type": "number"],
                    "y": ["type": "number"]
                ],
                required: ["x", "y"]
            ),
            spec(
                name: "drag",
                description: "Click and drag from (from_x, from_y) to (to_x, to_y) in normalized coordinates.",
                properties: [
                    "from_x": ["type": "number"],
                    "from_y": ["type": "number"],
                    "to_x": ["type": "number"],
                    "to_y": ["type": "number"]
                ],
                required: ["from_x", "from_y", "to_x", "to_y"]
            ),
            spec(
                name: "scroll",
                description: "Scroll at normalized coordinates (negative delta_y scrolls down, positive scrolls up).",
                properties: [
                    "x": ["type": "number"],
                    "y": ["type": "number"],
                    "delta_x": ["type": "integer"],
                    "delta_y": ["type": "integer"]
                ],
                required: ["x", "y", "delta_y"]
            ),
            spec(
                name: "type_text",
                description: "Type text (supports newlines) into the currently focused macOS input field.",
                properties: [
                    "text": ["type": "string"],
                    "press_enter": ["type": "boolean"]
                ],
                required: ["text"]
            ),
            spec(
                name: "press_hotkey",
                description: "Press a macOS keyboard shortcut such as [\"cmd\", \"n\"], [\"cmd\", \"l\"], [\"cmd\", \"c\"], [\"return\"].",
                properties: [
                    "keys": ["type": "array", "items": ["type": "string"]],
                    "description": ["type": "string"]
                ],
                required: ["keys"]
            ),
            spec(
                name: "open_app",
                description: "Open or bring to front a macOS app (e.g. Safari, Google Chrome, Notes, Finder, Mail, Terminal, Calendar, Music).",
                properties: [
                    "name": ["type": "string"]
                ],
                required: ["name"]
            ),
            spec(
                name: "open_url",
                description: "Open a URL directly in the user's default macOS browser.",
                properties: [
                    "url": ["type": "string"]
                ],
                required: ["url"]
            ),
            spec(
                name: "run_shell",
                description: "Run a macOS zsh shell command when faster or more reliable than clicking.",
                properties: [
                    "command": ["type": "string"]
                ],
                required: ["command"]
            ),
            spec(
                name: "wait",
                description: "Pause briefly so a page, app, or animation finishes loading before re-observing.",
                properties: [
                    "milliseconds": ["type": "integer"]
                ],
                required: ["milliseconds"]
            ),
            spec(
                name: "show_pointer",
                description: "Draw an on-screen pointer marker over a target element.",
                properties: [
                    "x": ["type": "number"],
                    "y": ["type": "number"],
                    "label": ["type": "string"],
                    "color_hex": ["type": "string"]
                ],
                required: ["x", "y"]
            ),
            spec(
                name: "highlight_region",
                description: "Draw a glowing rectangle around a screen area.",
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
            spec(
                name: "pin_note",
                description: "Pin a note overlay on screen.",
                properties: [
                    "x": ["type": "number"],
                    "y": ["type": "number"],
                    "text": ["type": "string"],
                    "color_hex": ["type": "string"]
                ],
                required: ["x", "y", "text"]
            ),
            spec(
                name: "clear_annotations",
                description: "Clear all on-screen pointers, highlights, and notes.",
                properties: [:],
                required: []
            ),
            spec(
                name: "task_complete",
                description: "Call this once you have visually verified on the screenshot that the user's goal is completely finished.",
                properties: [
                    "summary": ["type": "string", "description": "Short 1-sentence summary of what was accomplished"]
                ],
                required: ["summary"]
            ),
            spec(
                name: "ask_user",
                description: "Pause and ask the user a question when login, 2FA, or a choice is needed.",
                properties: [
                    "question": ["type": "string"]
                ],
                required: ["question"]
            )
        ]
    }

    private static func spec(
        name: String,
        description: String,
        properties: [String: Any],
        required: [String]
    ) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "parameters": [
                "type": "object",
                "properties": properties,
                "required": required
            ]
        ]
    }
}
