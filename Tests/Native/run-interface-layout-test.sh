#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"

usage() {
  printf '%s\n' 'Usage: run-interface-layout-test.sh [--scenario NAME] [--screenshots DIR] [--list-scenarios] [path/to/PisaTests.app]' >&2
}

scenario=""
screenshots=""
list_scenarios=0
app=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --scenario)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      scenario="$2"
      shift 2
      ;;
    --screenshots)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      screenshots="$2"
      shift 2
      ;;
    --list-scenarios)
      list_scenarios=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      usage
      exit 2
      ;;
    *)
      if [[ -n "$app" ]]; then
        usage
        exit 2
      fi
      app="$1"
      shift
      ;;
  esac
done

app="${app:-$root/build/Build/Products/Release/PisaTests.app}"
bundle_name="$(basename "$app" .app)"
binary="$app/Contents/MacOS/$bundle_name"
if [[ ! -x "$binary" && -x "$app/Contents/MacOS/PisaTests" ]]; then
  binary="$app/Contents/MacOS/PisaTests"
elif [[ ! -x "$binary" && -x "$app/Contents/MacOS/Pisa" ]]; then
  binary="$app/Contents/MacOS/Pisa"
fi

# Xcode can keep the test code in a companion library when optimization is disabled.
has_layout_flag() {
  LC_ALL=C grep -Faq -- "$1" "$binary" ||
    { [[ -f "$binary.debug.dylib" ]] && LC_ALL=C grep -Faq -- "$1" "$binary.debug.dylib"; }
}

if (( list_scenarios )); then
  if [[ -x "$binary" ]] && has_layout_flag '--list-layout-scenarios'; then
    exec "$binary" --interface-layout-self-test --list-layout-scenarios
  fi
  printf '%s\n' \
    "all" \
    "about" \
    "welcome" \
    "main-window" \
    "transcription-progress" \
    "empty-scenes" \
    "transcript-playback" \
    "sidebar-trash" \
    "sidebar-selection" \
    "drag-and-drop" \
    "large-sidebar" \
    "appearance" \
    "folder-menu" \
    "folder-editor" \
    "settings" \
    "settings-general" \
    "settings-recording" \
    "settings-export" \
    "settings-storage" \
    "model-setup" \
    "dictionary" \
    "dictionary-search" \
    "voices" \
    "voice-labeling" \
    "voice-rename-entry" \
    "voice-suggestions" \
    "voice-sample" \
    "term-review" \
    "english-layout"
  exit 0
fi

if [[ ! -x "$binary" ]]; then
  printf 'Build PisaTests first (./scripts/build.sh --tests-only --skip-pretest), then pass PisaTests.app to this test: %s\n' "$app" >&2
  exit 2
fi
# The release Pisa.app does not include tests; an older binary would ignore an unknown argument.
if ! has_layout_flag '--interface-layout-self-test'; then
  printf 'This build does not contain the interface layout tests (build PisaTests with ./scripts/build.sh --tests-only --skip-pretest): %s\n' "$app" >&2
  exit 2
fi

if [[ -n "$scenario" ]]; then
  export PISA_LAYOUT_SCENARIO="$scenario"
fi

stage_dir=""
if [[ -n "$screenshots" ]]; then
  mkdir -p "$screenshots"
  screenshots="$(cd "$screenshots" && pwd)"
  if [[ "$(uname -s)" == Darwin ]] && codesign -d --entitlements :- "$app" 2>/dev/null | grep -q 'com.apple.security.app-sandbox'; then
    container_tmp="$HOME/Library/Containers/com.docomoz.pisa/Data/tmp"
    mkdir -p "$container_tmp"
    stage_dir="$(mktemp -d "$container_tmp/pisa-layout-renders.XXXXXX")"
    trap 'rm -rf "$stage_dir"' EXIT
    export PISA_LAYOUT_SCREENSHOTS="$stage_dir"
    export PISA_ABOUT_SCREENSHOTS="$stage_dir"
  else
    export PISA_LAYOUT_SCREENSHOTS="$screenshots"
    export PISA_ABOUT_SCREENSHOTS="$screenshots"
  fi
fi

# Exercise scrollable layouts with macOS configured to reserve space for scrollbars.
set +e
"$binary" --interface-layout-self-test -AppleShowScrollBars Always
rc=$?
set -e

if [[ -n "$stage_dir" ]]; then
  cp -f "$stage_dir"/*.png "$screenshots/" 2>/dev/null || true
fi
exit "$rc"
