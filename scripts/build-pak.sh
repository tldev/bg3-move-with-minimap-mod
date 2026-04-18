#!/usr/bin/env bash
# Build the Move With Minimap mod into a .pak that BG3MM can load.
#
# Usage:
#   scripts/build-pak.sh
#
# Output: build/MoveWithMinimap.pak
#
# Requires LSLib's Divine.exe (path overridable via DIVINE_EXE env var).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE_DIR="$REPO_ROOT/mod"
OUTPUT_DIR="$REPO_ROOT/build"
OUTPUT_PAK="$OUTPUT_DIR/MoveWithMinimap.pak"

DIVINE_EXE="${DIVINE_EXE:-/c/tools/LSLib/Packed/Tools/Divine.exe}"

if [[ ! -x "$DIVINE_EXE" ]]; then
    echo "error: Divine.exe not found or not executable at: $DIVINE_EXE" >&2
    echo "       set DIVINE_EXE to override." >&2
    exit 1
fi

mkdir -p "$OUTPUT_DIR"

"$DIVINE_EXE" -g bg3 \
    -s "$SOURCE_DIR" \
    -d "$OUTPUT_PAK" \
    -a create-package

echo "built: $OUTPUT_PAK"
