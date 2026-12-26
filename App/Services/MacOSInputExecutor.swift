import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SkydiveCore

/// Result feedback returned after executing a macOS action (e.g. shell output or AX/OCR match info).
struct ActionExecutionOutcome: Sendable {
    let feedbackMessage: String?
    let producedAnnotation: ScreenAnnotation?
}

/// Executes native macOS cursor, click, drag, scroll, typing, shortcut, app-launch, window-management,
/// system-control, and offline AX/OCR target clicks completely offline.
@MainActor
final class MacOSInputExecutor {
    private let screenLocator = OfflineScreenLocator()

    func execute(_ action: ComputerAction, speed: ActionSpeed, latestFrame: ScreenFrame?) async throws -> ActionExecutionOutcome {
        var outcome = ActionExecutionOutcome(feedbackMessage: nil, producedAnnotation: nil)

        switch action {
        case .moveMouse(let point):
            try await smoothMove(to: screenPoint(from: point), durationMs: speed.cursorMoveDurationMs)

        case .click(let point, let button, let count, _):
            let dest = screenPoint(from: point)
            try await smoothMove(to: dest, durationMs: speed.cursorMoveDurationMs)
            try await performClick(at: dest, button: button, count: count)

        case .clickElementNamed(let query, let button, let count):
            if let hit = await screenLocator.locate(query: query, latestFrame: latestFrame) {
                let dest = screenPoint(from: hit.center)
                try await smoothMove(to: dest, durationMs: speed.cursorMoveDurationMs)
                try await performClick(at: dest, button: button, count: count)
                outcome = ActionExecutionOutcome(
                    feedbackMessage: "Clicked \"\(hit.label)\" via \(hit.source).",
                    producedAnnotation: nil
                )
            } else {
                outcome = ActionExecutionOutcome(
                    feedbackMessage: "Could not locate \"\(query)\" on screen. Make sure Screen Recording & Accessibility permissions are granted.",
                    producedAnnotation: nil
                )
            }

        case .highlightElementNamed(let query, let colorHex):
            if let hit = await screenLocator.locate(query: query, latestFrame: latestFrame) {
                let box = ScreenAnnotation(
                    kind: .highlightBox(
                        x: hit.normalizedX,
                        y: hit.normalizedY,
                        width: hit.normalizedWidth,
                        height: hit.normalizedHeight,
                        label: hit.label
                    ),
                    colorHex: colorHex
                )
                outcome = ActionExecutionOutcome(
                    feedbackMessage: "Located \"\(hit.label)\" via \(hit.source).",
                    producedAnnotation: box
                )
            } else {
                outcome = ActionExecutionOutcome(
                    feedbackMessage: "Could not find \"\(query)\" on the current screen.",
                    producedAnnotation: nil
                )
            }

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

        case .systemCommand(let cmd):
            let msg = try await executeSystemCommand(cmd)
            outcome = ActionExecutionOutcome(feedbackMessage: msg, producedAnnotation: nil)

        case .wait(let ms):
            try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)

        case .annotate, .clearAnnotations, .reply, .taskComplete, .askUser:
            break
        }

        if action.isInputAction {
            try await Task.sleep(nanoseconds: UInt64(speed.postActionSettleMs) * 1_000_000)
        }
        return outcome
    }

    func captureDesktopUIContext() -> DesktopUIContext {
        screenLocator.captureDesktopUIContext()
    }

    // MARK: - Full macOS System Control (100% Offline)

    private func executeSystemCommand(_ command: MacSystemCommand) async throws -> String? {
        switch command {
        case .quitApp(let name):
            if name.lowercased() == "skydive" {
                NSApplication.shared.terminate(nil)
                return nil
            }
            let running = NSWorkspace.shared.runningApplications.first {
                ($0.localizedName ?? "").lowercased() == name.lowercased()
            }
            if let app = running {
                app.terminate()
                return "Quit \(name)."
            }
            _ = runAppleScript("tell application \"\(escapeAppleScript(name))\" to quit")
            return "Sent quit to \(name)."

        case .openURL(let urlString):
            if let url = URL(string: urlString) {
                NSWorkspace.shared.open(url)
                return "Opened \(urlString)."
            }
            return "Invalid URL: \(urlString)"

        case .openFolder(let path):
            let expanded = (path as NSString).expandingTildeInPath
            NSWorkspace.shared.open(URL(fileURLWithPath: expanded))
            return "Opened \(path)."

        case .setVolume(let percent):
            let clamped = min(max(percent, 0), 100)
            _ = runAppleScript("set volume output volume \(clamped)")
            return "Volume set to \(clamped)%."

        case .adjustVolume(let delta):
            let script = """
            set cur to output volume of (get volume settings)
            set nextVol to cur + (\(delta))
            if nextVol > 100 then set nextVol to 100
            if nextVol < 0 then set nextVol to 0
            set volume output volume nextVol
            return nextVol
            """
            let res = runAppleScript(script)
            return res.map { "Volume set to \($0)%." } ?? "Adjusted volume."

        case .setMuted(let muted):
            _ = runAppleScript("set volume output muted \(muted ? "true" : "false")")
            return muted ? "Audio muted." : "Audio unmuted."

        case .toggleDarkMode(let enable):
            let expr = enable.map { $0 ? "true" : "false" } ?? "not dark mode"
            _ = runAppleScript("tell application \"System Events\" to tell appearance preferences to set dark mode to \(expr)")
            return "Updated macOS appearance."

        case .mediaPlayPause:
            postMediaKey(keyType: 16) // NX_KEYTYPE_PLAY
            return "Toggled playback."

        case .mediaNext:
            postMediaKey(keyType: 17) // NX_KEYTYPE_NEXT
            return "Skipped to next track."

        case .mediaPrevious:
            postMediaKey(keyType: 18) // NX_KEYTYPE_PREVIOUS
            return "Returned to previous track."

        case .windowSnapLeft:
            resizeFrontmostWindow(region: .leftHalf)
            return "Snapped window left."

        case .windowSnapRight:
            resizeFrontmostWindow(region: .rightHalf)
            return "Snapped window right."

        case .windowMaximize:
            resizeFrontmostWindow(region: .full)
            return "Maximized window."

        case .windowMinimize:
            postHotkey(keys: ["cmd", "m"])
            return "Minimized window."

        case .windowClose:
            postHotkey(keys: ["cmd", "w"])
            return "Closed window."

        case .takeScreenshot:
            let desktop = (NSHomeDirectory() as NSString).appendingPathComponent("Desktop")
            let stamp = Int(Date().timeIntervalSince1970)
            let path = (desktop as NSString).appendingPathComponent("Skydive-Screenshot-\(stamp).png")
            _ = try await runProcess("/usr/sbin/screencapture", arguments: ["-x", path])
            return "Saved screenshot to Desktop."

        case .lockScreen:
            postHotkey(keys: ["ctrl", "cmd", "q"])
            return "Locked screen."

        case .sleepMac:
            _ = try await runProcess("/usr/bin/pmset", arguments: ["sleepnow"])
            return "Putting Mac to sleep."

        case .emptyTrash:
            _ = runAppleScript("tell application \"Finder\" to empty trash")
            return "Emptied Trash."

        case .openSystemSettings(let pane):
            let urlStr = pane.map { "x-apple.systempreferences:\($0)" } ?? "x-apple.systempreferences:"
            if let url = URL(string: urlStr) {
                NSWorkspace.shared.open(url)
            }
            return "Opened System Settings."

        case .runShellCommand(let command):
            let output = try await runProcess("/bin/zsh", arguments: ["-lc", command])
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Command completed."
            }
            return trimmed.count > 260 ? String(trimmed.prefix(260)) + "…" : trimmed
        }
    }

    private enum WindowRegion {
        case leftHalf, rightHalf, full
    }

    private func resizeFrontmostWindow(region: WindowRegion) {
        guard AXIsProcessTrusted(),
              let frontApp = NSWorkspace.shared.frontmostApplication,
              let visible = NSScreen.main?.visibleFrame,
              let full = NSScreen.main?.frame else {
            return
        }

        let appElem = AXUIElementCreateApplication(frontApp.processIdentifier)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let window = winRef else {
            return
        }
        let axWindow = window as! AXUIElement

        // Convert AppKit bottom-left visibleFrame to Accessibility top-left coordinates
        let topY = full.height - visible.maxY
        let targetRect: CGRect
        switch region {
        case .leftHalf:
            targetRect = CGRect(x: visible.minX, y: topY, width: visible.width / 2, height: visible.height)
        case .rightHalf:
            targetRect = CGRect(x: visible.minX + visible.width / 2, y: topY, width: visible.width / 2, height: visible.height)
        case .full:
            targetRect = CGRect(x: visible.minX, y: topY, width: visible.width, height: visible.height)
        }

        var origin = targetRect.origin
        var size = targetRect.size
        if let posVal = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(axWindow, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(axWindow, kAXSizeAttribute as CFString, sizeVal)
        }
    }

    private func postMediaKey(keyType: Int32) {
        func post(down: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = Int((keyType << 16) | ((down ? 0xa : 0xb) << 8))
            if let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )?.cgEvent {
                event.setIntegerValueField(.eventSourceUserData, value: kSkydiveSyntheticEventTag)
                event.post(tap: .cghidEventTap)
            }
        }
        post(down: true)
        post(down: false)
    }

    private func runAppleScript(_ source: String) -> String? {
        var errorDict: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return nil }
        let result = script.executeAndReturnError(&errorDict)
        return result.stringValue
    }

    private func escapeAppleScript(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func runProcess(_ executable: String, arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = pipe
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    continuation.resume(returning: String(decoding: data, as: UTF8.self))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Pointer & Keyboard Synthesis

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
        for char in text {
            try Task.checkCancellation()
            if char == "\n" {
                postKey(keyCode: 36, flags: [])
                try await Task.sleep(nanoseconds: sleepNs)
                continue
            }
            if char == "\t" {
                postKey(keyCode: 48, flags: [])
                try await Task.sleep(nanoseconds: sleepNs)
                continue
            }
            for scalar in String(char).utf16 {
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
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
        "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "home": 115, "pageup": 116, "forwarddelete": 117, "end": 119, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126
    ]
}
