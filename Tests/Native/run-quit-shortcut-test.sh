#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
source "$root/Tests/Native/common.sh"
build_cached_probe "quit-shortcut" -- \
  "$root/Sources/Pisa/QuitShortcut.swift" \
  "$root/Tests/Native/QuitShortcutProbe.swift"
"$PROBE_BINARY" "$@"
