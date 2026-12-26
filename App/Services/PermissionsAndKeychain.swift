import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import Speech

@MainActor
final class PermissionsManager: ObservableObject {
    @Published private(set) var hasScreenRecording = false
    @Published private(set) var hasAccessibility = false
    @Published private(set) var hasMicrophone = false
    @Published private(set) var hasSpeechRecognition = false

    private var verifiedScreenCaptureInSession = false

    init() {
        refresh()
    }

    func refresh() {
        hasScreenRecording = verifiedScreenCaptureInSession || CGPreflightScreenCaptureAccess()
        hasAccessibility = AXIsProcessTrusted()
        hasMicrophone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        hasSpeechRecognition = SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    /// Marks Screen Recording as verified once a real screenshot succeeds (overrides stale CGPreflightScreenCaptureAccess cache).
    func markScreenRecordingVerified() {
        verifiedScreenCaptureInSession = true
        hasScreenRecording = true
    }

    func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        openPrivacyPane("Privacy_ScreenCapture")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.refresh()
        }
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openPrivacyPane("Privacy_Accessibility")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.refresh()
        }
    }

    func requestMicrophone() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func requestSpeechRecognition() {
        SFSpeechRecognizer.requestAuthorization { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    /// Clears stale macOS TCC entries for `com.skydive.mac` (common after replacing an ad-hoc signed .app update)
    /// so macOS prompts cleanly for the current binary.
    func resetStalePermissions() async -> String {
        let bundleId = Bundle.main.bundleIdentifier ?? "com.skydive.mac"
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                for service in ["ScreenCapture", "Accessibility"] {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                    proc.arguments = ["reset", service, bundleId]
                    try? proc.run()
                    proc.waitUntilExit()
                }
                continuation.resume()
            }
        }
        verifiedScreenCaptureInSession = false
        refresh()
        openPrivacyPane("Privacy_ScreenCapture")
        return "Reset stale TCC entries for \(bundleId). Toggle Skydive ON in Screen Recording & Accessibility, then quit & reopen Skydive."
    }

    func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Plain local preference store for manually entered API keys (NO macOS Keychain access, NO Keychain password popups).
enum APIKeyLocalStore {
    private static let key = "com.skydive.mac.manual_api_key.v1"

    static func save(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(trimmed, forKey: key)
        }
    }

    static func load() -> String {
        UserDefaults.standard.string(forKey: key) ?? ""
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
