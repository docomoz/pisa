# Размещение на отдельном Ubuntu VPS

Комплект предназначен для нового выделенного сервера. Он не покупает сервер, не меняет DNS и не заменяет конфигурацию других сайтов. Нужны Node.js 22 или новее по пути `/usr/bin/node`, Caddy, systemd и доступ с правами sudo. На сервере должны быть открыты входящие TCP-порты 80 и 443; порт приложения 4174 слушает только `127.0.0.1` и наружу не открывается.

Сервер должен обращаться к GitHub по HTTPS: `/download` при каждом запросе получает appcast последнего релиза, проверяет адрес DMG и перенаправляет на него. При ошибке показывает страницу с ссылкой на релиз вместо устаревшего файла.

## Подготовка пакета

В проверенном исходном состоянии репозитория выполнить на машине с Node.js 22+, где доступен `tar`:

```sh
cd website
npm test
node scripts/package-vps.mjs /tmp/pisa-site.tar.gz
```

Пакет содержит собранную серверную часть вместе с ресурсами страницы, unit для systemd, конфигурацию Caddy и установщик. Учётные данные, сайт Sites и другие файлы из проекта в него не включаются. Служебный `.openai/hosting.json` для сборки пакета не нужен.

Публичный идентификатор веб-потока Google Analytics 4 хранится в `analytics.json` в поле `gaMeasurementId`: обычные сборки автоматически подхватывают его. Пустая строка отключает аналитику. Для разового переопределения задайте `PISA_GA_MEASUREMENT_ID` в окружении сборки. Пустое значение явно отключает счётчик. Сборка выводит используемый идентификатор или `disabled` — перед публикацией проверяйте это значение. События: `page_view` (с реальным `document.title` и только стандартными `utm_*` параметрами в `page_location`), `install_guide_click` (`cta_location`: `header`, `hero` или `install`), `mcp_guide_click` (`cta_location`: `header`, `hero` или `install`), `download_click` (`cta_location`: `header`, `hero` или `install`), `copy_site_link` (`cta_location`: `header`, `hero` или `install` для мобильного CTA), `cases_filter_select` (`case_category`: `all`, `it`, `management`, `ai`, `business` или `calls`), `tab_select` (`tab_id`: `demo`, `theme_light`, `theme_dark`, `mcp_day`, `mcp_promises`, `mcp_spec`, `gallery_labeling`, `gallery_navigation`, `gallery_settings`, `case_mcp_1` или `case_mcp_2`), `demo_video_interaction` (`video_action`: `play`, `pause`, `chapter_player`, `chapter_search`, `chapter_voices` или `chapter_terms`), `homebrew_spoiler_open`, `github_click` (`github_destination`: `source`, `install_guide`, `privacy` или `issues`), `copy_install_command`, `copy_mcp_command`, `copy_prompt` и `contact_click`. `download_click` означает попытку скачивания, а не подтверждённое получение файла; события `copy_*` отправляются после успешного копирования. В настройках потока GA4 отключите расширенную статистику по исходящим ссылкам и скачиванию файлов, чтобы не считать их дважды. Произвольные параметры URL (кроме `utm_source`, `utm_medium`, `utm_campaign`, `utm_content`, `utm_term`) и текст, введённый посетителем, в события не передаются.

## Установка

Проверить IP нового сервера, ключ SSH, что этот IP отличается от IP Mapfav, и что выбран нужный отдельный аккаунт. Установить Node.js и Caddy из их официальных источников. Скопировать пакет на сервер, указав его адрес и имя пользователя вместо примера:

```sh
scp /tmp/pisa-site.tar.gz USER@SERVER:/tmp/pisa-site.tar.gz
```

Подключиться к серверу и установить приложение:

```sh
mkdir -p /tmp/pisa-site-install
tar -xzf /tmp/pisa-site.tar.gz -C /tmp/pisa-site-install
sudo sh /tmp/pisa-site-install/deploy/install.sh
curl -i http://127.0.0.1:4174/
curl -I http://127.0.0.1:4174/download
```

Установщик сохраняет каждую версию отдельно в `/opt/pisa-site/releases/`, переключает ссылку `current` и перезапускает только `pisa-site.service`. Он не затрагивает Caddy и откажется перезаписывать не принадлежащий этому комплекту unit. Для обновления повторить сборку, копирование и установку нового пакета.

## Домен и HTTPS

В DNS задать для `getpisa.app`, `www.getpisa.app` A-записи на IP сервера. Запись AAAA добавлять только при настроенном и проверенном IPv6 этого сервера. Не включать проксирование DNS-провайдером, если требуется, чтобы публичный IP домена был именно IP VPS. Дождаться, пока все записи действительно укажут на сервер, прежде чем включать HTTPS.

Файл `deploy/Caddyfile` проксирует `getpisa.app` к приложению, а `www.getpisa.app` перенаправляет на основной домен, сохраняя путь и параметры запроса. Сначала сохраните копию действующей конфигурации и добавьте только блоки новых доменов; старые блоки и службу оставьте работающими. Когда новый feed и скачивание проверены, замените старые блоки соответствующими перенаправлениями из файла. Не создавайте повторных блоков для одного имени и не затирайте настройки других сайтов. Перед каждым переключением проверьте и примените итоговую конфигурацию:

```sh
sudo caddy validate --config /etc/caddy/Caddyfile
sudo systemctl reload caddy
```

Caddy получает и обновляет TLS-сертификаты автоматически после того, как все имена указывают на сервер и порты 80/443 доступны извне. Проверить с внешней сети `https://getpisa.app/`, переходы с дополнительного имени с сохранением пути и параметров запроса, сертификат, внешний IP и `/download` (включая реальное начало скачивания DMG в браузере). Если GitHub с IP VPS недоступен, `/download` честно вернёт 503; это нужно проверить именно после переноса. Логи приложения: `journalctl -u pisa-site.service`.

Перед переключением сайта убедитесь, что опубликован `pisa-updates.xml` и указанный в нём DMG доступен: до этого `/download` вернёт 503.

### Проверка превью и TLS после выкладки

После каждого обновления сайта или `Caddyfile` проверьте снаружи:

```sh
curl -i --http1.1 -A "TelegramBot (like TwitterBot)" -I https://getpisa.app/
curl -i --http1.1 -A "TelegramBot (like TwitterBot)" -I https://getpisa.app/assets/og-image.png
curl -i --http1.1 -A "TelegramBot (like TwitterBot)" -I https://getpisa.app/assets/og/cases.png
curl --tlsv1.2 --tls-max 1.2 --ciphers ECDHE-RSA-AES128-GCM-SHA256 -sSI https://getpisa.app/
echo | openssl s_client -connect getpisa.app:443 -servername getpisa.app -showcerts
```

Ожидается `HTTP/1.1 200` с точным `Content-Length` и без `Transfer-Encoding: chunked`, рабочий TLS 1.2 RSA handshake (`200`), сертификат `rsaEncryption` 2048 bit, `Verify return code: 0 (ok)` и корень `ISRG Root X1`.

Если в `Caddyfile` менялся `key_type` и Caddy оставил кэшированный ECDSA-сертификат в `/var/lib/caddy/.local/share/caddy/certificates/`, перенесите старые папки доменов в резервный каталог (не удаляя до успешного выпуска) и выполните `systemctl restart caddy`. После правок Open Graph или TLS обновите кэш превью через `@WebpageBot` в Telegram.

## Закрытая статистика (`/stats`)

Страница `https://getpisa.app/stats` показывает трафик, конверсии, события, страницы, платформы и географию из Google Analytics Data API v1beta. Маршрут `/stats*` отдаётся напрямую сервером `scripts/serve.mjs`, не попадает в публичную сборку Worker, закрыт HTTP Basic Auth с ограничением перебора (10 неверных попыток за 15 минут с одного IP) и отдаёт заголовки `Cache-Control: no-store`, `X-Robots-Tag: noindex, nofollow`, `X-Frame-Options: DENY` и `Referrer-Policy: no-referrer`.

Без заданного `STATS_PASSWORD` страница отвечает `503`. Для включения на VPS:

1. В Google Cloud (можно использовать существующий проект и сервисный аккаунт, если GA4 Pisa находится в том же аккаунте Google) включить **Google Analytics Data API** и создать/использовать JSON-ключ сервисного аккаунта.
2. В [analytics.google.com](https://analytics.google.com/) → Администратор → Управление доступом к ресурсу добавить email сервисного аккаунта с ролью «Читатель» и скопировать числовой **Идентификатор ресурса** (`GA_PROPERTY`, не `G-…`).
3. Положить ключ на VPS в `/etc/pisa-ga.json` и создать `/etc/pisa-site.env`:

```sh
cat <<'EOF' | sudo tee /etc/pisa-site.env >/dev/null
STATS_USER=pisa
STATS_PASSWORD=<надёжный-пароль>
GA_PROPERTY=<числовой-id-ресурса>
GA_KEY_FILE=/etc/pisa-ga.json
EOF
sudo chown root:pisa-site /etc/pisa-site.env /etc/pisa-ga.json
sudo chmod 640 /etc/pisa-site.env /etc/pisa-ga.json
sudo systemctl restart pisa-site.service
```

Ответы GA4 кэшируются в памяти на 10 минут; при временной ошибке Google страница сохраняет последние удачные данные и повторяет запрос через минуту.
