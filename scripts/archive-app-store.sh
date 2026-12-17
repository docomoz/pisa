#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

mode="archive"
build_number_override=""
skip_prepare=0

usage() {
  print "Использование: $0 [--archive-only | --export | --upload] [--build-number N] [--skip-prepare]"
}

while (( $# > 0 )); do
  case "$1" in
    --archive-only)
      mode="archive"
      shift
      ;;
    --export)
      mode="export"
      shift
      ;;
    --upload)
      mode="upload"
      shift
      ;;
    --build-number)
      if (( $# < 2 )); then
        usage >&2
        exit 2
      fi
      build_number_override="$2"
      shift 2
      ;;
    --skip-prepare)
      skip_prepare=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      print -u2 "Неизвестный параметр: $1"
      usage >&2
      exit 2
      ;;
  esac
done

if ! xcrun --sdk macosx --show-sdk-platform-path >/dev/null 2>&1; then
  xcode_app=$(mdfind 'kMDItemCFBundleIdentifier == "com.apple.dt.Xcode"' | head -n 1 || true)
  if [[ -z "$xcode_app" && -d /Applications/Xcode.app ]]; then
    xcode_app=/Applications/Xcode.app
  fi
  if [[ -n "$xcode_app" && -d "$xcode_app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="$xcode_app/Contents/Developer"
  fi
fi

if (( ! skip_prepare )); then
  ./scripts/prepare-dependencies.sh
fi

version_info=$(python3 - <<'PY'
import plistlib
from pathlib import Path
with Path('Resources/Info.plist').open('rb') as f:
    info = plistlib.load(f)
print(info['CFBundleShortVersionString'], info['CFBundleVersion'])
PY
)
short_version="${version_info%% *}"
build_version="${build_number_override:-${version_info##* }}"

archive_dir="$PWD/build/appstore"
archive_path="$archive_dir/PisaStore-${short_version}-${build_version}.xcarchive"
derived_data="$PWD/build/DerivedData-AppStore"
rm -rf "$archive_path"
mkdir -p "$archive_dir"

print "Архивирую PisaAppStore ${short_version} (${build_version})..."
xcodebuild \
  -project Pisa.xcodeproj \
  -scheme PisaAppStore \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$derived_data" \
  -archivePath "$archive_path" \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=NO \
  MARKETING_VERSION="$short_version" \
  CURRENT_PROJECT_VERSION="$build_version" \
  archive

app_path="$archive_path/Products/Applications/PisaStore.app"
if [[ ! -d "$app_path" ]]; then
  print -u2 "Не найдено приложение в архиве: $app_path"
  exit 1
fi

print "Проверяю состав, Info.plist, entitlements и подпись архива..."
python3 - "$app_path" "$short_version" "$build_version" <<'PY'
import plistlib
import subprocess
import sys
from pathlib import Path

app = Path(sys.argv[1])
expected_short = sys.argv[2]
expected_build = sys.argv[3]
contents = app / 'Contents'

errors = []

forbidden_paths = [
    contents / 'Frameworks/Sparkle.framework',
    contents / 'Helpers/pisa-mcp',
    contents / 'Helpers/pisa-mcp-agent',
    contents / 'Library/LaunchAgents',
]
for path in forbidden_paths:
    if path.exists():
        errors.append(f'Forbidden MAS artifact present: {path.relative_to(app)}')

required_paths = [
    contents / 'Frameworks/libsherpa-onnx-c-api.dylib',
    contents / 'Frameworks/libonnxruntime.dylib',
    contents / 'Resources/PrivacyInfo.xcprivacy',
    contents / 'Resources/Licenses',
    contents / 'Resources/models.json',
    contents / 'Resources/title-model.json',
    contents / 'Resources/silero_vad.onnx',
]
for path in required_paths:
    if not path.exists():
        errors.append(f'Missing required MAS artifact: {path.relative_to(app)}')

licenses_dir = contents / 'Resources/Licenses'
if licenses_dir.is_dir():
    license_files = list(licenses_dir.iterdir())
    if not license_files:
        errors.append('Resources/Licenses directory is empty')
    sparkle_licenses = [p.name for p in license_files if p.name.lower().startswith('sparkle')]
    if sparkle_licenses:
        errors.append(f'Sparkle licenses leaked into MAS bundle: {sparkle_licenses}')

metallibs = list(app.rglob('default.metallib'))
mlx_metallibs = [p for p in metallibs if 'mlx-swift_Cmlx' in str(p)]
if not mlx_metallibs:
    errors.append(f'Missing mlx-swift_Cmlx default.metallib (found metallibs: {[str(p.relative_to(app)) for p in metallibs]})')

with (contents / 'Info.plist').open('rb') as f:
    info = plistlib.load(f)

if info.get('CFBundleIdentifier') != 'com.docomoz.pisa.mas':
    errors.append(f"Unexpected CFBundleIdentifier: {info.get('CFBundleIdentifier')}")
if str(info.get('CFBundleShortVersionString')) != expected_short:
    errors.append(f"CFBundleShortVersionString {info.get('CFBundleShortVersionString')} != {expected_short}")
if str(info.get('CFBundleVersion')) != expected_build:
    errors.append(f"CFBundleVersion {info.get('CFBundleVersion')} != {expected_build}")
if info.get('LSApplicationCategoryType') != 'public.app-category.productivity':
    errors.append(f"Unexpected LSApplicationCategoryType: {info.get('LSApplicationCategoryType')}")
if info.get('CFBundleIconName') != 'AppIcon':
    errors.append(f"Unexpected CFBundleIconName: {info.get('CFBundleIconName')}")

su_keys = [k for k in info.keys() if k.startswith('SU')]
if su_keys:
    errors.append(f'Sparkle Info.plist keys leaked into MAS bundle: {su_keys}')

schemes = []
for entry in info.get('CFBundleURLTypes', []):
    schemes.extend(entry.get('CFBundleURLSchemes', []))
if schemes != ['pisa-store']:
    errors.append(f'Unexpected URL schemes: {schemes}')

ent_proc = subprocess.run(
    ['codesign', '-d', '--entitlements', '-', '--xml', str(app)],
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    check=False,
)
if ent_proc.returncode != 0:
    errors.append(f'Could not inspect entitlements: {ent_proc.stderr.decode("utf-8", "replace")}')
else:
    ent = plistlib.loads(ent_proc.stdout)
    for key in (
        'com.apple.security.app-sandbox',
        'com.apple.security.network.client',
        'com.apple.security.network.server',
        'com.apple.security.device.audio-input',
        'com.apple.security.device.microphone',
        'com.apple.security.files.user-selected.read-write',
        'com.apple.security.files.bookmarks.app-scope',
    ):
        if ent.get(key) is not True:
            errors.append(f'Missing or false entitlement: {key}')
    for key in ent.keys():
        if 'temporary-exception' in key:
            errors.append(f'Forbidden temporary exception entitlement: {key}')
        if key == 'com.apple.security.application-groups':
            errors.append('Unexpected application-groups entitlement in MAS build')

if errors:
    for err in errors:
        print('ERROR:', err, file=sys.stderr)
    sys.exit(1)

print('MAS archive validation OK:')
print('  Bundle ID:', info['CFBundleIdentifier'])
print('  Version:', f"{info['CFBundleShortVersionString']} ({info['CFBundleVersion']})")
print('  MLX metallib:', [str(p.relative_to(app)) for p in mlx_metallibs])
print('  Licenses:', len(list(licenses_dir.iterdir())), 'files')
PY

codesign --verify --deep --strict "$app_path"
print "Готов архив: $archive_path"

if [[ "$mode" == "export" || "$mode" == "upload" ]]; then
  export_dir="$archive_dir/export-${short_version}-${build_version}"
  export_plist="$archive_dir/ExportOptions-${mode}.plist"
  rm -rf "$export_dir"
  cat > "$export_plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>destination</key>
	<string>${mode}</string>
	<key>installerSigningCertificate</key>
	<string>3rd Party Mac Developer Installer</string>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
	<key>method</key>
	<string>app-store-connect</string>
	<key>provisioningProfiles</key>
	<dict>
		<key>com.docomoz.pisa.mas</key>
		<string>Pisa Store Mac App Store</string>
	</dict>
	<key>signingCertificate</key>
	<string>Apple Distribution</string>
	<key>signingStyle</key>
	<string>manual</string>
	<key>teamID</key>
	<string>7588L9L5P4</string>
	<key>uploadSymbols</key>
	<true/>
</dict>
</plist>
EOF
  print "Выполняю exportArchive (${mode})..."
  xcodebuild \
    -exportArchive \
    -archivePath "$archive_path" \
    -exportPath "$export_dir" \
    -exportOptionsPlist "$export_plist"
  print "Готово (${mode}): $export_dir"
fi
