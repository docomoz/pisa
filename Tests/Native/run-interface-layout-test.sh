#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"

usage() {
  printf '%s\n' 'Usage: run-interface-layout-test.sh [--scenario NAME] [--screenshots DIR] [--list-scenarios] [path/to/Pisa.app]' >&2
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

app="${app:-$root/build/Build/Products/Release/Pisa.app}"
binary="$app/Contents/MacOS/Pisa"

if (( list_scenarios )); then
  if [[ -x "$binary" ]] && LC_ALL=C grep -Faq -- '--list-layout-scenarios' "$binary"; then
    exec "$binary" --interface-layout-self-test --list-layout-scenarios
  fi
  printf '%s\n' \
    "all" \
    "about" \
    "welcome" \
    "main-window" \
    "transcript-review" \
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
    "voice-suggestions" \
    "voice-sample" \
    "term-review"
  exit 0
fi

if [[ ! -x "$binary" ]]; then
  printf 'Build Pisa first, then pass the app bundle to this test: %s\n' "$app" >&2
  exit 2
fi
# An older app ignores an unknown argument and opens the normal library.
if ! LC_ALL=C grep -Faq -- '--interface-layout-self-test' "$binary"; then
  printf 'This build does not contain the interface layout tests: %s\n' "$app" >&2
  exit 2
fi

if [[ -n "$scenario" ]]; then
  export PISA_LAYOUT_SCENARIO="$scenario"
fi

stage_dir=""
if [[ -n "$screenshots" ]]; then
  mkdir -p "$screenshots"
  if [[ "$(uname -s)" == Darwin ]]; then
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
