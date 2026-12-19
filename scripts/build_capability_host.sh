#!/bin/bash
# Build PhotoCTL Capability Host. Does not embed a Python runtime.
# stdout is only the product path so install.sh can capture it.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIGURATION="${1:-release}"
NATIVE="$ROOT/native"

command -v swift >/dev/null 2>&1 || { echo "swift is required. Install Xcode Command Line Tools." >&2; exit 1; }
[[ -f "$NATIVE/Package.swift" ]] || { echo "Missing native/Package.swift" >&2; exit 1; }

# SwiftPM prints progress on stdout. Keep the installer's capture as one path.
swift build -c "$CONFIGURATION" --package-path "$NATIVE" --product PhotoCTLCapabilityHost >&2
BIN_DIR="$(swift build -c "$CONFIGURATION" --package-path "$NATIVE" --show-bin-path | tail -n 1)"
BIN="$BIN_DIR/PhotoCTLCapabilityHost"
[[ -n "$BIN_DIR" && -f "$BIN" && -x "$BIN" ]] || {
    echo "PhotoCTLCapabilityHost was not produced${BIN_DIR:+ at $BIN}" >&2
    exit 1
}
printf '%s\n' "$BIN"
