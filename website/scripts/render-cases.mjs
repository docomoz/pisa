import { mkdir, writeFile } from 'node:fs/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';
import path from 'node:path';

const SITE_ORIGIN = 'https://getpisa.app';
const DEFAULT_ROOT = fileURLToPath(new URL('../', import.meta.url));
const DEFAULT_REQUIREMENTS = 'Бесплатно · Без аккаунта и&nbsp;подписок · Apple&nbsp;Silicon от&nbsp;8&nbsp;ГБ&nbsp;RAM · macOS&nbsp;15 и&nbsp;новее';
const DEFAULT_CHAT_FOOT = 'Ссылки <code>pisa://</code> открывают нужную реплику в&nbsp;Pisa сразу на&nbsp;той секунде аудио, чтобы переслушать точные слова';
const MCP_COMMAND = 'claude mcp add pisa -- /Applications/Pisa.app/Contents/Helpers/pisa-mcp';
const CODEX_MCP_COMMAND = 'codex mcp add pisa -- /Applications/Pisa.app/Contents/Helpers/pisa-mcp';
const CATEGORY_IDS = {
  'IT и разработка': 'it',
  'Менеджмент': 'management',
  'ИИ и база знаний': 'ai',
  'Исследования и бизнес': 'business',
  'Программы для звонков': 'calls',
};
const CATEGORY_FILTER_LABELS = {
  'Программы для звонков': 'Звонки',
};

function categoryIdFor(category, index) {
  return CATEGORY_IDS[category] ?? `group-${index}`;
}

function categoryFilterLabelFor(category) {
  return CATEGORY_FILTER_LABELS[category] ?? category;
}

function escapeHtml(value) {
  return String(value ?? '')
    .replace(/&#8209;|\u2011/gi, '-')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function wrapPisaScheme(html) {
  return String(html).replace(/<code>pisa:\/\/<\/code>|pisa:\/\//g, '<code>pisa://</code>');
}

function applyTypographyToText(text) {
  return String(text)
    .replace(
      /(?<=^|[\s(«„—]|&nbsp;)(в|во|на|с|со|к|ко|по|из|от|до|за|о|об|у|не|и|а|но|или|для|при)\s+/giu,
      '$1&nbsp;',
    )
    .replace(
      /(?<=^|[\s(«„—/]|&nbsp;)(\d+(?:[.,]\d+)?)\s+(%|₽|\$|€|(?:[КМГТ]?Б|[KMGT]?B|RAM|Мбит\/с|Гбит\/с|МГц|ГГц|кГц|Гц|мс|дБ|сек\.?|секунд[ауы]?|мин\.?|минут[ауы]?|ч\.?|час(?:а|ов|у)?|дн\.?|д(?:ень|ня|ней)|нед\.?|недел[иьюя]|мес\.?|месяц(?:а|ев)?|г\.?|год(?:а|ов|у)?|лет|янв\.?|января|фев\.?|февраля|мар\.?|марта|апр\.?|апреля|мая|июн\.?|июня|июл\.?|июля|авг\.?|августа|сен\.?|сент\.?|сентября|окт\.?|октября|ноя\.?|нояб\.?|ноября|дек\.?|декабря)(?![\p{L}\p{N}]))/giu,
      '$1&nbsp;$2',
    )
    .replace(/(?<=^|[\s(«„—]|&nbsp;)([КМГТ]?Б|[KMGT]?B)\s+(RAM)(?![\p{L}\p{N}])/giu, '$1&nbsp;$2');
}

function wrapHyphenatedWords(text) {
  return String(text).replace(
    /([\p{L}\p{N}]+(?:(?:&#8209;|\u2011|-)[\p{L}\p{N}]+)+)/gu,
    match => `<span class="nowrap">${match.replace(/&#8209;|\u2011/gi, '-')}</span>`,
  );
}

function typographicHtml(text) {
  const html = wrapPisaScheme(escapeHtml(text));
  return html
    .split(/(<code\b[^>]*>[\s\S]*?<\/code>|<[^>]+>|https?:\/\/[^\s<]+)/gi)
    .map((part, index) => (index % 2 === 1 ? part : wrapHyphenatedWords(applyTypographyToText(part))))
    .join('');
}

function normalizeBodyHyphens(html) {
  return String(html)
    .split(/(<code\b[^>]*>[\s\S]*?<\/code>|<[^>]+>)/gi)
    .map(part => {
      if (part.startsWith('<code')) return part.replace(/&#8209;|\u2011/gi, '-');
      if (part.startsWith('<')) return part;
      return part.replace(
        /([\p{L}\p{N}]+(?:(?:&#8209;|\u2011)[\p{L}\p{N}]+)+)/gu,
        match => `<span class="nowrap">${match.replace(/&#8209;|\u2011/gi, '-')}</span>`,
      );
    })
    .join('');
}

function serializeJsonLd(data) {
  return JSON.stringify(data)
    .replace(/&#8209;|\u2011/gi, '-')
    .replace(/</g, '\\u003c')
    .replace(/>/g, '\\u003e')
    .replace(/&/g, '\\u0026');
}

function normalizeRootPath(src) {
  const value = String(src || '/assets/meeting.png').trim();
  return value.startsWith('/') ? value : `/${value}`;
}

function normalizePrompt(entry) {
  if (typeof entry === 'string') return { label: '', text: entry };
  return {
    label: entry?.title ?? entry?.label ?? '',
    text: entry?.text ?? entry?.prompt ?? '',
  };
}

function normalizeFaq(entry) {
  return {
    q: String(entry?.q ?? entry?.question ?? ''),
    a: String(entry?.a ?? entry?.answer ?? ''),
  };
}

function renderSvgSprite() {
  return `  <svg width="0" height="0" style="position:absolute" aria-hidden="true">
    <defs>
      <symbol id="i-mic" viewBox="0 0 24 24"><rect x="9" y="2" width="6" height="12" rx="3"/><path d="M19 10v1a7 7 0 0 1-14 0v-1"/><path d="M12 18v4"/></symbol>
      <symbol id="i-sliders" viewBox="0 0 24 24"><path d="M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3"/><path d="M2 14h4M10 8h4M18 16h4"/></symbol>
      <symbol id="i-users" viewBox="0 0 24 24"><circle cx="9" cy="8" r="3.5"/><path d="M2.5 20a6.5 6.5 0 0 1 13 0"/><path d="M16 4.6a3.5 3.5 0 0 1 0 6.8"/><path d="M18.5 14.4A6.5 6.5 0 0 1 21.5 20"/></symbol>
      <symbol id="i-search" viewBox="0 0 24 24"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/></symbol>
      <symbol id="i-book" viewBox="0 0 24 24"><path d="M4 19.5V5a2 2 0 0 1 2-2h14v15H6.5A2.5 2.5 0 0 0 4 20.5 2.5 2.5 0 0 0 6.5 23H20"/><path d="M9 8h6"/></symbol>
      <symbol id="i-file" viewBox="0 0 24 24"><path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z"/><path d="M14 2v6h6"/><path d="M8 13h8M8 17h5"/></symbol>
      <symbol id="i-user-x" viewBox="0 0 24 24"><circle cx="10" cy="8" r="4"/><path d="M3 21a7 7 0 0 1 12.5-4.3"/><path d="m17 15 5 5M22 15l-5 5"/></symbol>
      <symbol id="i-shield" viewBox="0 0 24 24"><path d="M12 22s8-3.5 8-10V5l-8-3-8 3v7c0 6.5 8 10 8 10z"/></symbol>
      <symbol id="i-code" viewBox="0 0 24 24"><path d="m16 18 6-6-6-6M8 6l-6 6 6 6"/></symbol>
      <symbol id="i-expand" viewBox="0 0 24 24"><path d="M15 3h6v6M9 21H3v-6M21 3l-7 7M3 21l7-7"/></symbol>
      <symbol id="i-link" viewBox="0 0 24 24"><path d="M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"/><path d="M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"/></symbol>
      <symbol id="i-apple" viewBox="0 0 24 24"><path stroke="none" fill="currentColor" d="M16.4 12.6c0-2.4 2-3.6 2.1-3.7-1.2-1.7-3-1.9-3.6-2-1.5-.2-3 .9-3.8.9-.8 0-2-.9-3.3-.9-1.7 0-3.3 1-4.2 2.5-1.8 3.1-.5 7.7 1.3 10.2.8 1.2 1.8 2.6 3.1 2.6 1.3-.1 1.7-.8 3.3-.8 1.5 0 1.9.8 3.3.8 1.4 0 2.2-1.2 3-2.5 1-1.4 1.4-2.8 1.4-2.9 0 0-2.6-1-2.6-4.2zM14 5.3c.7-.8 1.2-2 1-3.2-1 0-2.2.7-2.9 1.5-.6.7-1.2 1.9-1 3.1 1.1.1 2.2-.6 2.9-1.4z"/></symbol>
    </defs>
  </svg>`;
}

function renderHeader({ isHub = false } = {}) {
  const casesAttrs = isHub
    ? 'class="nav-primary nav-active" aria-current="page"'
    : 'class="nav-primary nav-active"';
  return `  <header class="header">
    <div class="header-inner wrap">
      <a class="brand" href="/" aria-label="Pisa, на главную страницу"><img src="/assets/mark-header.svg" alt="" width="24" height="24">Pisa</a>
      <nav aria-label="Основная навигация">
        <a class="nav-secondary" href="/#mcp">Для <span class="nowrap">ИИ-агентов</span></a>
        <a class="nav-secondary" href="/#features">Возможности</a>
        <a ${casesAttrs} href="/cases/">Сценарии</a>
        <a class="nav-secondary" href="/#privacy">Приватность</a>
        <a class="header-source" href="https://github.com/docomoz/pisa" data-analytics-destination="source">GitHub</a>
        <a class="button button-small desktop-only" href="/#install-guide" data-analytics-location="header">Скачать</a>
        <button class="button button-small mobile-only header-copy-link" type="button" data-copy-link="https://getpisa.app" data-default-label="Ссылка" data-copied-label="Скопировано" data-analytics-location="header" aria-label="Скопировать ссылку на сайт Pisa"><svg class="icon" aria-hidden="true"><use href="#i-link"/></svg><span data-copy-label>Ссылка</span></button>
      </nav>
    </div>
  </header>`;
}

function renderFooter() {
  return `  <footer class="footer">
    <div class="footer-inner wrap">
      <div class="footer-brand">
        <a class="brand" href="/" aria-label="Pisa, на главную страницу"><img src="/assets/mark-header.svg" alt="" width="24" height="24">Pisa</a>
        <p>Запись и&nbsp;расшифровка встреч на&nbsp;Mac</p>
      </div>
      <div class="footer-links">
        <a href="/cases/">Сценарии</a>
        <a href="/privacy/">Конфиденциальность</a>
        <a href="https://github.com/docomoz/pisa/releases/latest" data-analytics-destination="source">Версии</a>
        <a href="https://github.com/docomoz/pisa" data-analytics-destination="source">GitHub</a>
        <a href="https://t.me/docomoz">Написать автору</a>
      </div>
    </div>
  </footer>`;
}

function renderLightbox() {
  return `  <dialog class="lightbox" aria-label="Снимок экрана Pisa">
    <div class="lightbox-stage">
      <img alt="">
    </div>
    <p class="lightbox-hint" aria-live="polite">Нажмите на снимок, чтобы приблизить</p>
    <button class="lightbox-close" type="button" aria-label="Закрыть"><span aria-hidden="true">×</span></button>
  </dialog>`;
}

function renderHead({ title, description, canonical, ogType, ogImage, ogImageAlt, jsonLd }) {
  return `<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <script>try{if(/Android|webOS|iPhone|iPod|BlackBerry|IEMobile|Opera Mini/i.test(navigator.userAgent)||(navigator.maxTouchPoints>0&&window.matchMedia('(pointer: coarse) and (max-width: 900px)').matches))document.documentElement.classList.add('is-mobile')}catch{}</script>
  <meta name="theme-color" content="#ffffff">
  <meta name="description" content="${escapeHtml(description)}">
  <title>${escapeHtml(title)}</title>
  <link rel="canonical" href="${escapeHtml(canonical)}">
  <meta property="og:type" content="${escapeHtml(ogType)}">
  <meta property="og:locale" content="ru_RU">
  <meta property="og:site_name" content="Pisa">
  <meta property="og:title" content="${escapeHtml(title)}">
  <meta property="og:description" content="${escapeHtml(description)}">
  <meta property="og:url" content="${escapeHtml(canonical)}">
  <meta property="og:image" content="${escapeHtml(ogImage)}">
  <meta property="og:image:type" content="image/png">
  <meta property="og:image:width" content="1200">
  <meta property="og:image:height" content="630">
  <meta property="og:image:alt" content="${escapeHtml(ogImageAlt)}">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="twitter:title" content="${escapeHtml(title)}">
  <meta name="twitter:description" content="${escapeHtml(description)}">
  <meta name="twitter:image" content="${escapeHtml(ogImage)}">
  <link rel="icon" href="/assets/favicon.svg" type="image/svg+xml">
  <link rel="stylesheet" href="/style.css">
  <script src="/analytics.js" defer></script>
  <script src="/script.js" defer></script>
  <script type="application/ld+json">${serializeJsonLd(jsonLd)}</script>
</head>`;
}

function renderCardSummary(item) {
  if (item.cardSummary) return wrapPisaScheme(item.cardSummary);
  if (item.summary) return wrapPisaScheme(item.summary);
  return wrapPisaScheme(escapeHtml(item.seoDescription));
}

function renderCaseCardLink(item) {
  return `        <a class="case-card-link" href="/cases/${escapeHtml(item.slug)}/">
          <span class="case-badge">${escapeHtml(item.badge)}</span>
          <h3>${escapeHtml(item.navTitle)}</h3>
          <p>${renderCardSummary(item)}</p>
          <span class="case-card-more">Открыть сценарий <span aria-hidden="true">→</span></span>
        </a>`;
}

function renderHubPage(cases, categories) {
  const title = 'Сценарии использования Pisa — расшифровка встреч на Mac';
  const description = '16 сценариев записи и расшифровки встреч локально на Mac: IT, менеджмент, Zoom, Контур.Толк, Телемост, Google Meet, Telegram, Obsidian и MCP для ИИ-агента.';
  const canonical = `${SITE_ORIGIN}/cases/`;
  const ogImage = `${SITE_ORIGIN}/assets/og/cases.png`;
  const ogImageAlt = 'Сценарии использования Pisa на Mac';

  const jsonLd = {
    '@context': 'https://schema.org',
    '@graph': [
      {
        '@type': 'BreadcrumbList',
        itemListElement: [
          { '@type': 'ListItem', position: 1, name: 'Главная', item: `${SITE_ORIGIN}/` },
          { '@type': 'ListItem', position: 2, name: 'Сценарии', item: canonical },
        ],
      },
      {
        '@type': 'CollectionPage',
        name: title,
        description,
        url: canonical,
        inLanguage: 'ru',
        mainEntity: {
          '@type': 'ItemList',
          itemListElement: cases.map((item, index) => ({
            '@type': 'ListItem',
            position: index + 1,
            url: `${SITE_ORIGIN}/cases/${item.slug}/`,
            name: String(item.navTitle ?? ''),
          })),
        },
      },
    ],
  };

  const categoryEntries = categories
    .map((category, groupIndex) => ({
      category,
      catId: categoryIdFor(category, groupIndex),
      groupCases: cases.filter(item => item.category === category),
    }))
    .filter(entry => entry.groupCases.length > 0);

  const filterButtonsHtml = categoryEntries
    .map(({ category, catId, groupCases }) => `        <button class="hub-filter" type="button" data-filter="${escapeHtml(catId)}" aria-pressed="false">${escapeHtml(categoryFilterLabelFor(category))} <span class="hub-filter-count">${groupCases.length}</span></button>`)
    .join('\n');

  const groupsHtml = categoryEntries
    .map(({ category, catId, groupCases }) => {
      const headingId = `cat-heading-${catId}`;
      return `    <section class="section wrap hub-group" data-category="${escapeHtml(category)}" data-category-id="${escapeHtml(catId)}" aria-labelledby="${headingId}">
      <h2 id="${headingId}">${escapeHtml(category)}</h2>
      <div class="hub-cards">
${groupCases.map(renderCaseCardLink).join('\n')}
      </div>
    </section>`;
    })
    .join('\n\n');

  return `<!doctype html>
<html lang="ru">
${renderHead({ title, description, canonical, ogType: 'website', ogImage, ogImageAlt, jsonLd })}
${normalizeBodyHyphens(`<body>
${renderSvgSprite()}

${renderHeader({ isHub: true })}

  <main id="top">
    <nav class="breadcrumbs wrap" aria-label="Хлебные крошки">
      <a href="/">Главная</a>
      <span class="breadcrumbs-sep" aria-hidden="true">/</span>
      <span aria-current="page">Сценарии</span>
    </nav>

    <section class="hub-hero wrap" aria-labelledby="hub-title">
      <h1 id="hub-title">Сценарии использования Pisa</h1>
      <p class="lead">Pisa записывает и&nbsp;расшифровывает встречи локально на&nbsp;Mac, узнаёт коллег по&nbsp;голосу и&nbsp;отдаёт тексты в&nbsp;оформленный PDF, Markdown для Obsidian или вашему <span class="nowrap">ИИ-агенту</span> по&nbsp;MCP. Выберите сценарий вашей команды.</p>
      <div class="hub-filters" role="group" aria-label="Фильтр сценариев по категориям">
        <button class="hub-filter" type="button" data-filter="all" aria-pressed="true">Все <span class="hub-filter-count">${cases.length}</span></button>
${filterButtonsHtml}
      </div>
      <p class="visually-hidden" data-hub-filter-status role="status" aria-live="polite"></p>
    </section>

${groupsHtml}

    <section class="section wrap" aria-labelledby="hub-cta-title">
      <div class="case-cta">
        <img src="/assets/mark.svg" alt="" width="48" height="48">
        <h2 id="hub-cta-title">Попробуйте Pisa на&nbsp;ближайшей встрече</h2>
        <p class="requirements">${DEFAULT_REQUIREMENTS}</p>
        <a class="button button-large desktop-only" href="/#install-guide" data-analytics-location="install"><svg class="icon" aria-hidden="true"><use href="#i-apple"/></svg>Скачать для Mac</a>
        <button class="button button-large mobile-only" type="button" data-copy-link="https://getpisa.app" data-default-label="Скопировать ссылку для Mac" data-copied-label="Ссылка скопирована" data-analytics-location="install"><svg class="icon" aria-hidden="true"><use href="#i-link"/></svg><span data-copy-label>Скопировать ссылку для Mac</span></button>
        <p class="install-steps mobile-only">Откройте ссылку на&nbsp;Mac, чтобы скачать приложение</p>
      </div>
    </section>
  </main>

${renderFooter()}
</body>`)}
</html>
`;
}

function renderChatTabPanel(slug, tab, index) {
  const userText = tab.prompt ?? tab.user ?? tab.question ?? '';
  const toolText = tab.toolTrace ?? tab.tool ?? '';
  const answerText = tab.answerIntro ?? tab.answer ?? tab.reply ?? '';
  const bullets = Array.isArray(tab.bullets ?? tab.list ?? tab.items)
    ? (tab.bullets ?? tab.list ?? tab.items)
    : [];
  const sources = Array.isArray(tab.sources) ? tab.sources : [];
  const hiddenAttr = index > 0 ? ' hidden' : '';

  const bulletsHtml = bullets.length
    ? `\n            <ul class="chat-list">\n${bullets.map(b => `              <li>${b}</li>`).join('\n')}\n            </ul>`
    : '';
  const sourcesHtml = sources.length
    ? `\n            <p class="chat-sources">${sources.map(s => `<span>${s}</span>`).join('')}</p>`
    : '';

  return `        <div class="chat-body" role="tabpanel" id="panel-${escapeHtml(slug)}-${index}" aria-labelledby="tab-${escapeHtml(slug)}-${index}"${hiddenAttr}>
          <p class="chat-user">${userText}</p>
          <p class="chat-tool"><svg class="icon" aria-hidden="true"><use href="#i-search"/></svg>${toolText}</p>
          <div class="chat-answer">
            <p>${answerText}</p>${bulletsHtml}${sourcesHtml}
          </div>
        </div>`;
}

function normalizeComparisonRow(row) {
  if (Array.isArray(row)) {
    const [head = '', ...cells] = row;
    return { head, cells };
  }
  if (Array.isArray(row?.cells)) {
    return { head: row.label ?? row.title ?? row.criterion ?? '', cells: row.cells };
  }
  if (Array.isArray(row?.values)) {
    return { head: row.label ?? row.title ?? row.criterion ?? '', cells: row.values };
  }
  return {
    head: row?.criterion ?? row?.label ?? row?.title ?? '',
    cells: [row?.cloud ?? '', row?.local ?? row?.pisa ?? ''],
  };
}

function stripHtml(value) {
  return String(value ?? '')
    .replace(/<[^>]+>/g, '')
    .replace(/&nbsp;/gi, '\u00a0')
    .replace(/&#8209;|\u2011/gi, '-')
    .replace(/&amp;/gi, '&')
    .replace(/&lt;/gi, '<')
    .replace(/&gt;/gi, '>')
    .replace(/&quot;/gi, '"')
    .replace(/&#39;/gi, "'");
}

function renderComparisonSection(comparison) {
  if (!comparison || !Array.isArray(comparison.rows) || !comparison.rows.length) return '';
  const columns = Array.isArray(comparison.columns) ? comparison.columns : [];
  const columnLabels = columns.slice(1).map(col => escapeHtml(stripHtml(col)));
  const rows = comparison.rows.map(normalizeComparisonRow);
  const leadHtml = comparison.lead
    ? `\n      <p class="lead">${wrapPisaScheme(comparison.lead)}</p>`
    : '';
  const headHtml = columns.length
    ? `<thead><tr>${columns.map(col => `<th>${wrapPisaScheme(col)}</th>`).join('')}</tr></thead>`
    : '';
  const bodyHtml = rows
    .map(({ head, cells }) => {
      const tds = cells
        .map((cell, index) => {
          const labelAttr = columnLabels[index] ? ` data-label="${columnLabels[index]}"` : '';
          return `<td${labelAttr}>${wrapPisaScheme(cell)}</td>`;
        })
        .join('');
      return `<tr><th scope="row">${wrapPisaScheme(head)}</th>${tds}</tr>`;
    })
    .join('\n          ');

  return `
    <section class="section wrap case-comparison" aria-labelledby="comparison-title">
      <h2 id="comparison-title">${comparison.title ?? ''}</h2>${leadHtml}
      <div class="comparison-wrap" role="region" aria-label="Сравнение подходов" tabindex="0">
        <table class="comparison-table">
          ${headHtml}
          <tbody>
          ${bodyHtml}
          </tbody>
        </table>
      </div>
    </section>
`;
}

function renderCaseShot(shot, { priority = false } = {}) {
  if (!shot || !shot.src) return '';
  const src = normalizeRootPath(shot.src);
  const isDark = Boolean(shot.dark) || shot.theme === 'dark' || src.endsWith('-dark.png');
  const width = Number(shot.width) || 2960;
  const height = Number(shot.height) || 1800;
  const alt = String(shot.alt ?? '');
  const caption = shot.caption ?? escapeHtml(alt);
  const imgAttrs = priority
    ? 'fetchpriority="high"'
    : 'loading="lazy" decoding="async"';
  return `      <figure class="case-shot${isDark ? ' case-shot-dark' : ''}">
        <a data-lightbox data-caption="${escapeHtml(stripHtml(caption))}" href="${escapeHtml(src)}" aria-label="Открыть снимок экрана в полном размере">
          <img src="${escapeHtml(src)}" width="${width}" height="${height}" ${imgAttrs} alt="${escapeHtml(alt)}">
          <span class="zoom-hint" aria-hidden="true"><svg class="icon"><use href="#i-expand"/></svg></span>
        </a>
        <figcaption>${caption}</figcaption>
      </figure>`;
}

function renderCasePage(item, caseBySlug, totalCases) {
  const slug = String(item.slug);
  const canonical = `${SITE_ORIGIN}/cases/${slug}/`;
  const screenshotSrc = normalizeRootPath(item.screenshot?.src);
  const heroShotHtml = renderCaseShot(item.screenshot, { priority: true });
  const secondaryShotHtml = renderCaseShot(item.secondaryScreenshot, { priority: false });
  const ogImage = `${SITE_ORIGIN}/assets/og/${slug}.png`;
  const ogImageAlt = String(item.seoTitle ?? `Pisa — ${item.navTitle ?? ''}`);
  const articleImage = `${SITE_ORIGIN}${screenshotSrc}`;

  const faqs = (Array.isArray(item.faq) ? item.faq : []).map(normalizeFaq);

  const jsonLd = {
    '@context': 'https://schema.org',
    '@graph': [
      {
        '@type': 'BreadcrumbList',
        itemListElement: [
          { '@type': 'ListItem', position: 1, name: 'Главная', item: `${SITE_ORIGIN}/` },
          { '@type': 'ListItem', position: 2, name: 'Сценарии', item: `${SITE_ORIGIN}/cases/` },
          { '@type': 'ListItem', position: 3, name: String(item.navTitle ?? ''), item: canonical },
        ],
      },
      {
        '@type': 'TechArticle',
        headline: String(item.seoTitle ?? ''),
        description: String(item.seoDescription ?? ''),
        inLanguage: 'ru',
        mainEntityOfPage: { '@type': 'WebPage', '@id': canonical },
        image: articleImage,
        about: {
          '@type': 'SoftwareApplication',
          name: 'Pisa',
          applicationCategory: 'BusinessApplication',
          operatingSystem: 'macOS 15+',
          url: `${SITE_ORIGIN}/`,
        },
        publisher: {
          '@type': 'Organization',
          name: 'Pisa',
          url: `${SITE_ORIGIN}/`,
        },
      },
      {
        '@type': 'FAQPage',
        mainEntity: faqs.map(({ q, a }) => ({
          '@type': 'Question',
          name: q,
          acceptedAnswer: {
            '@type': 'Answer',
            text: a,
          },
        })),
      },
    ],
  };

  const problems = Array.isArray(item.problems) ? item.problems : [];
  const steps = item.workflowSteps ?? item.workflow ?? item.steps ?? [];
  const ai = item.aiSection ?? {};
  const tabs = Array.isArray(ai.tabs) ? ai.tabs.slice(0, 2) : [];
  const promptsTitle = ai.promptsTitle ?? item.promptsTitle ?? 'Готовые промпты для ИИ&#8209;агента';
  const prompts = (ai.prompts ?? item.prompts ?? []).map(normalizePrompt);
  const relatedItems = (Array.isArray(item.related) ? item.related : [])
    .map(relSlug => caseBySlug.get(relSlug))
    .filter(Boolean)
    .slice(0, 3);

  return `<!doctype html>
<html lang="ru">
${renderHead({
  title: String(item.seoTitle ?? ''),
  description: String(item.seoDescription ?? ''),
  canonical,
  ogType: 'article',
  ogImage,
  ogImageAlt,
  jsonLd,
})}
${normalizeBodyHyphens(`<body>
${renderSvgSprite()}

${renderHeader({ isHub: false })}

  <main id="top">
    <nav class="breadcrumbs wrap" aria-label="Хлебные крошки">
      <a href="/">Главная</a>
      <span class="breadcrumbs-sep" aria-hidden="true">/</span>
      <a href="/cases/">Сценарии</a>
      <span class="breadcrumbs-sep" aria-hidden="true">/</span>
      <span aria-current="page">${escapeHtml(item.navTitle)}</span>
    </nav>

    <section class="case-hero wrap" aria-labelledby="case-hero-title">
      <span class="case-badge">${escapeHtml(item.badge)}</span>
      <h1 id="case-hero-title">${item.h1 ?? escapeHtml(item.seoTitle)}</h1>
      <p class="lead case-hero-lead">${item.lead ?? escapeHtml(item.seoDescription)}</p>
      <div class="case-hero-actions">
        <a class="button button-large desktop-only" href="/#install-guide" data-analytics-location="hero"><svg class="icon" aria-hidden="true"><use href="#i-apple"/></svg>Скачать для Mac</a>
        <button class="button button-large mobile-only" type="button" data-copy-link="${escapeHtml(canonical)}" data-default-label="Скопировать ссылку для Mac" data-copied-label="Ссылка скопирована" data-analytics-location="hero"><svg class="icon" aria-hidden="true"><use href="#i-link"/></svg><span data-copy-label>Скопировать ссылку для Mac</span></button>
        <a class="button button-secondary button-large" href="/#mcp" data-analytics-location="hero">Подключить MCP</a>
      </div>
      <p class="requirements">${item.requirements ?? DEFAULT_REQUIREMENTS}</p>
${heroShotHtml}
    </section>

    <section class="section wrap" aria-labelledby="problems-title">
      <h2 id="problems-title">${item.problemsTitle ?? ''}</h2>
      <div class="case-grid-2">
${problems.map(problem => `        <article class="case-card">
          <h3>${problem.title ?? ''}</h3>
          <p>${problem.text ?? problem.description ?? ''}</p>
        </article>`).join('\n')}
      </div>
    </section>
${renderComparisonSection(item.comparison)}
    <section class="section wrap" aria-labelledby="workflow-title">
      <h2 id="workflow-title">${item.workflowTitle ?? ''}</h2>
      <p class="lead">${item.workflowLead ?? ''}</p>
      <ol class="step-grid">
${steps.map((step, index) => `        <li class="step-card">
          <span class="step-num" aria-hidden="true">${String(index + 1).padStart(2, '0')}</span>
          <h3>${step.title ?? ''}</h3>
          <p>${step.text ?? step.description ?? ''}</p>
        </li>`).join('\n')}
      </ol>
${secondaryShotHtml ? `${secondaryShotHtml}\n` : ''}    </section>

    <section class="section wrap" aria-labelledby="ai-title">
      <h2 id="ai-title">${ai.title ?? ''}</h2>
      <p class="lead">${ai.lead ?? ''}</p>

      <div class="chat" aria-label="Примеры работы ИИ-агента с библиотекой встреч Pisa по MCP">
        <div class="chat-bar">
          <div class="chat-tabs" role="tablist" aria-label="Сценарии запросов к ИИ-агенту">
${tabs.map((tab, index) => {
  const label = tab.label ?? tab.title ?? tab.tab ?? `Сценарий ${index + 1}`;
  const selected = index === 0 ? 'true' : 'false';
  const tabindexAttr = index > 0 ? ' tabindex="-1"' : '';
  return `            <button class="chat-tab" type="button" role="tab" id="tab-${escapeHtml(slug)}-${index}" aria-selected="${selected}" aria-controls="panel-${escapeHtml(slug)}-${index}"${tabindexAttr} data-analytics-tab="case_mcp_${index + 1}">${label}</button>`;
}).join('\n')}
          </div>
          <span class="chat-meta" aria-hidden="true">ИИ&#8209;агент · MCP Pisa</span>
        </div>

${tabs.map((tab, index) => renderChatTabPanel(slug, tab, index)).join('\n\n')}

        <div class="chat-foot">${ai.foot ?? DEFAULT_CHAT_FOOT}</div>
      </div>

      <div class="prompts-block">
        <h3>${promptsTitle}</h3>
        <div class="prompt-grid">
${prompts.map(({ label, text }) => `          <div class="prompt-card">
            ${label ? `<p class="prompt-label">${escapeHtml(label)}</p>\n            ` : ''}<div class="code prompt-code">
              <code>${escapeHtml(text)}</code>
              <button class="copy" type="button" aria-label="Скопировать промпт">Копировать</button>
              <span class="copy-status" role="status" aria-live="polite"></span>
            </div>
          </div>`).join('\n')}
        </div>
      </div>

      <div class="mcp-connect">
        <div class="mcp-connect-head">
          <p class="mcp-connect-title">Подключается одной командой&nbsp;— сервер уже внутри приложения</p>
          <a class="text-link mcp-doc-link" href="https://github.com/docomoz/pisa/blob/main/docs/mcp.md" data-analytics-destination="source"><span class="mcp-doc-label">Все инструменты MCP</span> <span aria-hidden="true">→</span></a>
        </div>
        <div class="code code-surface">
          <code>${MCP_COMMAND}</code>
          <button class="copy" type="button" aria-label="Скопировать команду подключения MCP">Копировать</button>
          <span class="copy-status" role="status" aria-live="polite"></span>
        </div>
        <p class="fine mcp-fine">Для Codex выполните <code>${CODEX_MCP_COMMAND}</code>&#8288;. Примеры для&nbsp;других клиентов есть <a class="inline-link" data-lightbox href="/assets/settings-mcp.png" aria-label="Настройки Pisa, раздел «Экспорт и MCP». Автоэкспорт в Markdown и настройка доступа MCP.">в&nbsp;разделе «Экспорт и&nbsp;MCP»</a>. Сервер запускается локально по&nbsp;stdio только на&nbsp;чтение, не&nbsp;открывает портов и&nbsp;не&nbsp;передаёт аудио.</p>
      </div>
    </section>

    <section class="section wrap" aria-labelledby="faq-title">
      <h2 id="faq-title">Частые вопросы</h2>
      <div class="faq-grid">
${faqs.map(({ q, a }, index) => `        <article class="faq-card faq-item${index === 0 ? ' is-open' : ''}">
          <h3>
            <button type="button" class="faq-toggle" aria-expanded="${index === 0 ? 'true' : 'false'}">
              <span class="faq-question">${typographicHtml(q)}</span>
              <svg class="faq-chevron" viewBox="0 0 24 24" aria-hidden="true"><path d="m6 9 6 6 6-6"/></svg>
            </button>
          </h3>
          <p>${typographicHtml(a)}</p>
        </article>`).join('\n')}
      </div>
    </section>

    <section class="section wrap" aria-labelledby="related-title">
      <div class="section-head-row">
        <h2 id="related-title">Другие сценарии</h2>
        <a class="text-link" href="/cases/">Все ${totalCases}&nbsp;сценариев <span aria-hidden="true">→</span></a>
      </div>
      <div class="related-grid">
${relatedItems.map(renderCaseCardLink).join('\n')}
      </div>
    </section>

    <section class="section wrap" aria-labelledby="case-cta-title">
      <div class="case-cta">
        <img src="/assets/mark.svg" alt="" width="48" height="48">
        <h2 id="case-cta-title">Попробуйте Pisa на&nbsp;ближайшей встрече</h2>
        <p class="requirements">${DEFAULT_REQUIREMENTS}</p>
        <a class="button button-large desktop-only" href="/#install-guide" data-analytics-location="install"><svg class="icon" aria-hidden="true"><use href="#i-apple"/></svg>Скачать для Mac</a>
        <button class="button button-large mobile-only" type="button" data-copy-link="${escapeHtml(canonical)}" data-default-label="Скопировать ссылку для Mac" data-copied-label="Ссылка скопирована" data-analytics-location="install"><svg class="icon" aria-hidden="true"><use href="#i-link"/></svg><span data-copy-label>Скопировать ссылку для Mac</span></button>
        <p class="install-steps mobile-only">Откройте ссылку на&nbsp;Mac, чтобы скачать приложение</p>
      </div>
    </section>
  </main>

${renderFooter()}

${renderLightbox()}
</body>`)}
</html>
`;
}

function renderSitemap(cases) {
  const urls = [
    `${SITE_ORIGIN}/`,
    `${SITE_ORIGIN}/privacy/`,
    `${SITE_ORIGIN}/en/`,
    `${SITE_ORIGIN}/en/privacy/`,
    `${SITE_ORIGIN}/cases/`,
    ...cases.map(item => `${SITE_ORIGIN}/cases/${item.slug}/`),
  ];
  return `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
${urls.map(url => `  <url>\n    <loc>${escapeHtml(url)}</loc>\n  </url>`).join('\n')}
</urlset>
`;
}

function renderRobots() {
  return `User-agent: *\nAllow: /\nSitemap: ${SITE_ORIGIN}/sitemap.xml\n`;
}

export async function renderCases({ root = DEFAULT_ROOT } = {}) {
  const resolvedRoot = path.resolve(root);
  const casesModuleUrl = pathToFileURL(path.join(resolvedRoot, 'content/cases/index.mjs')).href;
  const { CASES, CASE_CATEGORIES } = await import(casesModuleUrl);

  const caseBySlug = new Map(CASES.map(item => [item.slug, item]));
  const distDir = path.join(resolvedRoot, 'dist');
  const generatedFiles = {};

  const writeGenerated = async (publicPath, content, mimeType) => {
    const filePath = path.join(distDir, publicPath.slice(1));
    await mkdir(path.dirname(filePath), { recursive: true });
    await writeFile(filePath, content, 'utf8');
    generatedFiles[publicPath] = mimeType;
  };

  await writeGenerated(
    '/cases/index.html',
    renderHubPage(CASES, CASE_CATEGORIES),
    'text/html; charset=utf-8',
  );

  for (const item of CASES) {
    await writeGenerated(
      `/cases/${item.slug}/index.html`,
      renderCasePage(item, caseBySlug, CASES.length),
      'text/html; charset=utf-8',
    );
  }

  await writeGenerated('/sitemap.xml', renderSitemap(CASES), 'application/xml; charset=utf-8');
  await writeGenerated('/robots.txt', renderRobots(), 'text/plain; charset=utf-8');

  return generatedFiles;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const generated = await renderCases();
  console.log(`Rendered ${Object.keys(generated).length} files`);
}
