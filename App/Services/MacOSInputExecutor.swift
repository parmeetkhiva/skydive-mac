import AppKit
import CoreGraphics
import Foundation
import SkydiveCore

/// Executes native macOS cursor, click, drag, scroll, typing, shortcut, and app-launch actions
/// with smooth action-speed interpolation and synthetic event tagging for Hardware Priority.
@MainActor
final class MacOSInputExecutor {
    func execute(_ action: ComputerAction, speed: ActionSpeed) async throws {
        switch action {
        case .moveMouse(let point):
            try await smoothMove(to: screenPoint(from: point), durationMs: speed.cursorMoveDurationMs)

        case .click(let point, let button, let count, _):
            let dest = screenPoint(from: point)
            try await smoothMove(to: dest, durationMs: speed.cursorMoveDurationMs)
            try await performClick(at: dest, button: button, count: count)

        case .drag(let from, let to):
            let start = screenPoint(from: from)
            let end = screenPoint(from: to)
            try await smoothMove(to: start, durationMs: speed.cursorMoveDurationMs)
            postMouse(.leftMouseDown, at: start, button: .left)
            try await smoothDrag(from: start, to: end, durationMs: max(speed.cursorMoveDurationMs, 200))
            postMouse(.leftMouseUp, at: end, button: .left)

        case .scroll(let point, let dx, let dy):
            let dest = screenPoint(from: point)
            try await smoothMove(to: dest, durationMs: speed.cursorMoveDurationMs / 2)
            if let event = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .line,
                wheelCount: 2,
                wheel1: Int32(dy),
                wheel2: Int32(dx),
                wheel3: 0
            ) {
                event.setIntegerValueField(.eventSourceUserData, value: kSkydiveSyntheticEventTag)
                event.post(tap: .cghidEventTap)
            }

        case .typeText(let text, let pressEnter):
            try await typeUnicodeString(text, keyDelayMs: speed.keystrokeDelayMs)
            if pressEnter {
                postKey(keyCode: 36, flags: [])
            }

        case .hotkey(let keys, _):
            postHotkey(keys: keys)

        case .openApp(let name):
            try await openApplication(named: name)

        case .wait(let ms):
            try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)

        case .annotate, .clearAnnotations, .reply:
            break
        }

        if action.isInputAction {
            try await Task.sleep(nanoseconds: UInt64(speed.postActionSettleMs) * 1_000_000)
        }
    }

    private func screenPoint(from normalized: NormalizedPoint) -> CGPoint {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let mapped = normalized.toScreenPoint(
            screenOriginX: bounds.origin.x,
            screenOriginY: bounds.origin.y,
            screenWidth: bounds.size.width,
            screenHeight: bounds.size.height
        )
        return CGPoint(x: mapped.x, y: mapped.y)
    }

    private func smoothMove(to destination: CGPoint, durationMs: Int) async throws {
        let start = CGEvent(source: nil)?.location ?? destination
        let steps = max(4, durationMs / 16)
        let sleepNs = UInt64(max(durationMs / steps, 4)) * 1_000_000

        for step in 1...steps {
            try Task.checkCancellation()
            let t = Double(step) / Double(steps)
            // Ease-out cubic curve for natural cursor travel
            let eased = 1.0 - pow(1.0 - t, 3.0)
            let x = start.x + (destination.x - start.x) * eased
            let y = start.y + (destination.y - start.y) * eased
            postMouse(.mouseMoved, at: CGPoint(x: x, y: y), button: .left)
            try await Task.sleep(nanoseconds: sleepNs)
        }
    }

    private func smoothDrag(from start: CGPoint, to destination: CGPoint, durationMs: Int) async throws {
        let steps = max(8, durationMs / 16)
        let sleepNs = UInt64(max(durationMs / steps, 6)) * 1_000_000

        for step in 1...steps {
            try Task.checkCancellation()
            let t = Double(step) / Double(steps)
            let x = start.x + (destination.x - start.x) * t
            let y = start.y + (destination.y - start.y) * t
            postMouse(.leftMouseDragged, at: CGPoint(x: x, y: y), button: .left)
            try await Task.sleep(nanoseconds: sleepNs)
        }
    }

    private func performClick(at point: CGPoint, button: MouseButton, count: Int) async throws {
        let (downType, upType, cgButton): (CGEventType, CGEventType, CGMouseButton) = {
            switch button {
            case .left: return (.leftMouseDown, .leftMouseUp, .left)
            case .right: return (.rightMouseDown, .rightMouseUp, .right)
            case .center: return (.otherMouseDown, .otherMouseUp, .center)
            }
        }()

        for clickIdx in 1...max(1, count) {
            try Task.checkCancellation()
            if let down = CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: point, mouseButton: cgButton),
               let up = CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: point, mouseButton: cgButton) {
                down.setIntegerValueField(.mouseEventClickState, value: Int64(clickIdx))
                up.setIntegerValueField(.mouseEventClickState, value: Int64(clickIdx))
                down.setIntegerValueField(.eventSourceUserData, value: kSkydiveSyntheticEventTag)
                up.setIntegerValueField(.eventSourceUserData, value: kSkydiveSyntheticEventTag)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
            if clickIdx < count {
                try await Task.sleep(nanoseconds: 55_000_000)
            }
        }
    }

    private func postMouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            return
        }
        event.setIntegerValueField(.eventSourceUserData, value: kSkydiveSyntheticEventTag)
        event.post(tap: .cghidEventTap)
    }

    private func typeUnicodeString(_ text: String, keyDelayMs: Int) async throws {
        let sleepNs = UInt64(max(keyDelayMs, 2)) * 1_000_000
        for scalar in text.utf16 {
            try Task.checkCancellation()
            var codeUnit = scalar
            if let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &codeUnit)
                up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &codeUnit)
                down.setIntegerValueField(.eventSourceUserData, value: kSkydiveSyntheticEventTag)
                up.setIntegerValueField(.eventSourceUserData, value: kSkydiveSyntheticEventTag)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
            try await Task.sleep(nanoseconds: sleepNs)
        }
    }

    private func postHotkey(keys: [String]) {
        var flags: CGEventFlags = []
        var keyCode: CGKeyCode?

        for raw in keys {
            switch raw.lowercased() {
            case "cmd", "command", "⌘": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "opt", "option", "alt", "⌥": flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            default:
                if let mapped = Self.keyCodeMap[raw.lowercased()] {
                    keyCode = mapped
                }
            }
        }

        if let code = keyCode {
            postKey(keyCode: code, flags: flags)
        }
    }

    private func postKey(keyCode: CGKeyCode, flags: CGEventFlags) {
        if let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
           let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) {
            down.flags = flags
            up.flags = flags
            down.setIntegerValueField(.eventSourceUserData, value: kSkydiveSyntheticEventTag)
            up.setIntegerValueField(.eventSourceUserData, value: kSkydiveSyntheticEventTag)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    private func openApplication(named name: String) async throws {
        let workspace = NSWorkspace.shared
        let candidates = [
            "/Applications/\(name).app",
            "/System/Applications/\(name).app",
            "/System/Applications/Utilities/\(name).app"
        ]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            let url = URL(fileURLWithPath: path)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try await workspace.openApplication(at: url, configuration: config)
            return
        }

        // Fallback via macOS `open -a`
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", name]
        try process.run()
    }

    private static let keyCodeMap: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
        "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36,
        "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43,
        "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "left": 123, "right": 124, "down": 125, "up": 126
    ]
}
