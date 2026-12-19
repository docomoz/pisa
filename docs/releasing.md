# Выпуск Pisa

DMG для Apple Silicon, подписанный список обновлений Sparkle и контрольная сумма публикуются вместе в GitHub Releases. Homebrew устанавливает тот же DMG через [docomoz/tap](https://github.com/docomoz/homebrew-tap). Встроенное обновление работает для обоих способов установки.

## Первичная настройка Mac для подписи и нотаризации

1. Установите сертификат `Developer ID Application` в связку ключей Mac и один раз сохраните учётные данные Apple для `notarytool`:

   ```sh
   xcrun notarytool store-credentials "pisa-notary" \
     --apple-id "apple-id@example.com" \
     --team-id "TEAMID1234" \
     --password "app-specific-password"
   ```

2. Создайте локальный файл `.signing.env` в корне репозитория (он добавлен в `.gitignore` и не должен попадать в коммиты):

   ```sh
   export PISA_SIGNING_IDENTITY="Developer ID Application: Ваше Имя (TEAMID1234)"
   export PISA_NOTARY_PROFILE="pisa-notary"
   # Необязательно, если сертификат или профиль лежат в отдельной связке ключей:
   # export PISA_SIGNING_KEYCHAIN="$HOME/Library/Keychains/signing.keychain-db"
   # export PISA_NOTARY_KEYCHAIN="$HOME/Library/Keychains/notary.keychain-db"
   ```

   Переменная `PISA_NOTARY_KEYCHAIN` задаётся только в том случае, если профиль `notarytool` сохранён в отдельной связке ключей. Она не наследует значение `PISA_SIGNING_KEYCHAIN`.

## Подготовка версии

Перед созданием новой рабочей копии найдите готовые сборки целевого коммита и результаты их проверок, в том числе в других рабочих деревьях и недавних задачах. Проверьте происхождение артефакта, версию и номер сборки, снимок исходников, зависимостей и ресурсов и отчёт об успешном полном Pretest. Если всё совпадает и артефакт подходит для выпуска, используйте готовый DMG и существующие результаты без повторной сборки и прогона тестов. Отдельно проверьте то, что необходимо для публикации, включая подпись, нотаризацию и подготовку файлов обновления.

Если подходящей сборки или подтверждений нет, подготовьте сборку через `./scripts/build.sh --notarize` с полным Pretest. Если на том же снимке исходников, зависимостей и ресурсов уже есть подтверждённый прогон полного Pretest, можно повторно использовать его результаты и запустить сборку с флагом `--skip-pretest`. При возможности используйте безопасную исходную рабочую копию для повторного использования совместимых результатов компиляции. Не меняйте чужие незавершённые правки; если безопасно использовать существующую копию нельзя, подготовьте отдельную. Простое копирование каталога `build` в другой путь не гарантирует сохранения инкрементального кэша.

1. Проверьте номер версии и сборки в `Resources/Info.plist`: установленный Git-хук (`scripts/versioning/bump.py`) увеличивает их при коммите. Sparkle определяет порядок обновлений по `CFBundleVersion`. Для повышения major или minor версии (например, до `1.0.0`) задайте `CFBundleShortVersionString` равным `1.0.0` в `Resources/Info.plist`, проиндексируйте файл (`git add Resources/Info.plist`) и сделайте коммит — хук сохранит `1.0.0` и увеличит `CFBundleVersion`.
2. Напишите заметки к релизу в Markdown. Их увидят в GitHub и в окне обновления Pisa.
3. Используйте проверенный готовый DMG или соберите и нотаризуйте его при отсутствии подходящего, затем подготовьте файлы для загрузки, подставив новую версию в имя образа.

   ```sh
   # Только если подходящей проверенной сборки ещё нет:
   ./scripts/build.sh --notarize
   # Или при наличии готового подтверждённого Pretest на том же снимке:
   # ./scripts/build.sh --notarize --skip-pretest
   ./scripts/prepare-release.sh build/Pisa-1.0.0-arm64.dmg /path/to/release-notes.md
   ```

   По умолчанию `prepare-release.sh` проверяет подпись `Developer ID Application`, Hardened Runtime, нотаризацию, прикреплённую квитанцию (`xcrun stapler validate`) и прохождение Gatekeeper (`spctl`) как для `Pisa.app`, так и для `.dmg`. Для локальных пробных прогонов без нотаризации Apple используйте флаг `--allow-unnotarized`.

   В `build/release-v1.0.0/` появятся готовый DMG, три подписанных файла `pisa-updates.xml`, `pisa-appcast.xml` и `appcast.xml`, `SHA256SUMS` и описание Homebrew `pisa.rb`. Загружайте эту копию образа. Подпись и контрольная сумма вычислены для её байтов.

Для подписи нужен закрытый ключ Sparkle из локальной связки ключей с именем аккаунта `pisya`. Скрипт сверяет его открытый ключ с ключом внутри DMG. Для резервной копии используйте `generate_keys --account pisya -x /path/to/private-backup` из `build/SourcePackages/artifacts/sparkle/Sparkle/bin/`. Храните копию в защищённом месте. Ключ из резервной копии можно импортировать через `generate_keys --account pisya -f /path/to/private-backup`. Сохранение того же ключа позволяет установленным копиям получать следующие версии.

## Публикация

1. Загрузите коммит в GitHub и создайте черновик релиза. Укажите точный коммит сборки и добавьте пять файлов.

   ```sh
   gh release create v1.0.0 --draft --target COMMIT --title "Pisa 1.0.0" \
     --notes-file /path/to/release-notes.md \
     build/release-v1.0.0/Pisa-1.0.0-arm64.dmg \
     build/release-v1.0.0/pisa-appcast.xml build/release-v1.0.0/appcast.xml \
     build/release-v1.0.0/pisa-updates.xml build/release-v1.0.0/SHA256SUMS
   ```

2. Когда релиз готов, опубликуйте его как обычный релиз и отметьте как **Latest**. По адресу `releases/latest/download/pisa-updates.xml` Pisa получает список обновлений текущего релиза. Предрелизы можно распространять через их собственные страницы.
3. Проверьте готовый релиз после загрузки DMG из GitHub: убедитесь, что Gatekeeper принимает образ и `Pisa.app` (`spctl --assess` и `xcrun stapler validate`), выполните первый запуск `Pisa.app` из «Программ» без снятия карантина через `xattr` и проверьте «Проверить обновления…» в предыдущей версии с поддержкой Sparkle.
4. Скопируйте сгенерированный `pisa.rb` в `Casks/` репозитория tap, проверьте `brew audit --cask --strict --online docomoz/tap/pisa` и опубликуйте изменение. Строка `auto_updates true` сообщает Homebrew, что Pisa сама устанавливает новые версии. Для принудительного обновления через Homebrew используйте `brew upgrade --cask --greedy docomoz/tap/pisa`.

## Бета-канал Sparkle (`beta`)

В DMG-версии Pisa в разделе «Настройки → Основные → Обновления Pisa» есть выключенный по умолчанию чекбокс «Получать бета-версии» (`UserDefaults` ключ `betaUpdatesEnabled`). Когда он включён, делегат Sparkle возвращает `allowedChannels = ["beta"]` и видит в общем подписанном `pisa-updates.xml` как стабильные релизы, так и сборки с `<sparkle:channel>beta</sparkle:channel>`. Стабильные установки и сайт `getpisa.app/download` пропускают элементы с `<sparkle:channel>`.

Чтобы опубликовать бета-сборку из ветки `beta`:

1. Скачайте текущий стабильный `pisa-updates.xml` из последнего релиза (`gh release download <latest-tag> -p pisa-updates.xml -O /tmp/stable-pisa-updates.xml`).
2. Соберите и нотаризуйте DMG (`./scripts/build.sh --notarize`), затем объедините бета-элемент со стабильным appcast:
   ```sh
   ./scripts/prepare-release.sh --channel beta \
     --base-feed /tmp/stable-pisa-updates.xml \
     build/Pisa-1.0.80-arm64.dmg /path/to/beta-notes.md
   ```
3. Создайте GitHub Pre-release с тегом `v1.0.80-beta` и файлами `Pisa-1.0.80-arm64.dmg` и `SHA256SUMS` (`gh release create v1.0.80-beta --prerelease ...`).
4. Обновите подписанный `pisa-updates.xml` в текущем **Latest**-релизе (`gh release upload <latest-tag> build/release-v1.0.80-beta/pisa-updates.xml --clobber`), не меняя Homebrew Cask и не снимая пометку **Latest** со стабильного релиза.

## Канал Mac App Store и TestFlight

Для Mac App Store на той же ветке `main` собирается отдельный таргет `PisaAppStore` (`com.docomoz.pisa.mas`, `PisaStore.app`, схема `pisa-store://`, флаг компиляции `PISA_APP_STORE`). В этой сборке исключены Sparkle, переключатель обновлений/бета-канала, TelemetryDeck, App Group, `LaunchAgent` и внешние MCP-хелперы; вместо stdio+XPC работает встроенный Streamable HTTP MCP на `127.0.0.1`.

Для архивирования и экспорта подписанного `.pkg` на Mac нужны сертификаты `Apple Distribution` и `3rd Party Mac Developer Installer`, установленный профиль `Pisa Store Mac App Store` (`MAC_APP_STORE`) и API-ключ App Store Connect:

```sh
./scripts/archive-app-store.sh --export --build-number <N>
export API_PRIVATE_KEYS_DIR="$HOME/.appstoreconnect/private_keys"
xcrun altool --validate-app -f build/appstore/export-<VERSION>-<N>/PisaStore.pkg -t macos --apiKey <KEY_ID> --apiIssuer <ISSUER_ID>
xcrun altool --upload-app   -f build/appstore/export-<VERSION>-<N>/PisaStore.pkg -t macos --apiKey <KEY_ID> --apiIssuer <ISSUER_ID>
```

Скрипт `archive-app-store.sh` подготавливает зависимости (`scripts/prepare-dependencies.sh`), собирает `arm64`-архив, проверяет отсутствие Sparkle, `pisa-mcp`, `LaunchAgents`, ключей `SU*` и `temporary-exception`, проверяет наличие `libsherpa-onnx-c-api.dylib`, `libonnxruntime.dylib`, `mlx-swift_Cmlx/.../default.metallib`, `Licenses`, `PrivacyInfo.xcprivacy` и подпись `codesign --verify --deep --strict`.

## Автоматическая версия коммитов

После клонирования выполните `python3 scripts/versioning/install.py`. Установка действует на все рабочие деревья этой копии Git. При обычном `git commit` хук выбирает следующий patch-номер и номер сборки с учётом локально известных веток, удалённых веток и тегов. Другие неиндексированные изменения файла сохраняются. Перед работой с несколькими копиями обновляйте ссылки через `git fetch --all --tags`: независимые копии без актуальных ссылок могут выбрать одинаковые номера.

Git не позволяет хуку надёжно изменить дерево автоматического merge-коммита. Для слияния выполните `git merge --no-commit <ветка>`, затем `git commit`; если обычный merge уже остановлен хуком, достаточно выполнить `git commit`. Скрипт установки добавляет обработчик для объединения изменений `Info.plist`.

Git-хуки локальны: в новой копии их нужно установить отдельно. Коммиты через GitHub, `git commit --no-verify`, некоторые операции переноса истории и сторонние инструменты могут обходить локальный хук. Глобальная уникальность номеров между независимыми клонами без общего сервиса не гарантируется. Релизы публикуются отдельно после проверок.
