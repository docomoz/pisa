#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

skip_pretest=0
changed_from=""
app_only=0

while (( $# > 0 )); do
  case "$1" in
    --skip-pretest)
      skip_pretest=1
      shift
      ;;
    --changed-from)
      if (( $# < 2 )); then
        print -u2 "Использование: $0 [--skip-pretest | --changed-from COMMIT] [--app-only]"
        exit 2
      fi
      changed_from="$2"
      shift 2
      ;;
    --app-only)
      app_only=1
      shift
      ;;
    -h|--help)
      print "Использование: $0 [--skip-pretest | --changed-from COMMIT] [--app-only]"
      exit 0
      ;;
    *)
      print -u2 "Неизвестный параметр: $1"
      exit 2
      ;;
  esac
done

if (( skip_pretest )) && [[ -n "$changed_from" ]]; then
  print -u2 "Параметры --skip-pretest и --changed-from нельзя использовать одновременно"
  exit 2
fi

if ! xcrun --sdk macosx --show-sdk-platform-path >/dev/null 2>&1; then
  xcode_app=$(mdfind 'kMDItemCFBundleIdentifier == "com.apple.dt.Xcode"' | head -n 1 || true)
  if [[ -z "$xcode_app" && -d /Applications/Xcode.app ]]; then
    xcode_app=/Applications/Xcode.app
  fi
  if [[ -n "$xcode_app" && -d "$xcode_app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="$xcode_app/Contents/Developer"
  fi
fi

if (( ! skip_pretest )); then
  if [[ -n "$changed_from" ]]; then
    python3 scripts/pretest.py --changed-from "$changed_from"
  else
    python3 scripts/pretest.py
  fi
fi

git submodule update --init --recursive
if [[ ! -f Vendor/Sherpa/lib/libonnxruntime.dylib ]]; then ./scripts/setup-runtime.sh; fi
for patch in mlx-audio-fft.patch mlx-audio-qwen-prefill.patch mlx-audio-qwen-encoder-reuse.patch mlx-audio-qwen-async-decode.patch mlx-audio-parakeet-streaming-cast.patch mlx-audio-qwen-streaming-load.patch; do
  if git -C Vendor/mlx-audio-swift apply --check "../../patches/$patch" 2>/dev/null; then
    git -C Vendor/mlx-audio-swift apply "../../patches/$patch"
  elif ! git -C Vendor/mlx-audio-swift apply --reverse --check "../../patches/$patch" 2>/dev/null; then
    print -u2 "Не удалось применить исправление зависимости: $patch"
    exit 1
  fi
done
cp dependencies.resolved.json Vendor/mlx-audio-swift/Package.resolved
xcodegen generate
xcodebuild -project Pisa.xcodeproj -scheme Pisa -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath build ARCHS=arm64 ONLY_ACTIVE_ARCH=YES build
./scripts/package.sh
if (( ! app_only )); then
  ./scripts/make-dmg.sh
fi
printf '%s\n' "Готово: $PWD/build/Build/Products/Release/Pisa.app"
