---
name: pisa-release
description: Use when the user asks to cut or publish a Pisa release (e.g., "давай выпустим релиз", "давай выпустим релиз Pisa", "выпустим версию X.Y.Z"). Covers version selection, pre-release checks, Developer ID signing and Apple notarization, Sparkle appcast/Homebrew generation, verification, GitHub Release, Homebrew tap update, and website deployment.
---

# Выпуск релиза Pisa

Запуск: `$pisa-release` или запрос на выпуск новой версии (например, «давай выпустим релиз Pisa», «выпустим версию X.Y.Z»).
Справочные детали и первичная настройка окружения описаны в `docs/releasing.md` и `website/deploy/README.md`.

## 1. Определение проекта и версии

1. Если проект не указан явно, определи его по текущей рабочей директории (`Pisa`) или уточни у пользователя.
2. Проверь текущую версию и номер сборки в `Resources/Info.plist` (`CFBundleShortVersionString`, `CFBundleVersion`) и коммиты с последнего тега (`git describe --tags --abbrev=0`).
3. Если целевая версия не названа явно и есть выбор (patch vs minor/major) либо в репозитории есть активные незамёрженные ветки/треды, коротко уточни целевую версию и состав релиза до начала сборки.

## 2. Подготовка `main` и версии

1. Убедись, что `origin/main` синхронизирован, рабочий каталог чист и все нужные изменения уже в `main`.
2. Если требуется поднять `major` или `minor` (например, `1.0.0` или `1.1.0`), обнови `CFBundleShortVersionString` в `Resources/Info.plist`, проиндексируй файл и закоммить в `main` — установленный хук `scripts/versioning/bump.py` сохранит новый `major.minor` и сам увеличит `CFBundleVersion`.

## 3. Сборка, подпись и нотаризация (на Mac)

1. Требования на Mac:
   - локальный `.signing.env` в корне репозитория (`PISA_SIGNING_IDENTITY="Developer ID Application: Maksim Berezkin (7588L9L5P4)"`, `PISA_NOTARY_PROFILE="pisa-notary"`);
   - сертификат `Developer ID Application` в `login` Keychain;
   - закрытый ключ Sparkle в связке ключей (`--account pisya`).
2. По правилу `AGENTS.md` сначала проверь наличие готовой подтверждённой сборки целевого коммита с тем же снимком исходников, зависимостей и ресурсов и успешным полным Pretest; если такой сборки нет, запусти:
   ```sh
   ./scripts/build.sh --notarize
   ```
   Скрипт выполнит полный Pretest, соберёт релиз, подпишет его Developer ID, отправит на нотаризацию Apple и выполнит `xcrun stapler` и проверку `spctl` для `Pisa.app` и `.dmg`.
3. Если агент запущен на Linux-сервере BB, команды на Mac в `~/Projects/pisa` можно выполнять напрямую на подключённом MacBook Air Максима через `bb terminal run --machine host_dbbj67z8z2`. Если доступа к `host_dbbj67z8z2` нет, подготовь коммит версии, заметки к релизу и необходимые правки в репозитории, а команды сборки, нотаризации и публикации выдай готовым блоком для выполнения на Mac.

## 4. Release notes и артефакты релиза

1. Подготовь понятные пользовательские release notes на русском языке по реальным коммитам в `main` с последнего тега (не включай функции из отдельных веток вроде `beta`, которых нет в `main`).
2. Собери пакет артефактов для публикации:
   ```sh
   ./scripts/prepare-release.sh build/Pisa-<VERSION>-arm64.dmg <notes.md>
   ```
   Скрипт проверит подпись `Developer ID Application`, Hardened Runtime, `xcrun stapler validate` и `spctl` для `Pisa.app` и `.dmg`, а также сгенерирует `pisa-updates.xml`, legacy-фиды (`pisa-appcast.xml`, `appcast.xml`), формулу Homebrew `pisa.rb` и `SHA256SUMS` в `build/release-v<VERSION>/`.

## 5. Обязательная проверка перед публикацией

1. Проверь `spctl --assess` и `xcrun stapler validate` для итоговых `.dmg` и `Pisa.app`, первый запуск `Pisa.app` из смонтированного DMG без снятия карантина через `xattr`, а также базовый сценарий записи, распознавания и MCP.
2. При смене подписи или мажорной версии обязательно проверь живое обновление через Sparkle поверх предыдущей установленной версии.

## 6. Публикация (сразу после успешных проверок)

По запросу «давай выпустим релиз» / «выпустим версию X.Y.Z» публикуй GitHub Release, обновление `docomoz/homebrew-tap` и сайт сразу после прохождения сборки, нотаризации и всех проверок без промежуточного подтверждения. Останавливайся на согласование release notes только если пользователь явно попросил сначала показать или поправить release notes, либо при сбое проверок или неоднозначности версии.

1. Создай черновик GitHub Release на точном коммите сборки со всеми файлами из `build/release-v<VERSION>/`, кроме `pisa.rb`:
   ```sh
   gh release create v<VERSION> --draft --target <COMMIT> --title "Pisa <VERSION>" \
     --notes-file <notes.md> \
     build/release-v<VERSION>/Pisa-<VERSION>-arm64.dmg \
     build/release-v<VERSION>/pisa-updates.xml \
     build/release-v<VERSION>/pisa-appcast.xml \
     build/release-v<VERSION>/appcast.xml \
     build/release-v<VERSION>/SHA256SUMS
   ```
   После проверки черновика опубликуй релиз и отметь его как **Latest**.
2. Обнови `docomoz/homebrew-tap`: скопируй `build/release-v<VERSION>/pisa.rb` в `Casks/pisa.rb`, проверь формулу командой `brew audit --cask --strict --online docomoz/tap/pisa` и отправь изменения в tap.
3. Если в релиз входят изменения сайта (`website/`), прогони `npm --prefix website test`, собери архив `node website/scripts/package-vps.mjs /tmp/pisa-site.tar.gz` и выкати его на VPS `getpisa.app` по инструкции `website/deploy/README.md`. С Linux-сервера BB деплой на `getpisa.app` (`root@152.228.96.148`, `HostKeyAlias=pisya.app`, ключ `~/.ssh/pisya-site`) можно выполнять напрямую через `bb terminal run --machine host_dbbj67z8z2`: передать архив со сверкой `sha256`, запустить `deploy/install.sh`, проверить `http://127.0.0.1:4174/` и `http://127.0.0.1:4174/download`, и при сбое откатить симлинк `current` на предыдущий релиз. После успешного локального прогона на VPS обязательно проверь `https://getpisa.app/` снаружи: HTTP/1.1 `HEAD` с `User-Agent: TelegramBot (like TwitterBot)` для `/` и `assets/og-image.png` (`200`, точный `Content-Length`, без `Transfer-Encoding: chunked`), а также TLS 1.2 RSA handshake (`ECDHE-RSA-AES128-GCM-SHA256`) и цепочку сертификата до `ISRG Root X1`.

## 7. Бета-релиз в канал `beta`

1. Скачай действующий стабильный `pisa-updates.xml` из последнего стабильного релиза (`gh release download <LATEST_TAG> -p pisa-updates.xml -O /tmp/stable-pisa-updates.xml`).
2. Собери и нотаризуй DMG на ветке `beta` (`./scripts/build.sh --notarize`) и сформируй объединённый подписанный appcast:
   ```sh
   ./scripts/prepare-release.sh --channel beta --base-feed /tmp/stable-pisa-updates.xml build/Pisa-<VERSION>-arm64.dmg <beta-notes.md>
   ```
3. Опубликуй GitHub **Pre-release** (`gh release create v<VERSION>-beta --prerelease ...` с `Pisa-<VERSION>-arm64.dmg` и `SHA256SUMS`), а затем обнови только `pisa-updates.xml` в текущем **Latest**-релизе (`gh release upload <LATEST_TAG> build/release-v<VERSION>-beta/pisa-updates.xml --clobber`). Homebrew tap и пометку **Latest** не меняй.

## 8. Границы

- Не пушь временные ветки `bb/thr_*` в публичный репозиторий; коммить и пушь в `origin/main` с последующей синхронизацией worktree.
- Не публикуй GitHub Release, не обновляй Homebrew tap и не выкатывай сайт до завершения сборки, нотаризации и всех обязательных проверок.
- Останавливайся на согласование release notes перед публикацией только если пользователь явно попросил сначала показать/поправить их, либо при сбое проверок или неоднозначности версии.
