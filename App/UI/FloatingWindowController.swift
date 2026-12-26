import AppKit
import Combine
import SwiftUI

/// Borderless, floating glass NSPanel for the Skydive HUD bar.
/// Handles ⌘Q (Quit) and ⌘W (Hide HUD) reliably even while floating.
final class SkydiveHUDPanel: NSPanel {
    var onQuitShortcut: () -> Void = {}
    var onHideShortcut: () -> Void = {}

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "q" {
                onQuitShortcut()
                return true
            }
            if key == "w" {
                onHideShortcut()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Fullscreen transparent overlay window for Skydive's on-screen pointers, arrows, highlights, and notes.
/// Permanently click-through (`ignoresMouseEvents = true`) so it NEVER blocks clicks on desktop apps, Dock, or Menu Bar.
final class AnnotationOverlayWindow: NSWindow {
    init(screenFrame: NSRect) {
        super.init(
            contentRect: screenFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }
}

/// Manages both floating windows (the bottom-center HUD pill and fullscreen click-through guidance overlay).
@MainActor
final class FloatingWindowController {
    private let coordinator: SkydiveCoordinator
    private let hudPanel: SkydiveHUDPanel
    private let overlayWindow: AnnotationOverlayWindow
    private var cancellables: Set<AnyCancellable> = []

    init(coordinator: SkydiveCoordinator) {
        self.coordinator = coordinator

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let fullFrame = NSScreen.main?.frame ?? screenFrame

        let hudWidth: CGFloat = 720
        let hudHeight: CGFloat = 84
        let hudRect = NSRect(
            x: screenFrame.midX - hudWidth / 2,
            y: screenFrame.minY + 34,
            width: hudWidth,
            height: hudHeight
        )

        self.hudPanel = SkydiveHUDPanel(contentRect: hudRect)
        self.hudPanel.onQuitShortcut = { [weak coordinator] in
            coordinator?.quitApp()
        }
        self.hudPanel.contentView = NSHostingView(
            rootView: HUDView(coordinator: coordinator)
        )

        self.overlayWindow = AnnotationOverlayWindow(screenFrame: fullFrame)
        self.overlayWindow.contentView = NSHostingView(
            rootView: AnnotationOverlayView(coordinator: coordinator)
        )

        self.hudPanel.onHideShortcut = { [weak self] in
            self?.toggleHUD()
        }

        bindWindowSizing()
    }

    func show() {
        overlayWindow.orderFrontRegardless()
        hudPanel.orderFrontRegardless()
        coordinator.isHUDVisible = true
    }

    func toggleHUD() {
        if hudPanel.isVisible {
            hudPanel.orderOut(nil)
            coordinator.isHUDVisible = false
        } else {
            hudPanel.orderFrontRegardless()
            hudPanel.makeKey()
            coordinator.isHUDVisible = true
        }
    }

    private func bindWindowSizing() {
        coordinator.$isDrawerExpanded
            .combineLatest(coordinator.$session)
            .receive(on: RunLoop.main)
            .sink { [weak self] expanded, session in
                guard let self else { return }
                let hasConfirm: Bool
                if case .awaitingConfirmation = session.phase {
                    hasConfirm = true
                } else {
                    hasConfirm = false
                }
                let hasNotice = session.usageNoticeMessage != nil
                var targetHeight: CGFloat = 84
                if hasConfirm { targetHeight += 126 }
                if hasNotice { targetHeight += 54 }
                if expanded { targetHeight += 220 }

                var frame = self.hudPanel.frame
                if abs(frame.size.height - targetHeight) > 2 {
                    frame.size.height = targetHeight
                    self.hudPanel.setFrame(frame, display: true, animate: true)
                }

                // Always keep fullscreen annotation overlay click-through so it never traps mouse input!
                self.overlayWindow.ignoresMouseEvents = true
            }
            .store(in: &cancellables)
    }
}
