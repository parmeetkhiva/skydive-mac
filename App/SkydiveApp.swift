import AppKit
import SkydiveCore
import SwiftUI

@MainActor
final class SkydiveAppDelegate: NSObject, NSApplicationDelegate {
    let coordinator = SkydiveCoordinator()
    private var floatingController: FloatingWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Show in Dock + standard app menu so users can always ⌘Q or right-click Dock -> Quit
        NSApp.setActivationPolicy(.regular)

        let controller = FloatingWindowController(coordinator: coordinator)
        self.floatingController = controller

        coordinator.bootstrap { [weak controller] in
            controller?.toggleHUD()
        }

        controller.show()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        floatingController?.show()
        return true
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

            Button(appDelegate.coordinator.session.isMicrophoneMuted ? "Start Offline Voice" : "Mute Microphone") {
                appDelegate.coordinator.toggleMicrophone()
            }

            Divider()

            Button("Mode: Act (Control Mac Offline)") {
                appDelegate.coordinator.setMode(.act)
            }
            Button("Mode: Guide (Highlight Only)") {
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
                appDelegate.coordinator.quitApp()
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
