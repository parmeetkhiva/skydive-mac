import AppKit
import CoreGraphics
import Foundation
import SkydiveCore

/// Monitors global macOS input for Skydive's three safety & control hooks:
/// 1. Double-Escape within 1 second -> immediate emergency halt
/// 2. Hardware Priority -> physical mouse movement or typing immediately supersedes agent control
/// 3. Global Shortcut (⌥ Space) -> toggle Skydive HUD & live session from any app
@MainActor
final class GlobalOversightMonitor {
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var globalMouseMonitor: Any?

    private var doubleEscape = DoubleEscapeDetector(windowSeconds: 1.0)
    private var hardwarePriority = HardwarePriorityGuard(mouseOverrideThresholdPx: 14.0)

    var isAgentActingProvider: () -> Bool = { false }
    var onDoubleEscapeHalt: () -> Void = {}
    var onHumanOverride: (String) -> Void = { _ in }
    var onToggleHUDHotkey: () -> Void = {}

    func start() {
        stop()

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor in
                self?.handleKeyEvent(event, isLocal: false)
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyEvent(event, isLocal: true)
            return event
        }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            Task { @MainActor in
                self?.handleMouseEvent(event)
            }
        }
    }

    func stop() {
        if let m = globalKeyMonitor { NSEvent.removeMonitor(m); globalKeyMonitor = nil }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m); globalMouseMonitor = nil }
        doubleEscape.reset()
        hardwarePriority.reset()
    }

    private func handleKeyEvent(_ event: NSEvent, isLocal: Bool) {
        let userData = event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0

        // Global toggle hotkey: Option + Space (keyCode 49)
        if event.keyCode == 49 && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.option] {
            onToggleHUDHotkey()
            return
        }

        // Double-Escape Halt (keyCode 53)
        if event.keyCode == 53 && userData != kSkydiveSyntheticEventTag {
            if doubleEscape.registerEscape(at: Date().timeIntervalSinceReferenceDate) {
                onDoubleEscapeHalt()
                return
            }
        }

        // Hardware Priority: physical typing outside our own HUD supersedes agent
        if !isLocal && hardwarePriority.shouldYieldToHumanKey(
            eventUserData: userData,
            agentIsActing: isAgentActingProvider()
        ) {
            onHumanOverride("You typed — Skydive yielded control")
        }
    }

    private func handleMouseEvent(_ event: NSEvent) {
        let userData = event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
        let loc = NSEvent.mouseLocation
        if hardwarePriority.shouldYieldToHumanMouse(
            x: loc.x,
            y: loc.y,
            eventUserData: userData,
            agentIsActing: isAgentActingProvider()
        ) {
            onHumanOverride("Mouse moved — Skydive yielded control")
        }
    }
}
