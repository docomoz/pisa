#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

skip_pretest=0
changed_from=""
app_only=0
tests_only=0
with_tests=0
notarize=0
notarize_cli=0

usage() {
  print "Использование: $0 [--skip-pretest | --changed-from COMMIT] [--app-only] [--notarize] [--tests-only | --with-tests]"
}

while (( $# > 0 )); do
  case "$1" in
    --skip-pretest)
      skip_pretest=1
      shift
      ;;
    --changed-from)
      if (( $# < 2 )); then
        usage >&2
        exit 2
      fi
      changed_from="$2"
      shift 2
      ;;
    --app-only)
      app_only=1
      shift
      ;;
    --notarize)
      notarize=1
      notarize_cli=1
      shift
      ;;
    --tests-only)
      tests_only=1
      shift
      ;;
    --with-tests)
      with_tests=1
      shift
      ;;
    -h|--help)
      usage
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

if (( tests_only && with_tests )); then
  print -u2 "Параметры --tests-only и --with-tests нельзя использовать одновременно"
  exit 2
fi

if (( notarize_cli && tests_only )); then
  print -u2 "Параметры --notarize и --tests-only нельзя использовать одновременно"
  exit 2
fi

if (( ! tests_only )); then
  if [[ -f .signing.env ]]; then source .signing.env; fi
  if [[ "${PISA_NOTARIZE:-}" == "1" || "${PISA_NOTARIZE:-}" == "true" ]]; then
    notarize=1
  fi
  if (( notarize )); then
    if [[ "${PISA_SIGNING_IDENTITY:-}" != "Developer ID Application:"* ]]; then
      print -u2 "Для нотаризации укажите PISA_SIGNING_IDENTITY=\"Developer ID Application: ...\" в .signing.env или окружении"
      exit 1
    fi
    if [[ -z "${PISA_NOTARY_PROFILE:-}" ]]; then
      print -u2 "Для нотаризации укажите PISA_NOTARY_PROFILE в .signing.env или окружении (например: xcrun notarytool store-credentials \"pisa-notary\" --apple-id ... --team-id ... --password ...)"
      exit 1
    fi
  fi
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
build_and_sign_tests() {
  xcodebuild -project Pisa.xcodeproj -scheme PisaTests -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath build ARCHS=arm64 ONLY_ACTIVE_ARCH=YES build
  local tests_bundle="$PWD/build/Build/Products/Release/PisaTests.app"
  mkdir -p "$tests_bundle/Contents/Helpers" "$tests_bundle/Contents/Library/LaunchAgents"
  cp build/Build/Products/Release/pisa-mcp "$tests_bundle/Contents/Helpers/pisa-mcp"
  cp build/Build/Products/Release/pisa-mcp-agent "$tests_bundle/Contents/Helpers/pisa-mcp-agent"
  cp Resources/com.docomoz.pisa.mcp-agent.plist "$tests_bundle/Contents/Library/LaunchAgents/"

  local sparkle="$tests_bundle/Contents/Frameworks/Sparkle.framework/Versions/B"
  codesign --force --sign - "$sparkle/XPCServices/Installer.xpc"
  codesign --force --sign - --preserve-metadata=entitlements "$sparkle/XPCServices/Downloader.xpc"
  codesign --force --sign - "$sparkle/Autoupdate"
  codesign --force --sign - "$sparkle/Updater.app"
  codesign --force --sign - "$tests_bundle/Contents/Frameworks/Sparkle.framework"

  find "$tests_bundle/Contents/Frameworks" -maxdepth 1 -name '*.dylib' -print0 | while IFS= read -r -d '' library; do
    codesign --force --sign - "$library"
  done
  codesign --force --sign - "$tests_bundle/Contents/Helpers/pisa-mcp"
  codesign --force --sign - "$tests_bundle/Contents/Helpers/pisa-mcp-agent"
  codesign --force --sign - "$tests_bundle"
  codesign --verify --deep --strict "$tests_bundle"
}

package_args=()
dmg_args=()
if (( notarize )); then
  package_args+=(--notarize)
  dmg_args+=(--notarize)
fi

if (( ! tests_only )); then
  xcodebuild -project Pisa.xcodeproj -scheme Pisa -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath build ARCHS=arm64 ONLY_ACTIVE_ARCH=YES build
  ./scripts/package.sh "${package_args[@]}"
  if (( ! app_only )); then
    ./scripts/make-dmg.sh "${dmg_args[@]}"
  fi
  printf '%s\n' "Готово: $PWD/build/Build/Products/Release/Pisa.app"
fi

if (( tests_only || with_tests )); then
  build_and_sign_tests
  printf '%s\n' "Готово: $PWD/build/Build/Products/Release/PisaTests.app"
fi
