#!/bin/zsh
set -euo pipefail

if [[ -n "${1:-}" ]]; then
  out_dir="$1"
  src_root="${SRCROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
  checkouts_dir="${2:-$src_root/build/SourcePackages/checkouts}"
else
  src_root="${SRCROOT:?SRCROOT is required}"
  out_dir="${TARGET_BUILD_DIR:?TARGET_BUILD_DIR is required}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:?UNLOCALIZED_RESOURCES_FOLDER_PATH is required}/Licenses"
  if [[ -n "${BUILD_DIR:-}" ]]; then
    checkouts_dir="$(cd "$BUILD_DIR/../.." && pwd)/SourcePackages/checkouts"
  else
    checkouts_dir="$src_root/build/SourcePackages/checkouts"
  fi
fi

mkdir -p "$out_dir"

python3 - "$src_root" "$out_dir" "$checkouts_dir" "${INCLUDE_SPARKLE_LICENSES:-0}" <<'PY'
from pathlib import Path
import shutil
import sys

src_root = Path(sys.argv[1])
out = Path(sys.argv[2])
checkouts = Path(sys.argv[3])
include_sparkle = sys.argv[4] == "1"

roots = [
    src_root / 'Vendor/mlx-audio-swift',
    src_root / 'Vendor/Sherpa',
    src_root / 'Vendor/WebRTCAEC',
    src_root / 'Vendor/SpeexDSP',
]
if checkouts.exists():
    for entry in sorted(checkouts.iterdir()):
        if not include_sparkle and entry.name.lower() == 'sparkle':
            continue
        roots.append(entry)
if include_sparkle:
    sparkle_dir = checkouts.parent / 'artifacts/sparkle/Sparkle'
    if sparkle_dir.exists():
        roots.append(sparkle_dir)

patterns = (
    'LICENSE*', 'COPYING*', 'NOTICE*', 'PATENTS', 'AUTHORS',
    '*-LICENSE', '*-NOTICE', 'ONNX-RUNTIME-LICENSE',
)
for root in roots:
    if not root.exists():
        continue
    for pattern in patterns:
        for source in sorted(root.glob(pattern)):
            if source.is_file():
                shutil.copyfile(source, out / f'{root.name}-{source.name}')
PY
