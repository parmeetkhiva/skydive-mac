# Skydive for macOS

A native SwiftUI + AppKit real-time **voice- and text-driven computer-use interface** for macOS modeled after OpenAI's Skydive.

## Features

- **Unified Voice + Text Floating HUD:** Always-on-top glass capsule (`⌥ Space` to toggle) with live microphone waveform toggle, inline text input, and seamless switching between speaking and typing in the same session.
- **Continuous Desktop Vision (`ScreenCaptureKit`):** Streams your desktop at `1280×720` while excluding Skydive's own HUD & overlays.
- **Act & Guide Modes:**
  - **Act Mode:** Smooth cursor travel, clicks, drags, scrolling, Unicode typing, macOS shortcuts, and app launching (`CGEvent` + `NSWorkspace`).
  - **Guide Mode:** Draws pulsing pointers, glowing highlight boxes, directional arrows, and color-coded dismissible notes (`×` corner button or say `"clear marks"`) directly over any macOS app.
- **Skydive Oversight & Guardrails:**
  - **Double-Escape Halt:** Tap `Esc` twice within 1 second anywhere on macOS to immediately stop.
  - **Hardware Priority:** Moving your physical mouse or typing immediately supersedes Skydive and pauses execution.
  - **Destructive Action Confirmation:** Automatically pauses and asks for review before deleting files, sending messages, submitting payments, or running destructive terminal commands.
  - **Two Independent Speed Controls:** **Model Speed** (`Default` / `Fastest`) and **Action Speed** (`Deliberate` / `Balanced` / `Fast`).
  - **Custom Instructions, Memory Reset & Usage Checkpoints.**
- **Flexible Backends:**
  - **OpenAI** (Realtime WebSocket voice + Vision tool-calling, API key stored in macOS Keychain).
  - **Custom OpenAI-Compatible Endpoint** (e.g., open-source `Skydive-Neo`, `UI-TARS`, `Qwen-VL`, or vLLM).
  - **Local Interactive Demo Mode** (zero API key required — test pointers, notes, app launch, and guardrails right away).

## Install Directly on Your Mac (1 Command)

Copy `/home/antigravity/SkydiveMac` to your Mac (macOS 14+ with Xcode installed) and run:

```bash
chmod +x scripts/install-macos.sh scripts/build-dmg.sh
./scripts/install-macos.sh
```

This generates `Skydive.xcodeproj`, runs unit tests, builds a Universal (`arm64 + x86_64`) `Skydive.app`, creates `dist/Skydive-1.0.0.dmg`, installs `/Applications/Skydive.app`, and launches it automatically.

## Build a Signed & Notarized `.dmg` Without a Mac (GitHub Actions)

Push this folder to GitHub — [`.github/workflows/release-macos.yml`](.github/workflows/release-macos.yml) builds a Universal `Skydive-<version>.dmg` on `macos-15` automatically. Add your Apple Developer secrets (`MACOS_CERTIFICATE_P12`, `MACOS_CERTIFICATE_PASSWORD`, `DEVELOPER_ID_APP`, `APPLE_ID`, `APPLE_TEAM_ID`, `APPLE_APP_SPECIFIC_PASSWORD`) to sign and notarize for Gatekeeper.
