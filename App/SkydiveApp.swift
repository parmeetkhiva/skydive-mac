import AppKit
import SkydiveCore
import SwiftUI

@MainActor
final class SkydiveAppDelegate: NSObject, NSApplicationDelegate {
    let coordinator = SkydiveCoordinator()
    private var floatingController: FloatingWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let controller = FloatingWindowController(coordinator: coordinator)
        self.floatingController = controller

        coordinator.bootstrap { [weak controller] in
            controller?.toggleHUD()
        }

        controller.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.shutdown()
    }

    func toggleHUD() {
        floatingController?.toggleHUD()
    }
}

@main
struct SkydiveApp: App {
    @NSApplicationDelegateAdaptor(SkydiveAppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("Skydive", systemImage: appDelegate.coordinator.session.phase == .listening ? "waveform.circle.fill" : "waveform.circle") {
            Button(appDelegate.coordinator.isHUDVisible ? "Hide Skydive HUD (⌥Space)" : "Show Skydive HUD (⌥Space)") {
                appDelegate.toggleHUD()
            }

            Button(appDelegate.coordinator.session.isMicrophoneMuted ? "Start Voice Listening" : "Mute Microphone") {
                appDelegate.coordinator.toggleMicrophone()
            }

            Divider()

            Button("Mode: Act (Control Computer)") {
                appDelegate.coordinator.setMode(.act)
            }
            Button("Mode: Guide (Visual Overlay Only)") {
                appDelegate.coordinator.setMode(.guide)
            }

            if !appDelegate.coordinator.session.annotations.isEmpty {
                Button("Clear On-Screen Marks") {
                    appDelegate.coordinator.clearAnnotations()
                }
            }

            Button("Emergency Halt (Esc ×2)") {
                appDelegate.coordinator.emergencyHalt()
            }

            Divider()

            SettingsLink {
                Text("Settings…")
            }
            .keyboardShortcut(",", modifiers: .command)

            Button("Quit Skydive") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }

        Settings {
            SettingsView(
                coordinator: appDelegate.coordinator,
                permissions: appDelegate.coordinator.permissions
            )
        }
    }
}
