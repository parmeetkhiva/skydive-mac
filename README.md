# Skydive for macOS (100% Offline Mac Control)

A native SwiftUI + AppKit real-time **offline voice- and text-driven computer-use interface** for macOS — no ChatGPT or cloud account required.

## Highlights

- **100% Offline Full-Mac Control (Default):**
  - **Live UI Element Clicking & Highlighting:** Uses macOS Accessibility Tree (`AXUIElement`) + on-device Apple Vision OCR (`VNRecognizeTextRequest`) to locate and click or highlight any button, tab, link, or text visible on screen (`"click Downloads"`, `"double click Notes"`, `"highlight Export"`).
  - **Apps, Windows & Browser:** `"open Safari"`, `"quit Notes"`, `"snap left"`, `"snap right"`, `"maximize"`, `"minimize"`, `"close window"`, `"fullscreen"`, `"mission control"`, `"go to github.com"`, `"new tab"`, `"reload"`, `"open Downloads"`.
  - **System Controls:** `"volume 50%"`, `"volume up"`, `"mute"`, `"dark mode"`, `"light mode"`, `"play"`, `"next track"`, `"take screenshot"`, `"lock screen"`, `"open wifi settings"`, `"empty trash"`, and chained workflows (`"open Safari then go to apple.com"`).
  - **On-Device Offline Voice:** Uses macOS's built-in on-device `SFSpeechRecognizer` + live waveform meter (`AVAudioEngine`).
  - **Optional Local Offline Vision AI:** Point Settings (`⌘,`) to **Ollama** (`http://127.0.0.1:11434/v1` with e.g. `qwen2.5vl:7b`) or LM Studio for open-ended local visual reasoning with automatic fallback to the built-in offline engine.
- **Easy Exit & Safe Oversight:**
  - **Close / Quit Anytime:** Direct red **`×`** Quit button and **`−`** Hide button right on the floating HUD, Dock icon (right-click → Quit), Menu Bar icon → Quit, **`⌘Q`**, or say/type `"quit skydive"`.
  - **Non-Blocking Overlay:** Fullscreen guidance annotations stay permanently click-through so they never trap clicks on your Mac.
  - **Guardrails:** `Esc ×2` emergency halt, Hardware Priority (move mouse or type to immediately take over), and confirmation prompts before destructive actions (`empty trash`, `rm -rf`, `Delete`, etc.).
