import Foundation

/// 100% offline natural-language macOS command planner.
/// Parses single or chained voice/text instructions (e.g. "open Safari then go to apple.com",
/// "click Export", "volume 40%", "dark mode", "snap window left", "type hello and press enter")
/// into native macOS actions with zero internet or external API calls.
public struct OfflineMacCommandPlanner: ComputerUsePlanner {
    public init() {}

    public func planActions(
        userRequest: String,
        history: [SessionMessage],
        latestFrame: ScreenFrame?,
        mode: SkydiveMode,
        settings: SkydiveSettings,
        apiKey: String?
    ) async throws -> [ComputerAction] {
        let clauses = splitChainedClauses(userRequest)
        var actions: [ComputerAction] = []

        for clause in clauses {
            let parsed = parseSingleClause(clause, mode: mode, settings: settings)
            actions.append(contentsOf: parsed)
            if clauses.count > 1 {
                actions.append(.wait(milliseconds: 350))
            }
        }

        if let last = actions.last, case .wait = last {
            actions.removeLast()
        }

        if actions.isEmpty {
            return [
                .reply(
                    text: "Offline engine ready. Try: \"open Safari\", \"click <button name>\", \"type <text>\", \"volume 50%\", \"dark mode\", \"snap left\", \"scroll down\", \"take screenshot\", or \"run <command>\".",
                    speak: settings.speakResponses
                )
            ]
        }

        return actions
    }

    private func splitChainedClauses(_ input: String) -> [String] {
        // Preserve quoted strings or `type ...` / `run ...` commands cleanly; split on `;` or ` and then ` or ` then `
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("run ") || lower.hasPrefix("shell ") || lower.hasPrefix("terminal ") {
            return [trimmed]
        }

        let normalized = trimmed
            .replacingOccurrences(of: " and then ", with: " ; ", options: .caseInsensitive)
            .replacingOccurrences(of: " then ", with: " ; ", options: .caseInsensitive)

        return normalized
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func parseSingleClause(_ raw: String, mode: SkydiveMode, settings: SkydiveSettings) -> [ComputerAction] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        let color = extractColorHex(from: lower) ?? settings.defaultAnnotationColorHex

        // 1. Visual annotations & guidance
        if lower == "clear marks" || lower == "clear annotations" || lower == "clear notes" || lower == "clear screen" {
            return [.clearAnnotations, .reply(text: "Cleared on-screen marks.", speak: settings.speakResponses)]
        }

        if let noteText = matchPrefix(text, prefixes: ["pin note ", "pin a note ", "pin a yellow note ", "pin a green note ", "pin a red note ", "pin a blue note ", "note "]) {
            return [
                .annotate(ScreenAnnotation(kind: .note(at: NormalizedPoint(x: 0.72, y: 0.22), text: noteText), colorHex: color)),
                .reply(text: "Pinned note on screen.", speak: settings.speakResponses)
            ]
        }

        if let target = matchPrefix(text, prefixes: ["point to ", "highlight ", "show me ", "where is ", "find button ", "guide me to "]) {
            return [
                .highlightElementNamed(query: target, colorHex: color),
                .reply(text: "Highlighting \"\(target)\" on screen.", speak: settings.speakResponses)
            ]
        }

        // 2. Semantic on-screen clicking via Accessibility Tree + Apple Vision OCR
        if let target = matchPrefix(text, prefixes: ["double click ", "double-click "]) {
            return mode == .guide
                ? [.highlightElementNamed(query: target, colorHex: color)]
                : [.clickElementNamed(query: target, button: .left, clickCount: 2)]
        }
        if let target = matchPrefix(text, prefixes: ["right click ", "right-click ", "secondary click "]) {
            return mode == .guide
                ? [.highlightElementNamed(query: target, colorHex: color)]
                : [.clickElementNamed(query: target, button: .right, clickCount: 1)]
        }
        if let target = matchPrefix(text, prefixes: ["click on ", "click ", "tap ", "press button "]) {
            return mode == .guide
                ? [.highlightElementNamed(query: target, colorHex: color)]
                : [.clickElementNamed(query: target, button: .left, clickCount: 1)]
        }

        // 3. System controls (Volume, Dark Mode, Media, Sleep, Lock, Screenshot, Trash, Settings)
        if lower == "mute" || lower == "mute audio" || lower == "mute volume" || lower == "mute sound" {
            return [.systemCommand(.setMuted(true)), .reply(text: "Muted audio.", speak: settings.speakResponses)]
        }
        if lower == "unmute" || lower == "unmute audio" || lower == "unmute volume" || lower == "unmute sound" {
            return [.systemCommand(.setMuted(false)), .reply(text: "Unmuted audio.", speak: settings.speakResponses)]
        }
        if lower.contains("volume") {
            if let pct = extractFirstInteger(from: lower) {
                let clamped = min(max(pct, 0), 100)
                return [.systemCommand(.setVolume(percent: clamped)), .reply(text: "Volume set to \(clamped)%.", speak: settings.speakResponses)]
            }
            if lower.contains("up") || lower.contains("louder") || lower.contains("increase") || lower.contains("raise") {
                return [.systemCommand(.adjustVolume(deltaPercent: 15)), .reply(text: "Turned volume up.", speak: settings.speakResponses)]
            }
            if lower.contains("down") || lower.contains("quieter") || lower.contains("lower") || lower.contains("decrease") {
                return [.systemCommand(.adjustVolume(deltaPercent: -15)), .reply(text: "Turned volume down.", speak: settings.speakResponses)]
            }
        }

        if lower.contains("dark mode") {
            let enable: Bool? = lower.contains("toggle") ? nil : (lower.contains("off") || lower.contains("disable") ? false : true)
            return [.systemCommand(.toggleDarkMode(enable: enable)), .reply(text: "Updated appearance.", speak: settings.speakResponses)]
        }
        if lower.contains("light mode") {
            return [.systemCommand(.toggleDarkMode(enable: false)), .reply(text: "Switched to Light Mode.", speak: settings.speakResponses)]
        }

        if lower == "play" || lower == "pause" || lower == "play pause" || lower == "play music" || lower == "pause music" {
            return [.systemCommand(.mediaPlayPause)]
        }
        if lower == "next track" || lower == "next song" || lower == "skip track" || lower == "skip song" {
            return [.systemCommand(.mediaNext)]
        }
        if lower == "previous track" || lower == "previous song" || lower == "last song" {
            return [.systemCommand(.mediaPrevious)]
        }

        if lower.contains("screenshot") || lower.contains("screen shot") {
            return [.systemCommand(.takeScreenshot), .reply(text: "Saved screenshot to Desktop.", speak: settings.speakResponses)]
        }
        if lower == "lock screen" || lower == "lock mac" || lower == "lock computer" {
            return [.systemCommand(.lockScreen)]
        }
        if lower == "sleep" || lower == "sleep mac" || lower == "put mac to sleep" {
            return [.systemCommand(.sleepMac)]
        }
        if lower == "empty trash" || lower == "empty the trash" {
            return [.systemCommand(.emptyTrash)]
        }

        // 4. Window Management
        if lower.contains("snap left") || lower.contains("tile left") || lower.contains("move window left") {
            return [.systemCommand(.windowSnapLeft)]
        }
        if lower.contains("snap right") || lower.contains("tile right") || lower.contains("move window right") {
            return [.systemCommand(.windowSnapRight)]
        }
        if lower.contains("maximize") || lower.contains("fill screen") {
            return [.systemCommand(.windowMaximize)]
        }
        if lower == "minimize" || lower == "minimize window" {
            return [.systemCommand(.windowMinimize)]
        }
        if lower == "close window" || lower == "close this window" {
            return [.systemCommand(.windowClose)]
        }
        if lower == "fullscreen" || lower == "full screen" || lower == "toggle fullscreen" {
            return [.hotkey(keys: ["ctrl", "cmd", "f"], description: "Toggle Fullscreen")]
        }
        if lower == "mission control" || lower == "show all windows" {
            return [.hotkey(keys: ["ctrl", "up"], description: "Mission Control")]
        }
        if lower == "switch app" || lower == "next app" {
            return [.hotkey(keys: ["cmd", "tab"], description: "Switch Application")]
        }
        if lower == "hide app" || lower == "hide window" {
            return [.hotkey(keys: ["cmd", "h"], description: "Hide Application")]
        }

        // 5. Folders, URLs, Web Search & Apps
        if lower == "open downloads" || lower == "show downloads" {
            return [.systemCommand(.openFolder(path: "~/Downloads"))]
        }
        if lower == "open desktop" || lower == "show desktop folder" {
            return [.systemCommand(.openFolder(path: "~/Desktop"))]
        }
        if lower == "open documents" || lower == "show documents" {
            return [.systemCommand(.openFolder(path: "~/Documents"))]
        }
        if lower == "open applications" {
            return [.systemCommand(.openFolder(path: "/Applications"))]
        }
        if lower.hasPrefix("open system settings") || lower == "open settings" || lower == "system settings" {
            return [.systemCommand(.openSystemSettings(pane: nil))]
        }
        if lower.contains("wifi settings") || lower.contains("wi-fi settings") {
            return [.systemCommand(.openSystemSettings(pane: "com.apple.wifi-settings-extension"))]
        }
        if lower.contains("bluetooth settings") {
            return [.systemCommand(.openSystemSettings(pane: "com.apple.BluetoothSettings"))]
        }

        if let query = matchPrefix(text, prefixes: ["search google for ", "google ", "search web for ", "search for "]) {
            let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
            return [.systemCommand(.openURL(url: "https://www.google.com/search?q=\(encoded)"))]
        }

        if let rawURL = matchPrefix(text, prefixes: ["go to ", "browse ", "visit ", "open url "]) {
            let fullURL = normalizeURL(rawURL)
            return [.systemCommand(.openURL(url: fullURL))]
        }

        if let appToQuit = matchPrefix(text, prefixes: ["quit ", "close app ", "exit app "]) {
            return [.systemCommand(.quitApp(name: normalizeAppName(appToQuit)))]
        }

        if let appToOpen = matchPrefix(text, prefixes: ["open ", "launch ", "start ", "switch to ", "focus "]) {
            if looksLikeDomain(appToOpen) {
                return [.systemCommand(.openURL(url: normalizeURL(appToOpen)))]
            }
            return [.openApp(name: normalizeAppName(appToOpen))]
        }

        // 6. Local Shell Commands (guarded by DestructiveActionPolicy for dangerous commands)
        if let cmd = matchPrefix(text, prefixes: ["run command ", "run shell ", "run ", "shell "]) {
            return [.systemCommand(.runShellCommand(command: cmd))]
        }

        // 7. Typing & Keyboard Shortcuts
        if let typed = matchPrefix(text, prefixes: ["type ", "write ", "enter text "]) {
            if typed.lowercased().hasSuffix(" and press enter") {
                let clean = String(typed.dropLast(" and press enter".count))
                return [.typeText(text: clean, pressEnter: true)]
            }
            if typed.lowercased().hasSuffix(" and hit enter") {
                let clean = String(typed.dropLast(" and hit enter".count))
                return [.typeText(text: clean, pressEnter: true)]
            }
            return [.typeText(text: typed, pressEnter: false)]
        }

        if let shortcut = parseNamedShortcut(lower) {
            return [shortcut]
        }

        if let spotlightQuery = matchPrefix(text, prefixes: ["spotlight ", "find file "]) {
            return [
                .hotkey(keys: ["cmd", "space"], description: "Open Spotlight"),
                .wait(milliseconds: 220),
                .typeText(text: spotlightQuery, pressEnter: true)
            ]
        }

        // 8. Scrolling
        if lower.contains("scroll down") || lower == "page down" {
            let amount = lower.contains("lot") || lower.contains("page") ? -14 : -5
            return [.scroll(point: NormalizedPoint(x: 0.5, y: 0.5), deltaX: 0, deltaY: amount)]
        }
        if lower.contains("scroll up") || lower == "page up" {
            let amount = lower.contains("lot") || lower.contains("page") ? 14 : 5
            return [.scroll(point: NormalizedPoint(x: 0.5, y: 0.5), deltaX: 0, deltaY: amount)]
        }
        if lower == "scroll to top" || lower == "go to top" {
            return [.hotkey(keys: ["cmd", "up"], description: "Scroll to Top")]
        }
        if lower == "scroll to bottom" || lower == "go to bottom" {
            return [.hotkey(keys: ["cmd", "down"], description: "Scroll to Bottom")]
        }

        // 9. Fallback: attempt semantic UI element click/highlight on the live screen
        if mode == .guide {
            return [.highlightElementNamed(query: text, colorHex: color)]
        }

        return [
            .reply(
                text: "Didn't recognize \"\(text)\" as an offline command. Try \"open Safari\", \"click <button>\", \"type <text>\", \"volume 50%\", \"dark mode\", \"snap left\", \"scroll down\", or enable Local Ollama in Settings (⌘,) for full AI vision.",
                speak: settings.speakResponses
            )
        ]
    }

    private func parseNamedShortcut(_ lower: String) -> ComputerAction? {
        switch lower {
        case "copy", "copy that": return .hotkey(keys: ["cmd", "c"], description: "Copy")
        case "paste", "paste here": return .hotkey(keys: ["cmd", "v"], description: "Paste")
        case "cut": return .hotkey(keys: ["cmd", "x"], description: "Cut")
        case "select all": return .hotkey(keys: ["cmd", "a"], description: "Select All")
        case "undo": return .hotkey(keys: ["cmd", "z"], description: "Undo")
        case "redo": return .hotkey(keys: ["cmd", "shift", "z"], description: "Redo")
        case "save", "save file": return .hotkey(keys: ["cmd", "s"], description: "Save")
        case "new tab": return .hotkey(keys: ["cmd", "t"], description: "New Tab")
        case "close tab": return .hotkey(keys: ["cmd", "w"], description: "Close Tab")
        case "reopen tab": return .hotkey(keys: ["cmd", "shift", "t"], description: "Reopen Closed Tab")
        case "next tab": return .hotkey(keys: ["ctrl", "tab"], description: "Next Tab")
        case "previous tab": return .hotkey(keys: ["ctrl", "shift", "tab"], description: "Previous Tab")
        case "reload", "refresh", "refresh page": return .hotkey(keys: ["cmd", "r"], description: "Reload")
        case "go back", "back": return .hotkey(keys: ["cmd", "["], description: "Back")
        case "go forward", "forward": return .hotkey(keys: ["cmd", "]"], description: "Forward")
        case "new window": return .hotkey(keys: ["cmd", "n"], description: "New Window")
        case "press enter", "hit enter", "press return": return .hotkey(keys: ["return"], description: "Return")
        case "press tab", "tab": return .hotkey(keys: ["tab"], description: "Tab")
        case "press space", "space": return .hotkey(keys: ["space"], description: "Space")
        case "delete", "backspace": return .hotkey(keys: ["delete"], description: "Delete")
        case "delete file", "move to trash": return .hotkey(keys: ["cmd", "delete"], description: "Move to Trash")
        default: return nil
        }
    }

    private func matchPrefix(_ text: String, prefixes: [String]) -> String? {
        let lower = text.lowercased()
        for prefix in prefixes {
            if lower.hasPrefix(prefix) {
                let remainder = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !remainder.isEmpty { return remainder }
            }
        }
        return nil
    }

    private func normalizeAppName(_ raw: String) -> String {
        let map: [String: String] = [
            "chrome": "Google Chrome",
            "vscode": "Visual Studio Code",
            "vs code": "Visual Studio Code",
            "code": "Visual Studio Code",
            "settings": "System Settings",
            "system preferences": "System Settings",
            "activity monitor": "Activity Monitor",
            "app store": "App Store",
            "facetime": "FaceTime",
            "imessage": "Messages",
            "calc": "Calculator",
            "term": "Terminal"
        ]
        if let mapped = map[raw.lowercased()] { return mapped }
        return raw.prefix(1).uppercased() + raw.dropFirst()
    }

    private func looksLikeDomain(_ s: String) -> Bool {
        let lower = s.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return true }
        let tlds = [".com", ".org", ".net", ".io", ".dev", ".ai", ".app", ".ca", ".co", ".edu", ".gov"]
        return !lower.contains(" ") && tlds.contains(where: { lower.hasSuffix($0) || lower.contains("\($0)/") })
    }

    private func normalizeURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            return trimmed
        }
        return "https://\(trimmed)"
    }

    private func extractFirstInteger(from text: String) -> Int? {
        let parts = text.components(separatedBy: CharacterSet.decimalDigits.inverted)
        for p in parts where !p.isEmpty {
            if let val = Int(p) { return val }
        }
        return nil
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
