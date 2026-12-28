#!/usr/bin/env bash
# Snap a test window for real and measure where it lands. Takes about a minute;
# don't switch apps while it runs. Installs nothing and moves only its own window.
#   tests/live.sh [path/to/bloodsnap] [rounds]
# The app you run this from (such as Terminal) needs Accessibility permission.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TOOL="${1:-$ROOT_DIR/bloodsnap}"
[[ -x "$TOOL" ]] || { echo "No bloodsnap at ${TOOL}. Run ./build.sh first." >&2; exit 2; }
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
clang -fobjc-arc -Wall -Wextra -framework AppKit "$ROOT_DIR/tests/live.m" -o "$TMP_DIR/live"
"$TMP_DIR/live" "$TOOL" "${2:-5}"
