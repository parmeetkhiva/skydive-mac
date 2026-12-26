import Foundation

/// Normalized point on the active display (`0.0...1.0` along X and Y from top-left).
public struct NormalizedPoint: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
    }

    public static func fromPixels(x: Double, y: Double, width: Double, height: Double) -> NormalizedPoint {
        guard width > 0, height > 0 else { return NormalizedPoint(x: 0, y: 0) }
        return NormalizedPoint(x: x / width, y: y / height)
    }

    public func toScreenPoint(screenOriginX: Double = 0, screenOriginY: Double = 0, screenWidth: Double, screenHeight: Double) -> (x: Double, y: Double) {
        (
            x: screenOriginX + x * screenWidth,
            y: screenOriginY + y * screenHeight
        )
    }
}

public enum MouseButton: String, Codable, Equatable, Sendable {
    case left
    case right
    case center
}

/// Snapshot of the currently active macOS UI context passed alongside every screenshot
/// so Gemini / Local VLM knows the exact app, window title, and real Accessibility coordinates.
public struct DesktopUIContext: Sendable, Equatable {
    public struct ElementSummary: Sendable, Equatable {
        public let role: String
        public let label: String
        public let center: NormalizedPoint

        public init(role: String, label: String, center: NormalizedPoint) {
            self.role = role
            self.label = label
            self.center = center
        }
    }

    public let frontmostAppName: String
    public let windowTitle: String
    public let visibleElements: [ElementSummary]

    public init(frontmostAppName: String, windowTitle: String = "", visibleElements: [ElementSummary] = []) {
        self.frontmostAppName = frontmostAppName
        self.windowTitle = windowTitle
        self.visibleElements = visibleElements
    }

    public func formattedForPrompt() -> String {
        var lines: [String] = [
            "Frontmost App: \(frontmostAppName)\(windowTitle.isEmpty ? "" : " — Window: \"\(windowTitle)\"")"
        ]
        if !visibleElements.isEmpty {
            lines.append("Interactive macOS UI Elements (normalized [x, y] in 0.0...1.0):")
            for (idx, el) in visibleElements.prefix(40).enumerated() {
                lines.append(String(format: "  [%d] %@ \"%@\" at (%.3f, %.3f)", idx + 1, el.role, el.label, el.center.x, el.center.y))
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// Native macOS system-level operations executed offline.
public enum MacSystemCommand: Codable, Equatable, Sendable {
    case quitApp(name: String)
    case openURL(url: String)
    case openFolder(path: String)
    case setVolume(percent: Int)
    case adjustVolume(deltaPercent: Int)
    case setMuted(Bool)
    case toggleDarkMode(enable: Bool?)
    case mediaPlayPause
    case mediaNext
    case mediaPrevious
    case windowSnapLeft
    case windowSnapRight
    case windowMaximize
    case windowMinimize
    case windowClose
    case takeScreenshot
    case lockScreen
    case sleepMac
    case emptyTrash
    case openSystemSettings(pane: String?)
    case runShellCommand(command: String)

    public var summary: String {
        switch self {
        case .quitApp(let name): return "Quit \(name)"
        case .openURL(let url): return "Open \(url)"
        case .openFolder(let path): return "Open folder \(path)"
        case .setVolume(let pct): return "Set volume to \(pct)%"
        case .adjustVolume(let delta): return delta >= 0 ? "Volume up (+\(delta)%)" : "Volume down (\(delta)%)"
        case .setMuted(let m): return m ? "Mute audio" : "Unmute audio"
        case .toggleDarkMode(let enable):
            if let enable { return enable ? "Enable Dark Mode" : "Enable Light Mode" }
            return "Toggle Dark Mode"
        case .mediaPlayPause: return "Play / Pause media"
        case .mediaNext: return "Next track"
        case .mediaPrevious: return "Previous track"
        case .windowSnapLeft: return "Tile window left"
        case .windowSnapRight: return "Tile window right"
        case .windowMaximize: return "Maximize window"
        case .windowMinimize: return "Minimize window"
        case .windowClose: return "Close active window"
        case .takeScreenshot: return "Take screenshot to Desktop"
        case .lockScreen: return "Lock Mac screen"
        case .sleepMac: return "Put Mac to sleep"
        case .emptyTrash: return "Empty Trash"
        case .openSystemSettings(let pane): return "Open System Settings\(pane.map { " (\($0))" } ?? "")"
        case .runShellCommand(let cmd): return "Run command: \(cmd)"
        }
    }
}

/// On-screen visual guidance annotations drawn on top of macOS windows.
public enum ScreenAnnotationKind: Codable, Equatable, Sendable {
    case pointer(at: NormalizedPoint, label: String?)
    case highlightBox(x: Double, y: Double, width: Double, height: Double, label: String?)
    case arrow(from: NormalizedPoint, to: NormalizedPoint, label: String?)
    case note(at: NormalizedPoint, text: String)
}

public struct ScreenAnnotation: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let kind: ScreenAnnotationKind
    public let colorHex: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        kind: ScreenAnnotationKind,
        colorHex: String = "#38BDF8",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.colorHex = colorHex
        self.createdAt = createdAt
    }
}

/// Structured computer-use, autonomous loop control, system control, and visual guidance actions.
public enum ComputerAction: Codable, Equatable, Sendable {
    case moveMouse(point: NormalizedPoint)
    case click(point: NormalizedPoint, button: MouseButton, clickCount: Int, targetDescription: String?)
    case clickElementNamed(query: String, button: MouseButton, clickCount: Int)
    case highlightElementNamed(query: String, colorHex: String)
    case drag(from: NormalizedPoint, to: NormalizedPoint)
    case scroll(point: NormalizedPoint, deltaX: Int, deltaY: Int)
    case typeText(text: String, pressEnter: Bool)
    case hotkey(keys: [String], description: String?)
    case openApp(name: String)
    case systemCommand(MacSystemCommand)
    case wait(milliseconds: Int)
    case annotate(ScreenAnnotation)
    case clearAnnotations
    case reply(text: String, speak: Bool)
    /// Signals that the multi-step autonomous goal is verified complete on screen.
    case taskComplete(summary: String)
    /// Pauses the autonomous loop and asks the user for clarification, login, or choice.
    case askUser(question: String)

    public var summary: String {
        switch self {
        case .moveMouse(let p):
            return String(format: "Move cursor to (%.0f%%, %.0f%%)", p.x * 100, p.y * 100)
        case .click(let p, let button, let count, let desc):
            let clickWord = count == 2 ? "Double-click" : (button == .right ? "Right-click" : "Click")
            if let desc, !desc.isEmpty {
                return "\(clickWord) \"\(desc)\""
            }
            return String(format: "%@ at (%.0f%%, %.0f%%)", clickWord, p.x * 100, p.y * 100)
        case .clickElementNamed(let query, let button, let count):
            let clickWord = count == 2 ? "Double-click" : (button == .right ? "Right-click" : "Click")
            return "\(clickWord) \"\(query)\""
        case .highlightElementNamed(let query, _):
            return "Highlight \"\(query)\""
        case .drag:
            return "Drag across screen"
        case .scroll(_, let dx, let dy):
            return "Scroll (\(dx), \(dy))"
        case .typeText(let text, let enter):
            let preview = text.count > 36 ? String(text.prefix(36)) + "…" : text
            return enter ? "Type \"\(preview)\" + Return" : "Type \"\(preview)\""
        case .hotkey(let keys, let desc):
            let combo = keys.joined(separator: "+")
            return desc.map { "\($0) (\(combo))" } ?? "Shortcut \(combo)"
        case .openApp(let name):
            return "Open \(name)"
        case .systemCommand(let cmd):
            return cmd.summary
        case .wait(let ms):
            return "Wait \(ms)ms"
        case .annotate(let ann):
            switch ann.kind {
            case .pointer(_, let label): return "Point to \(label ?? "target")"
            case .highlightBox(_, _, _, _, let label): return "Highlight \(label ?? "region")"
            case .arrow(_, _, let label): return "Draw arrow\(label.map { ": \($0)" } ?? "")"
            case .note(_, let text): return "Pin note: \(text)"
            }
        case .clearAnnotations:
            return "Clear on-screen marks"
        case .reply(let text, _):
            return text
        case .taskComplete(let summary):
            return "Done: \(summary)"
        case .askUser(let question):
            return question
        }
    }

    public var isInputAction: Bool {
        switch self {
        case .moveMouse, .click, .clickElementNamed, .drag, .scroll, .typeText, .hotkey, .openApp, .systemCommand:
            return true
        case .highlightElementNamed, .wait, .annotate, .clearAnnotations, .reply, .taskComplete, .askUser:
            return false
        }
    }

    public var terminatesAutonomousLoop: Bool {
        switch self {
        case .taskComplete, .askUser:
            return true
        default:
            return false
        }
    }
}

/// Parses both JSON-string arguments (Ollama/OpenAI) and dictionary arguments (Google Gemini `functionCall.args`).
public enum ComputerActionParser {
    public static func parse(toolName: String, argumentsJSON: String, defaultColorHex: String = "#38BDF8") -> ComputerAction? {
        guard let data = argumentsJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return parse(toolName: toolName, arguments: dict, defaultColorHex: defaultColorHex)
    }

    public static func parse(toolName: String, arguments dict: [String: Any], defaultColorHex: String = "#38BDF8") -> ComputerAction? {
        func num(_ key: String, fallback: Double = 0) -> Double {
            if let d = dict[key] as? Double { return d }
            if let i = dict[key] as? Int { return Double(i) }
            if let n = dict[key] as? NSNumber { return n.doubleValue }
            if let s = dict[key] as? String, let d = Double(s) { return d }
            return fallback
        }

        func normPoint(xKey: String = "x", yKey: String = "y") -> NormalizedPoint {
            var x = num(xKey)
            var y = num(yKey)
            // Support 0...1 normalized, 0...1000 Gemini grid, or 1280x720 pixel coordinates seamlessly
            if x > 1.0 || y > 1.0 {
                if x <= 1000.0 && y <= 1000.0 && dict["screen_width"] == nil {
                    x /= 1000.0
                    y /= 1000.0
                } else {
                    let refW = num("screen_width", fallback: 1280)
                    let refH = num("screen_height", fallback: 720)
                    x /= max(refW, 1)
                    y /= max(refH, 1)
                }
            }
            return NormalizedPoint(x: x, y: y)
        }

        switch toolName {
        case "move_mouse":
            return .moveMouse(point: normPoint())

        case "click":
            let button = MouseButton(rawValue: (dict["button"] as? String ?? "left").lowercased()) ?? .left
            let count = Int(num("click_count", fallback: 1))
            let target = dict["target_description"] as? String
            return .click(point: normPoint(), button: button, clickCount: max(1, count), targetDescription: target)

        case "click_element":
            guard let query = dict["label"] as? String, !query.isEmpty else { return nil }
            let button = MouseButton(rawValue: (dict["button"] as? String ?? "left").lowercased()) ?? .left
            let count = Int(num("click_count", fallback: 1))
            return .clickElementNamed(query: query, button: button, clickCount: max(1, count))

        case "drag":
            let from = normPoint(xKey: "from_x", yKey: "from_y")
            let to = normPoint(xKey: "to_x", yKey: "to_y")
            return .drag(from: from, to: to)

        case "scroll":
            let dx = Int(num("delta_x", fallback: 0))
            let dy = Int(num("delta_y", fallback: -4))
            return .scroll(point: normPoint(xKey: "x", yKey: "y"), deltaX: dx, deltaY: dy)

        case "type_text":
            guard let text = dict["text"] as? String else { return nil }
            let pressEnter = dict["press_enter"] as? Bool ?? false
            return .typeText(text: text, pressEnter: pressEnter)

        case "press_hotkey":
            guard let keys = dict["keys"] as? [String], !keys.isEmpty else { return nil }
            return .hotkey(keys: keys, description: dict["description"] as? String)

        case "open_app":
            guard let name = dict["name"] as? String, !name.isEmpty else { return nil }
            return .openApp(name: name)

        case "open_url":
            guard let url = dict["url"] as? String, !url.isEmpty else { return nil }
            return .systemCommand(.openURL(url: url))

        case "run_shell":
            guard let cmd = dict["command"] as? String, !cmd.isEmpty else { return nil }
            return .systemCommand(.runShellCommand(command: cmd))

        case "wait":
            let ms = Int(num("milliseconds", fallback: 600))
            return .wait(milliseconds: max(100, min(ms, 10_000)))

        case "show_pointer":
            let color = dict["color_hex"] as? String ?? defaultColorHex
            let label = dict["label"] as? String
            return .annotate(ScreenAnnotation(kind: .pointer(at: normPoint(), label: label), colorHex: color))

        case "highlight_region":
            let color = dict["color_hex"] as? String ?? defaultColorHex
            var x = num("x"), y = num("y"), w = num("width", fallback: 0.15), h = num("height", fallback: 0.08)
            if x > 1.0 || y > 1.0 || w > 1.0 || h > 1.0 {
                let scaleW = (x <= 1000 && y <= 1000 && dict["screen_width"] == nil) ? 1000.0 : num("screen_width", fallback: 1280)
                let scaleH = (x <= 1000 && y <= 1000 && dict["screen_height"] == nil) ? 1000.0 : num("screen_height", fallback: 720)
                x /= scaleW; y /= scaleH; w /= scaleW; h /= scaleH
            }
            return .annotate(ScreenAnnotation(
                kind: .highlightBox(
                    x: min(max(x, 0), 1),
                    y: min(max(y, 0), 1),
                    width: min(max(w, 0.01), 1),
                    height: min(max(h, 0.01), 1),
                    label: dict["label"] as? String
                ),
                colorHex: color
            ))

        case "draw_arrow":
            let color = dict["color_hex"] as? String ?? defaultColorHex
            let from = normPoint(xKey: "from_x", yKey: "from_y")
            let to = normPoint(xKey: "to_x", yKey: "to_y")
            return .annotate(ScreenAnnotation(kind: .arrow(from: from, to: to, label: dict["label"] as? String), colorHex: color))

        case "pin_note":
            guard let text = dict["text"] as? String, !text.isEmpty else { return nil }
            let color = dict["color_hex"] as? String ?? defaultColorHex
            return .annotate(ScreenAnnotation(kind: .note(at: normPoint(), text: text), colorHex: color))

        case "clear_annotations":
            return .clearAnnotations

        case "reply_to_user":
            guard let text = dict["text"] as? String else { return nil }
            let speak = dict["speak"] as? Bool ?? false
            return .reply(text: text, speak: speak)

        case "task_complete":
            let summary = (dict["summary"] as? String) ?? "Task completed."
            return .taskComplete(summary: summary)

        case "ask_user":
            guard let q = dict["question"] as? String, !q.isEmpty else { return nil }
            return .askUser(question: q)

        default:
            return nil
        }
    }
}
