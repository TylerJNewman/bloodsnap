<p align="center">
  <img src="assets/AppIcon.png" alt="BloodSnap" width="128" height="128" />
</p>

# BloodSnap

Ultra-lean standalone macOS window-snapping daemon written in [Blood](https://github.com/anomalyco/blood) (`0.0.22`) with a minimal Objective-C shim for Accessibility (`AXUIElement`) and global Carbon hotkeys.

<p align="center">
  <img src="assets/demo.gif" alt="Animated illustration: BloodSnap hotkeys snap two windows to the left half, right half, first two thirds and right third, then maximize one" width="800" />
</p>

- **Tiny footprint:** `232 KB` stripped Apple Silicon binary, `0.0%` idle CPU (sleeps in the native event loop with zero polling), `~6.8 MB` physical memory footprint (`footprint`).
- **Invisible by design:** no Dock icon, no menu bar icon, no Electron, no telemetry, local-only plaintext config at `~/.config/bloodsnap/keys.tsv`.
- **Launcher-independent:** runs cleanly alongside Spotlight, Raycast, Floe, or [BloodCast](https://github.com/TylerJNewman/bloodcast).

## Quick Install (macOS Apple Silicon, No Compiler Needed)

Run this one command:

```bash
curl -fsSL https://raw.githubusercontent.com/TylerJNewman/bloodsnap/main/install.sh | bash
```

This downloads the prebuilt ad-hoc signed `BloodSnap.app` release into `~/Applications/BloodSnap.app`, removes quarantine, signs it locally, seeds `~/.config/bloodsnap/keys.tsv`, starts the `com.bloodsnap.agent` LaunchAgent, and opens **Finder** (left) beside **System Settings -> Privacy & Security -> Accessibility** (right). Drag **BloodSnap** across, approve Touch ID / password, and toggle it **ON**.

## Agent Setup (Copy-Paste Prompt for Computer Control)

Hand this prompt directly to an agent with shell + computer control:

```text
Install BloodSnap from https://github.com/TylerJNewman/bloodsnap:
1. Run: curl -fsSL https://raw.githubusercontent.com/TylerJNewman/bloodsnap/main/install.sh | bash
   (This installs ~/Applications/BloodSnap.app, starts the com.bloodsnap.agent LaunchAgent, and opens Finder on the left beside System Settings -> Privacy & Security -> Accessibility on the right.)
2. Use computer control to drag BloodSnap.app from Finder on the left into the Accessibility list in System Settings on the right.
3. Stop at the macOS Touch ID / password dialog and ask me to approve and confirm the BloodSnap toggle is ON.
4. Verify ~/Library/Logs/bloodsnap.log reports 21/21 hotkeys and let me test Cmd+Opt+Z (Left Half) and Cmd+Opt+X (Right Half).
```

## Build from Source

Requires Apple Silicon macOS and [Blood](https://github.com/anomalyco/blood) (`0.0.22`):

```bash
git clone https://github.com/TylerJNewman/bloodsnap.git
cd bloodsnap
./install.sh --from-source
```

Or build and test the CLI binary without installing the LaunchAgent:

```bash
./build.sh
./bloodsnap --list
```

To check snaps on a real window, run `tests/live.sh`. It opens a test window, snaps it, and measures where it lands. It takes a minute or two, needs Accessibility permission for the app you run it from, and moves no other window.

## Default Hotkeys (`~/.config/bloodsnap/keys.tsv`)

| Hotkey | Action |
|---|---|
| `cmd+opt+z` | `left_half` |
| `cmd+opt+x` | `right_half` |
| `cmd+opt+return` / `ctrl+opt+cmd+m` | `maximize` |
| `ctrl+opt+left` / `right` / `up` / `down` | `left_half` / `right_half` / `top_half` / `bottom_half` |
| `ctrl+opt+return` | `maximize` |
| `ctrl+opt+c` | `center` |
| `ctrl+opt+d` / `f` / `g` | `left_third` / `center_third` / `right_third` |
| `ctrl+opt+e` / `t` | `first_two_thirds` / `last_two_thirds` |
| `ctrl+opt+u` / `i` / `j` / `k` | `top_left` / `top_right` / `bottom_left` / `bottom_right` |
| `ctrl+opt+cmd+right` / `left` | `next_display` / `prev_display` (proportional scaling) |
| `ctrl+opt+w` | `close_and_mission_control` (native `Cmd+W` + 150ms + Mission Control) |

Additional supported actions for custom lines in `~/.config/bloodsnap/keys.tsv`: `center_two_thirds`, `almost_maximize`.

After editing `~/.config/bloodsnap/keys.tsv`, reload the daemon:

```bash
launchctl kickstart -k gui/$(id -u)/com.bloodsnap.agent
```

## CLI Usage

```bash
bloodsnap                         # Run hotkey daemon (seeds ~/.config/bloodsnap/keys.tsv if missing)
bloodsnap --list                  # Print active keybindings
bloodsnap --action left_half      # One-shot snap on frontmost window
bloodsnap --check-access          # Print trusted / not_trusted (exit 0 / 1)
bloodsnap --check-access --prompt # Ask macOS to show Accessibility prompt
bloodsnap --config /path/keys.tsv # Use a custom keybinding file
```

`--action` prints the reason when a snap fails and exits with one of these codes:

| Code | Meaning |
|---|---|
| `0` | The window moved. One larger than the display lines up with its top left corner |
| `1` | macOS refused for another reason |
| `2` | Bad arguments |
| `3` | Accessibility permission is missing |
| `4` | The window is full screen |
| `5` | No window to move |
| `6` | Only one display, so `next_display` and `prev_display` have nowhere to go |
| `7` | The app did not respond or did not share its window frame |
| `8` | The window was told to move, but part of it is off screen or its position could not be checked |

## Notes & Uninstall

- **Signing:** prebuilt releases are ad-hoc signed (not Apple-notarized). `install.sh` re-signs `~/Applications/BloodSnap.app` locally on your machine.
- **Uninstall:**

```bash
launchctl bootout gui/$(id -u)/com.bloodsnap.agent 2>/dev/null || true
rm -rf ~/Applications/BloodSnap.app ~/.local/bin/bloodsnap ~/Library/LaunchAgents/com.bloodsnap.agent.plist
```
