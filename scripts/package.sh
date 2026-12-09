#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

notarize=0
usage() {
    print "Использование: $0 [--notarize]"
}

while (( $# > 0 )); do
    case "$1" in
        --notarize)
            notarize=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            print -u2 "Неизвестный параметр: $1"
            usage >&2
            exit 1
            ;;
    esac
done

app_bundle="$PWD/build/Build/Products/Release/Pisa.app"
mkdir -p "$app_bundle/Contents/Helpers" "$app_bundle/Contents/Library/LaunchAgents" "$app_bundle/Contents/Resources/Licenses"
cp build/Build/Products/Release/pisa-mcp "$app_bundle/Contents/Helpers/"
cp build/Build/Products/Release/pisa-mcp-agent "$app_bundle/Contents/Helpers/"
cp Resources/com.docomoz.pisa.mcp-agent.plist "$app_bundle/Contents/Library/LaunchAgents/"
python3 - <<'PY'
from pathlib import Path
import plistlib
import re
import shutil

contents = Path('build/Build/Products/Release/Pisa.app/Contents')

with (contents / 'Info.plist').open('rb') as source:
    app_info = plistlib.load(source)
app_version = (str(app_info['CFBundleShortVersionString']), str(app_info['CFBundleVersion']))
for helper_plist, helper_name, expected_bundle_id in (
    (Path('Resources/PisaMCP-Info.plist'), 'pisa-mcp', 'com.docomoz.pisa.mcp'),
    (Path('Resources/PisaMCPAgent-Info.plist'), 'pisa-mcp-agent', 'com.docomoz.pisa.mcp-agent'),
):
    with helper_plist.open('rb') as source:
        helper_info = plistlib.load(source)
    helper_version = (str(helper_info['CFBundleShortVersionString']), str(helper_info['CFBundleVersion']))
    if helper_version != app_version:
        raise SystemExit(f'{helper_plist} version {helper_version} does not match Pisa.app {app_version}')
    raw = (contents / 'Helpers' / helper_name).read_bytes()
    embedded = None
    for match in re.finditer(rb'<\?xml[^>]*>\s*<!DOCTYPE plist[\s\S]*?</plist>', raw):
        try:
            candidate = plistlib.loads(match.group(0))
        except plistlib.InvalidFileException:
            continue
        if isinstance(candidate, dict) and candidate.get('CFBundleIdentifier') == expected_bundle_id:
            embedded = candidate
            break
    if embedded is None:
        raise SystemExit(f'Missing embedded Info.plist in {helper_name}')
    embedded_version = (str(embedded.get('CFBundleShortVersionString')), str(embedded.get('CFBundleVersion')))
    if embedded_version != app_version:
        raise SystemExit(f'Embedded Info.plist version in {helper_name} ({embedded_version}) does not match Pisa.app {app_version}')

# Sparkle loads its own localization table. Adapt the Russian update prompts
# to Pisa before signing the embedded framework.
strings = contents / 'Frameworks/Sparkle.framework/Resources/ru.lproj/Sparkle.strings'
with strings.open('rb') as source:
    translations = plistlib.load(source)
overrides = {
    '%@ %@ is currently the newest version available.':
        'В настоящий момент %1$@ %2$@ является новейшей версией',
    '%@ %@ is currently the newest version available.\n(You are currently running version %@.)':
        'В настоящий момент %1$@ %2$@ является новейшей версией\n(У вас установлена %3$@)',
    '%1$@ can’t be updated because it was opened from a read-only or a temporary location.':
        'Не удаётся обновить %1$@ с тома, предназначенного только для чтения',
    'An error occurred while parsing the update feed.':
        'Произошла ошибка при извлечении канала обновления',
    'Use Finder to copy %1$@ to the Applications folder, relaunch it from there, and try again.':
        'Переместите %1$@ в папку «Программы», перезапустите его оттуда и повторите попытку',
    '%@ %@ is now available—you have %@. Would you like to download it now?':
        '%1$@ %2$@ теперь доступна. У вас версия %3$@. Хотите загрузить её сейчас?',
    '%1$@ %2$@ has been downloaded and is ready to use! Would you like to install it and relaunch %1$@ now?':
        '%1$@ %2$@ загружена. Хотите установить её и перезапустить %1$@?',
}
for key, translation in overrides.items():
    if key not in translations:
        raise SystemExit(f'Missing Sparkle localization key: {key}')
    translations[key] = translation
with strings.open('wb') as target:
    plistlib.dump(translations, target, fmt=plistlib.FMT_BINARY)

out = contents / 'Resources/Licenses'
roots = [Path('Vendor/mlx-audio-swift'), Path('Vendor/Sherpa'), Path('Vendor/WebRTCAEC'), Path('Vendor/SpeexDSP')]
checkouts = Path('build/SourcePackages/checkouts')
if checkouts.exists(): roots += list(checkouts.iterdir())
roots.append(Path('build/SourcePackages/artifacts/sparkle/Sparkle'))
for root in roots:
    for pattern in ('LICENSE*', 'COPYING*', 'NOTICE*', 'PATENTS', 'AUTHORS', '*-LICENSE', '*-NOTICE', 'ONNX-RUNTIME-LICENSE'):
        for source in root.glob(pattern):
            if source.is_file(): shutil.copyfile(source, out / (root.name + '-' + source.name))
PY
# Local identity is optional and must never be committed (contains machine-specific paths).
if [[ -f .signing.env ]]; then source .signing.env; fi
if [[ "${PISA_NOTARIZE:-}" == "1" || "${PISA_NOTARIZE:-}" == "true" ]]; then
    notarize=1
fi

notary_keychain_args=()
if (( notarize )); then
    if [[ "${PISA_SIGNING_IDENTITY:-}" != "Developer ID Application:"* ]]; then
        print -u2 "Для нотаризации укажите PISA_SIGNING_IDENTITY=\"Developer ID Application: ...\" в .signing.env или окружении"
        exit 1
    fi
    if [[ -z "${PISA_NOTARY_PROFILE:-}" ]]; then
        print -u2 "Для нотаризации укажите PISA_NOTARY_PROFILE в .signing.env или окружении (например: xcrun notarytool store-credentials \"pisa-notary\" --apple-id ... --team-id ... --password ...)"
        exit 1
    fi
    if [[ -n "${PISA_NOTARY_KEYCHAIN:-}" ]]; then
        notary_keychain_args=(--keychain "$PISA_NOTARY_KEYCHAIN")
    fi
fi

sign_args=(--sign "${PISA_SIGNING_IDENTITY:--}")
if [[ -n "${PISA_SIGNING_KEYCHAIN:-}" ]]; then
    sign_args+=(--keychain "$PISA_SIGNING_KEYCHAIN")
fi
if [[ "${PISA_SIGNING_IDENTITY:--}" == "Developer ID Application:"* ]]; then
    sign_args+=(--options runtime --timestamp)
fi

# Sparkle's installer leaves the app sandbox to replace the installed bundle.
sparkle="$app_bundle/Contents/Frameworks/Sparkle.framework/Versions/B"
codesign --force "${sign_args[@]}" "$sparkle/XPCServices/Installer.xpc"
codesign --force "${sign_args[@]}" --preserve-metadata=entitlements "$sparkle/XPCServices/Downloader.xpc"
codesign --force "${sign_args[@]}" "$sparkle/Autoupdate"
codesign --force "${sign_args[@]}" "$sparkle/Updater.app"
codesign --force "${sign_args[@]}" "$app_bundle/Contents/Frameworks/Sparkle.framework"

# Sign every bundled native component with the same optional release identity.
for library in "$app_bundle"/Contents/Frameworks/*.dylib(N); do
    codesign --force "${sign_args[@]}" "$library"
done
codesign --force "${sign_args[@]}" "$app_bundle/Contents/Helpers/pisa-mcp"
codesign --force "${sign_args[@]}" --entitlements Resources/PisaMCPAgent.entitlements "$app_bundle/Contents/Helpers/pisa-mcp-agent"
codesign --force "${sign_args[@]}" --entitlements Resources/Pisa.entitlements "$app_bundle"
codesign --verify --deep --strict "$app_bundle"

if (( notarize )); then
    notary_tmp=$(mktemp -d "${TMPDIR:-/tmp}/pisa-notarize-app.XXXXXX")
    cleanup_notary() {
        rm -rf "$notary_tmp"
    }
    trap cleanup_notary EXIT
    tmp_zip="$notary_tmp/Pisa.app.zip"
    ditto -c -k --keepParent "$app_bundle" "$tmp_zip"
    xcrun notarytool submit "$tmp_zip" --keychain-profile "$PISA_NOTARY_PROFILE" "${notary_keychain_args[@]}" --wait
    xcrun stapler staple "$app_bundle"
    xcrun stapler validate "$app_bundle"
    spctl --assess --type execute --verbose=4 "$app_bundle"
fi
