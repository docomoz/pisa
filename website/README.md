# Сайт Pisa

Страница находится в `dist/`. Серверная часть сайта размещена в `worker/index.js`: маршрут `/download` читает `pisa-updates.xml` последнего релиза и перенаправляет на указанный в нём DMG. Адрес файла проверяется по домену, репозиторию и номеру версии. Если получить актуальный адрес не удалось, сайт показывает ошибку и ссылку на страницу релиза, не выдавая старый установщик за новый.

Для локальной проверки нужны Node.js 22 или новее:

```sh
npm test
npm run build
npm run preview
```

При сборке `scripts/build.mjs` включает содержимое `dist/` в серверный файл. `dist/server/` и `dist/.openai/` — результаты сборки, они не хранятся в Git.

## Снимки интерфейса

Pisa снимает интерфейс в изолированном режиме на вымышленных данных из `fixtures/meeting.json`. В демонстрационной встрече список участников следует порядку их появления в диалоге. В обычном приложении имена идут по алфавиту.

Фикстура задаёт даты и длительности шести встреч за три дня, а также время каждой реплики в демонстрационном фрагменте. Длительности и временные метки указаны в секундах, даты — в ISO 8601 с часовым поясом. При съёмке временная подсказка о саммари считается просмотренной, а подсветка клавиатурного фокуса скрыта.

Соберите тестовый таргет (`./scripts/build.sh --tests-only --skip-pretest`) и запустите команду из каталога `website/`, подставив путь к `PisaTests.app` (релизный `Pisa.app` больше не содержит тестового кода и CLI-флагов самопроверки):

```sh
/path/to/PisaTests.app/Contents/MacOS/PisaTests --website-screenshots "$PWD/fixtures/meeting.json" /tmp/pisa-website-screenshots
```

Команда сохраняет 12 снимков: главного окна (в светлой и тёмной темах), первой настройки, сквозного поиска, фильтра по собеседнику, разметки голосов и терминов, а также разделов настроек «Голоса», «Словарь», «Экспорт и MCP», «Запись» и «Хранилище». Скопируйте их в каталоги сайта и документации.

```sh
cp /tmp/pisa-website-screenshots/transcript.png dist/assets/meeting.png
cp /tmp/pisa-website-screenshots/transcript-dark.png dist/assets/meeting-dark.png
cp /tmp/pisa-website-screenshots/welcome.png dist/assets/welcome.png
cp /tmp/pisa-website-screenshots/search.png dist/assets/search.png
cp /tmp/pisa-website-screenshots/speaker-filter.png dist/assets/speaker-filter.png
cp /tmp/pisa-website-screenshots/speaker-labeling.png dist/assets/speaker-labeling.png
cp /tmp/pisa-website-screenshots/term-labeling.png dist/assets/term-labeling.png
cp /tmp/pisa-website-screenshots/settings-voices.png dist/assets/settings-voices.png
cp /tmp/pisa-website-screenshots/settings-dictionary.png dist/assets/settings-dictionary.png
cp /tmp/pisa-website-screenshots/settings-mcp.png dist/assets/settings-mcp.png
cp /tmp/pisa-website-screenshots/settings-recording.png dist/assets/settings-recording.png
cp /tmp/pisa-website-screenshots/settings-storage.png dist/assets/settings-storage.png

cp /tmp/pisa-website-screenshots/*.png ../docs/images/
```

## Видео-скринкаст для Hero

Для генерации видео `dist/assets/demo.mp4` сначала снимите кадры через тестовый таргет `PisaTests.app`, а затем соберите MP4 скриптом `scripts/render-screencast.swift`:

```sh
/path/to/PisaTests.app/Contents/MacOS/PisaTests --website-screencast-frames "$PWD/fixtures/meeting.json" /tmp/pisa-website-frames
swift scripts/render-screencast.swift /tmp/pisa-website-frames dist/assets/demo.mp4
```

Файл `dist/assets/demo.mp4` не встраивается в base64-воркер (`scripts/build.mjs`), а отдаётся с диска сервером `scripts/serve.mjs` с поддержкой HTTP `Range` (`206 Partial Content`).

## Open Graph и демо для README

- Карточка предпросмотра `dist/assets/og-image.png` генерируется из `dist/assets/meeting.png` скриптом `scripts/render-og-image.swift`:

```sh
swift scripts/render-og-image.swift dist/assets/meeting.png dist/assets/og-image.png
```

- Анимированный APNG `../docs/images/demo.png` для корневого `README.md` собирается из `dist/assets/demo.mp4` скриптом `scripts/render-readme-demo.swift`:

```sh
swift scripts/render-readme-demo.swift dist/assets/demo.mp4 ../docs/images/demo.png
```
