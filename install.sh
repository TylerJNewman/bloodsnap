#!/usr/bin/env bash
set -euo pipefail

REPO="${BLOODSNAP_REPO:-TylerJNewman/bloodsnap}"
ASSET_NAME="${BLOODSNAP_ASSET:-BloodSnap-v0.1.0-macos-arm64.zip}"
BUNDLE_ID="com.bloodsnap.agent"
APP_DIR="$HOME/Applications/BloodSnap.app"
BIN_LINK="$HOME/.local/bin/bloodsnap"
PLIST_PATH="$HOME/Library/LaunchAgents/${BUNDLE_ID}.plist"
LOG_PATH="$HOME/Library/Logs/bloodsnap.log"

MODE="auto"
INSTALL_AGENT=1
OPEN_UI=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --from-source) MODE="source"; shift ;;
    --prebuilt) MODE="prebuilt"; shift ;;
    --no-launch-agent) INSTALL_AGENT=0; shift ;;
    --no-ui) OPEN_UI=0; shift ;;
    -h|--help)
      echo "Usage: install.sh [--from-source | --prebuilt] [--no-launch-agent] [--no-ui]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

if [[ "$(uname -s)" != "Darwin" || "$(uname -m)" != "arm64" ]]; then
  echo "BloodSnap currently targets Apple Silicon macOS (arm64)." >&2
  exit 1
fi

SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

BLOOD_BIN="${BLOOD_BIN:-$(command -v blood || printf '%s' "$HOME/.blood/bin/blood")}"

if [[ "$MODE" == "auto" ]]; then
  if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/package.blood" && -x "$BLOOD_BIN" ]]; then
    MODE="source"
  else
    MODE="prebuilt"
  fi
fi

mkdir -p "$HOME/Applications" "$HOME/.local/bin" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"

if [[ "$MODE" == "source" ]]; then
  if [[ -z "$SCRIPT_DIR" || ! -f "$SCRIPT_DIR/package.blood" ]]; then
    echo "Run --from-source from inside a bloodsnap repository checkout." >&2
    exit 1
  fi
  "$SCRIPT_DIR/build.sh"
  rm -rf "$APP_DIR"
  mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
  cp -f "$SCRIPT_DIR/bloodsnap" "$APP_DIR/Contents/MacOS/bloodsnap"
  chmod 755 "$APP_DIR/Contents/MacOS/bloodsnap"
  if [[ -f "$SCRIPT_DIR/assets/AppIcon.icns" ]]; then
    cp -f "$SCRIPT_DIR/assets/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
  fi
  cat << EOF > "$APP_DIR/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>BloodSnap</string>
    <key>CFBundleDisplayName</key>
    <string>BloodSnap</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key>
    <string>bloodsnap</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF
else
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  URL="https://github.com/${REPO}/releases/latest/download/${ASSET_NAME}"
  echo "Downloading ${URL}..."
  curl -fsSL "$URL" -o "$TMP_DIR/${ASSET_NAME}"
  ditto -x -k "$TMP_DIR/${ASSET_NAME}" "$TMP_DIR/extracted"
  if [[ ! -d "$TMP_DIR/extracted/BloodSnap.app" ]]; then
    echo "Archive did not contain BloodSnap.app" >&2
    exit 1
  fi
  rm -rf "$APP_DIR"
  mv "$TMP_DIR/extracted/BloodSnap.app" "$APP_DIR"
  xattr -dr com.apple.quarantine "$APP_DIR" 2>/dev/null || true
fi

# macOS ties the Accessibility permission to the signature. An ad-hoc signature
# ("-") changes with every build; a fixed certificate keeps the permission.
SIGN_IDENTITY="${BLOODSNAP_SIGN_IDENTITY:--}"
if ! codesign --force --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP_DIR"; then
  echo "Could not sign BloodSnap with '${SIGN_IDENTITY}'." >&2
  exit 1
fi
codesign --verify --deep "$APP_DIR"
ln -sfn "$APP_DIR/Contents/MacOS/bloodsnap" "$BIN_LINK"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_DIR" 2>/dev/null || true
touch "$APP_DIR"

if [[ "$INSTALL_AGENT" -eq 1 ]]; then
  cat << EOF > "$PLIST_PATH"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${BUNDLE_ID}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${APP_DIR}/Contents/MacOS/bloodsnap</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${LOG_PATH}</string>
    <key>StandardErrorPath</key>
    <string>${LOG_PATH}</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>${HOME}</string>
    </dict>
</dict>
</plist>
EOF
  UID_NUM="$(id -u)"
  : > "$LOG_PATH"
  launchctl bootout "gui/${UID_NUM}/${BUNDLE_ID}" 2>/dev/null || true
  sleep 0.4
  launchctl bootstrap "gui/${UID_NUM}" "$PLIST_PATH"
  sleep 0.6
  cat "$LOG_PATH" || true
fi

if [[ "$OPEN_UI" -eq 1 ]]; then
  open -n "$APP_DIR" --args --check-access --prompt 2>/dev/null || true
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" || true
  open -R "$APP_DIR" || true
  sleep 0.7
  osascript << 'EOF' 2>/dev/null || true
tell application "Finder"
    set desktopBounds to bounds of window of desktop
    set screenW to item 3 of desktopBounds
    set screenH to item 4 of desktopBounds
    set midX to (screenW div 2)
    set topY to 80
    set botY to (screenH - 120)
    if botY < 600 then set botY to 600
    if (count of windows) > 0 then
        set bounds of front window to {60, topY, midX - 20, botY}
    end if
end tell
tell application "System Settings"
    activate
    delay 0.3
    if (count of windows) > 0 then
        set bounds of front window to {midX + 20, topY, screenW - 60, botY}
    end if
end tell
tell application "Finder"
    activate
end tell
EOF
fi

echo ""
echo "BloodSnap installed at: ${APP_DIR}"
echo "Config seeded at:       ${HOME}/.config/bloodsnap/keys.tsv"
echo "Log file:               ${LOG_PATH}"
echo ""
echo "Final step: drag BloodSnap from Finder (left) into Privacy & Security -> Accessibility (right) and switch it ON."
echo "Then test Cmd+Opt+Z (Left Half) and Cmd+Opt+X (Right Half)."
