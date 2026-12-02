#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
source "$root/Tests/Native/common.sh"
build_cached_probe "dock-icon" -- \
  "$root/Sources/PisaCore/DockIconState.swift" \
  "$root/Sources/Pisa/DockIconController.swift" \
  "$root/Tests/Native/DockIconProbe.swift"
PISA_BRAND_MARK_JSON="$root/Resources/BrandMark.json" \
  PISA_PLAIN_ICNS="$root/Resources/PisaPlain.icns" \
  "$PROBE_BINARY" "$@"
