#!/bin/bash

ensure_macos_xcode() {
  if [[ "$(uname -s)" != Darwin ]]; then
    printf '%s\n' 'BLOCKED: native probes require macOS AppKit/SwiftUI and a WindowServer session' >&2
    exit 77
  fi
  if ! xcrun --sdk macosx --show-sdk-platform-path >/dev/null 2>&1; then
    local xcode
    xcode="$(mdfind 'kMDItemCFBundleIdentifier == "com.apple.dt.Xcode"' | head -n 1 || true)"
    if [[ -z "$xcode" && -d /Applications/Xcode.app ]]; then
      xcode=/Applications/Xcode.app
    fi
    if [[ -z "$xcode" || ! -d "$xcode/Contents/Developer" ]]; then
      printf '%s\n' 'BLOCKED: this test requires Xcode with SwiftUI compiler plugins' >&2
      exit 77
    fi
    export DEVELOPER_DIR="$xcode/Contents/Developer"
    if ! xcrun --sdk macosx --show-sdk-platform-path >/dev/null 2>&1; then
      printf '%s\n' 'BLOCKED: this test requires Xcode with SwiftUI compiler plugins' >&2
      exit 77
    fi
  fi
}

build_cached_probe() {
  local name="$1"
  shift

  ensure_macos_xcode

  local flags=()
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == "--" ]]; then
      shift
      break
    fi
    flags+=("$1")
    shift
  done
  local sources=("$@")

  local root="${PISA_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
  local sdk platform plugin_path swift_version hash cache_dir binary tmp_binary
  sdk="$(xcrun --sdk macosx --show-sdk-path)"
  platform="$(xcrun --sdk macosx --show-sdk-platform-path)"
  plugin_path="$platform/Developer/usr/lib/swift/host/plugins"
  swift_version="$(xcrun --sdk macosx swiftc --version | head -n 1)"

  hash="$({
    printf '%s\n' "$swift_version"
    printf '%s\0' ${flags[@]+"${flags[@]}"}
    shasum -a 256 "${sources[@]}"
  } | shasum -a 256 | awk '{print $1}')"

  cache_dir="$root/build/native-probes"
  mkdir -p "$cache_dir"
  binary="$cache_dir/$name-$hash"

  if [[ ! -x "$binary" ]]; then
    rm -f "$cache_dir/$name"-*
    tmp_binary="$cache_dir/.$name-$hash.tmp.$$"
    if ! xcrun --sdk macosx swiftc \
      -swift-version 5 \
      -target "$(uname -m)-apple-macosx15.0" \
      -sdk "$sdk" \
      -plugin-path "$plugin_path" \
      ${flags[@]+"${flags[@]}"} \
      "${sources[@]}" \
      -o "$tmp_binary"; then
      rm -f "$tmp_binary"
      return 1
    fi
    mv -f "$tmp_binary" "$binary"
  fi

  PROBE_BINARY="$binary"
}
