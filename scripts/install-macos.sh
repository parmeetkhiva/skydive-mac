#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: Run ./scripts/install-macos.sh directly on your Mac." >&2
  exit 1
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "Error: Xcode is required. Install Xcode from the Mac App Store and run:" >&2
  echo "  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
  exit 1
fi

if ! command -v brew >/dev/null 2>&1; then
  echo "==> Installing Homebrew..."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  [[ -x /opt/homebrew/bin/brew ]] && eval "$(/opt/homebrew/bin/brew shellenv)"
  [[ -x /usr/local/bin/brew ]] && eval "$(/usr/local/bin/brew shellenv)"
fi

for pkg in xcodegen create-dmg; do
  if ! brew list "$pkg" >/dev/null 2>&1; then
    echo "==> Installing $pkg..."
    brew install "$pkg"
  fi
done

chmod +x "$ROOT_DIR/scripts/build-dmg.sh"
"$ROOT_DIR/scripts/build-dmg.sh"

echo "==> Installing Skydive.app into /Applications..."
pkill -x Skydive 2>/dev/null || true
rm -rf /Applications/Skydive.app
cp -R "$ROOT_DIR/build/export/Skydive.app" /Applications/Skydive.app

echo "==> Launching Skydive..."
open /Applications/Skydive.app

echo "Done! Skydive is installed in /Applications/Skydive.app (and DMG saved in $ROOT_DIR/dist/)."
echo "Tip: Press ⌥Space anytime to toggle the HUD, or ⌘, in the menu bar icon to add your OpenAI API key & grant permissions."
