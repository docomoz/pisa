#!/bin/zsh
set -euo pipefail

allow_unnotarized=0
positional=()

usage() {
    print -u2 "Использование: $0 [--allow-unnotarized] <Pisa-версия-arm64.dmg> <заметки-к-релизу.md>"
}

while (( $# > 0 )); do
    case "$1" in
        --allow-unnotarized)
            allow_unnotarized=1
            shift
            ;;
        -h|--help)
            print "Использование: $0 [--allow-unnotarized] <Pisa-версия-arm64.dmg> <заметки-к-релизу.md>"
            exit 0
            ;;
        --)
            shift
            positional+=("$@")
            break
            ;;
        -*)
            print -u2 "Неизвестный параметр: $1"
            usage
            exit 1
            ;;
        *)
            positional+=("$1")
            shift
            ;;
    esac
done

if (( ${#positional[@]} != 2 )); then
    usage
    exit 1
fi
if [[ ! -f "${positional[1]}" || ! -f "${positional[2]}" ]]; then
    usage
    exit 1
fi

dmg="${positional[1]:A}"
notes="${positional[2]:A}"
cd "$(dirname "$0")/.."

sparkle="$PWD/build/SourcePackages/artifacts/sparkle/Sparkle/bin"
if [[ ! -x "$sparkle/generate_appcast" ]]; then
    print -u2 "Сначала запустите ./scripts/build.sh"
    exit 1
fi

scratch=$(mktemp -d)
mount_path="$scratch/mounted"
mounted=0
cleanup() {
    if (( mounted )); then
        hdiutil detach "$mount_path" -quiet || return
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT

mkdir "$mount_path" "$scratch/assets"
staged_dmg="$scratch/assets/${dmg:t}"
cp "$dmg" "$staged_dmg"
hdiutil attach "$staged_dmg" -mountpoint "$mount_path" -readonly -nobrowse -noautoopen >/dev/null
mounted=1
app="$mount_path/Pisa.app"
plist="$app/Contents/Info.plist"
codesign --verify --deep --strict "$app"

if (( ! allow_unnotarized )); then
    app_sig="$(codesign -dv --verbose=4 "$app" 2>&1)" || {
        print -u2 "Не удалось проверить подпись Pisa.app внутри образа (для локального пробного прогона без нотаризации используйте --allow-unnotarized)"
        exit 1
    }
    if ! grep -Fq 'Authority=Developer ID Application:' <<< "$app_sig" || \
       ! grep -Eq 'flags=0x[0-9a-fA-F]+\([^)]*runtime' <<< "$app_sig" || \
       ! grep -Fq 'Timestamp=' <<< "$app_sig"; then
        print -u2 "Pisa.app внутри образа должен быть подписан сертификатом Developer ID Application с Hardened Runtime и меткой времени (для локального пробного прогона используйте --allow-unnotarized)"
        exit 1
    fi

    if ! codesign --verify --verbose=2 "$staged_dmg"; then
        print -u2 "Подпись DMG не прошла проверку codesign (для локального пробного прогона используйте --allow-unnotarized)"
        exit 1
    fi
    dmg_sig="$(codesign -dv --verbose=4 "$staged_dmg" 2>&1)" || {
        print -u2 "Не удалось проверить подпись DMG (для локального пробного прогона используйте --allow-unnotarized)"
        exit 1
    }
    if ! grep -Fq 'Authority=Developer ID Application:' <<< "$dmg_sig" || \
       ! grep -Fq 'Timestamp=' <<< "$dmg_sig"; then
        print -u2 "DMG должен быть подписан сертификатом Developer ID Application с меткой времени (для локального пробного прогона используйте --allow-unnotarized)"
        exit 1
    fi

    if ! xcrun stapler validate "$app"; then
        print -u2 "К Pisa.app не прикреплена действующая квитанция нотаризации Apple (stapler validate). Для локального пробного прогона используйте --allow-unnotarized"
        exit 1
    fi
    if ! xcrun stapler validate "$staged_dmg"; then
        print -u2 "К DMG не прикреплена действующая квитанция нотаризации Apple (stapler validate). Для локального пробного прогона используйте --allow-unnotarized"
        exit 1
    fi

    if ! spctl --assess --type execute --verbose=4 "$app"; then
        print -u2 "Pisa.app не прошёл проверку Gatekeeper (spctl). Для локального пробного прогона используйте --allow-unnotarized"
        exit 1
    fi
    if ! spctl --assess --type open --context context:primary-signature --verbose=4 "$staged_dmg"; then
        print -u2 "DMG не прошёл проверку Gatekeeper (spctl). Для локального пробного прогона используйте --allow-unnotarized"
        exit 1
    fi
fi
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
build_number=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
public_key=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$plist")
if [[ ! "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' || ! "$build_number" =~ '^[0-9]+$' ||
      "${dmg:t}" != "Pisa-$version-arm64.dmg" || "$(lipo -archs "$app/Contents/MacOS/Pisa")" != arm64 ]]; then
    print -u2 "Имя образа, версия или архитектура приложения не подходят для релиза"
    exit 1
fi
if [[ "$("$sparkle/generate_keys" --account pisya -p)" != "$public_key" ]]; then
    print -u2 "Ключ Sparkle в связке ключей не совпадает с открытым ключом в образе"
    exit 1
fi
hdiutil detach "$mount_path" -quiet
mounted=0

asset_url="https://github.com/docomoz/pisa/releases/download/v$version/"
cp "$notes" "${staged_dmg:r}.md"
"$sparkle/generate_appcast" --account pisya --maximum-deltas 0 --embed-release-notes \
    --link https://github.com/docomoz/pisa/releases/latest --download-url-prefix "$asset_url" "$scratch/assets"
feed="$scratch/assets/pisa-updates.xml"
"$sparkle/sign_update" --account pisya --verify "$feed"

# Installed copies with the previous bundle ID need a manual migration.
for legacy_name in appcast.xml pisa-appcast.xml; do
legacy_feed="$scratch/$legacy_name"
cat > "$legacy_feed" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Pisa</title>
    <link>https://getpisa.app/</link>
    <description>Переход на Pisa</description>
    <item>
      <title>Pisa $version</title>
      <sparkle:version>$build_number</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <link>https://getpisa.app/migration</link>
      <description><![CDATA[<p>Вышла Pisa с исправленным системным идентификатором. Установите новую версию вручную и перенесите библиотеку по инструкции.</p>]]></description>
    </item>
  </channel>
</rss>
EOF
"$sparkle/sign_update" --account pisya "$legacy_feed"
"$sparkle/sign_update" --account pisya --verify "$legacy_feed"
done


sha256=$(shasum -a 256 "$staged_dmg" | cut -d ' ' -f 1)
sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$sha256/g" \
    packaging/homebrew/pisa.rb.in > "$scratch/pisa.rb"
ruby -c "$scratch/pisa.rb"

out="$PWD/build/release-v$version"
mkdir -p "$out"
cp "$staged_dmg" "$feed" "$scratch/appcast.xml" "$scratch/pisa-appcast.xml" "$scratch/pisa.rb" "$out/"
printf '%s  %s\n' "$sha256" "${dmg:t}" > "$out/SHA256SUMS"
print "Готово: $out"
