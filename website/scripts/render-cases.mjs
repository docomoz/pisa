import { mkdir, writeFile } from 'node:fs/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';
import path from 'node:path';

const SITE_ORIGIN = 'https://getpisa.app';
const DEFAULT_ROOT = fileURLToPath(new URL('../', import.meta.url));
const DEFAULT_REQUIREMENTS = {
  ru: 'Бесплатно · Без аккаунта и&nbsp;подписок · Apple&nbsp;Silicon от&nbsp;8&nbsp;ГБ&nbsp;RAM · macOS&nbsp;15 и&nbsp;новее',
  en: 'Free · No account or&nbsp;subscriptions · Apple&nbsp;Silicon 8&nbsp;GB+&nbsp;RAM · macOS&nbsp;15+',
};
const DEFAULT_CHAT_FOOT = {
  ru: 'Ссылки <code>pisa://</code> открывают нужную реплику в&nbsp;Pisa сразу на&nbsp;той секунде аудио, чтобы переслушать точные слова',
  en: '<code>pisa://</code> links open the exact utterance in&nbsp;Pisa at&nbsp;that second of&nbsp;audio so you can replay the exact words',
};
const MCP_COMMAND = 'claude mcp add pisa -- /Applications/Pisa.app/Contents/Helpers/pisa-mcp';
const CODEX_MCP_COMMAND = 'codex mcp add pisa -- /Applications/Pisa.app/Contents/Helpers/pisa-mcp';
const CATEGORY_IDS = {
  'IT и разработка': 'it',
  'Менеджмент': 'management',
  'ИИ и база знаний': 'ai',
  'Исследования и бизнес': 'business',
  'Программы для звонков': 'calls',
  'Engineering & IT': 'it',
  'Management': 'management',
  'AI & Knowledge Base': 'ai',
  'Research & Business': 'business',
  'Call Apps': 'calls',
};
const CATEGORY_FILTER_LABELS = {
  'Программы для звонков': 'Звонки',
  'Call Apps': 'Calls',
};

const LOCALE_COPY = {
  ru: {
    lang: 'ru',
    ogLocale: 'ru_RU',
    ogLocaleAlt: 'en_US',
    homePath: '/',
    casesPath: '/cases/',
    privacyPath: '/privacy/',
    mcpHref: '/#mcp',
    featuresHref: '/#features',
    privacyAnchorHref: '/#privacy',
    installHref: '/#install-guide',
    siteCopyUrl: 'https://getpisa.app',
    brandAria: 'Pisa, на главную страницу',
    navAria: 'Основная навигация',
    navMcp: 'Для <span class="nowrap">ИИ-агентов</span>',
    navFeatures: 'Возможности',
    navCases: 'Сценарии',
    navPrivacy: 'Приватность',
    langSwitchCode: 'EN',
    langSwitchHreflang: 'en',
    langSwitchAria: 'English version',
    langSwitchFooter: 'English',
    langSwitchQuery: 'en',
    downloadShort: 'Скачать',
    downloadMac: 'Скачать для Mac',
    linkShort: 'Ссылка',
    linkCopiedShort: 'Скопировано',
    headerCopyAria: 'Скопировать ссылку на сайт Pisa',
    copyForMac: 'Скопировать ссылку для Mac',
    copiedForMac: 'Ссылка скопирована',
    mobileInstallHint: 'Откройте ссылку на&nbsp;Mac, чтобы скачать приложение',
    footerTagline: 'Запись и&nbsp;расшифровка встреч на&nbsp;Mac',
    footerPrivacy: 'Конфиденциальность',
    footerReleases: 'Версии',
    footerContact: 'Написать автору',
    lightboxAria: 'Снимок экрана Pisa',
    lightboxHint: 'Нажмите на снимок, чтобы приблизить',
    lightboxClose: 'Закрыть',
    breadcrumbsAria: 'Хлебные крошки',
    breadcrumbHome: 'Главная',
    breadcrumbCases: 'Сценарии',
    cardMore: 'Открыть сценарий',
    hubTitle: 'Сценарии использования Pisa — расшифровка встреч на Mac',
    hubDescription: '16 сценариев записи и расшифровки встреч локально на Mac: IT, менеджмент, Zoom, Контур.Толк, Телемост, Google Meet, Telegram, Obsidian и MCP для ИИ-агента.',
    hubOgAlt: 'Сценарии использования Pisa на Mac',
    hubH1: 'Сценарии использования Pisa',
    hubLead: 'Pisa записывает и&nbsp;расшифровывает встречи локально на&nbsp;Mac, узнаёт коллег по&nbsp;голосу и&nbsp;отдаёт тексты в&nbsp;оформленный PDF, Markdown для Obsidian или вашему <span class="nowrap">ИИ-агенту</span> по&nbsp;MCP. Выберите сценарий вашей команды.',
    hubFiltersAria: 'Фильтр сценариев по категориям',
    hubFilterAll: 'Все',
    ctaHeading: 'Попробуйте Pisa на&nbsp;ближайшей встрече',
    comparisonAria: 'Сравнение подходов',
    shotZoomAria: 'Открыть снимок экрана в полном размере',
    connectMcp: 'Подключить MCP',
    chatAria: 'Примеры работы ИИ-агента с библиотекой встреч Pisa по MCP',
    chatTabsAria: 'Сценарии запросов к ИИ-агенту',
    chatTabFallback: index => `Сценарий ${index + 1}`,
    chatMeta: 'ИИ&#8209;агент · MCP Pisa',
    defaultPromptsTitle: 'Готовые промпты для ИИ&#8209;агента',
    copyPromptAria: 'Скопировать промпт',
    copyLabel: 'Копировать',
    mcpConnectTitle: 'Подключается одной командой&nbsp;— сервер уже внутри приложения',
    mcpDocLabel: 'Все инструменты MCP',
    mcpCopyAria: 'Скопировать команду подключения MCP',
    mcpFineHtml: `Для Codex выполните <code>${CODEX_MCP_COMMAND}</code>&#8288;. Примеры для&nbsp;других клиентов есть <a class="inline-link" data-lightbox href="/assets/settings-mcp.png" aria-label="Настройки Pisa, раздел «Экспорт и MCP». Автоэкспорт в Markdown и настройка доступа MCP.">в&nbsp;разделе «Экспорт и&nbsp;MCP»</a>. Сервер запускается локально по&nbsp;stdio только на&nbsp;чтение, не&nbsp;открывает портов и&nbsp;не&nbsp;передаёт аудио.`,
    faqHeading: 'Частые вопросы',
    relatedHeading: 'Другие сценарии',
    relatedAll: total => `Все ${total}&nbsp;сценариев`,
  },
  en: {
    lang: 'en',
    ogLocale: 'en_US',
    ogLocaleAlt: 'ru_RU',
    homePath: '/en/',
    casesPath: '/en/cases/',
    privacyPath: '/en/privacy/',
    mcpHref: '/en/#mcp',
    featuresHref: '/en/#features',
    privacyAnchorHref: '/en/#privacy',
    installHref: '/en/#install-guide',
    siteCopyUrl: 'https://getpisa.app/en/',
    brandAria: 'Pisa, home page',
    navAria: 'Main navigation',
    navMcp: 'For <span class="nowrap">AI&nbsp;agents</span>',
    navFeatures: 'Features',
    navCases: 'Use Cases',
    navPrivacy: 'Privacy',
    langSwitchCode: 'RU',
    langSwitchHreflang: 'ru',
    langSwitchAria: 'Русская версия',
    langSwitchFooter: 'Русский',
    langSwitchQuery: 'ru',
    downloadShort: 'Download',
    downloadMac: 'Download for Mac',
    linkShort: 'Link',
    linkCopiedShort: 'Copied',
    headerCopyAria: 'Copy link to Pisa website',
    copyForMac: 'Copy link for Mac',
    copiedForMac: 'Link copied',
    mobileInstallHint: 'Open this link on your Mac to download the app',
    footerTagline: 'Local meeting transcription on&nbsp;Mac',
    footerPrivacy: 'Privacy',
    footerReleases: 'Releases',
    footerContact: 'Contact author',
    lightboxAria: 'Pisa screenshot',
    lightboxHint: 'Tap screenshot to zoom',
    lightboxClose: 'Close',
    breadcrumbsAria: 'Breadcrumbs',
    breadcrumbHome: 'Home',
    breadcrumbCases: 'Use Cases',
    cardMore: 'Open use case',
    hubTitle: 'Pisa Use Cases — Local Meeting Transcription on Mac',
    hubDescription: '16 local Mac meeting recording and transcription workflows: engineering, management, Zoom, Google Meet, Telegram, Obsidian, and MCP for AI agents.',
    hubOgAlt: 'Pisa use cases on Mac',
    hubH1: 'Pisa Use Cases',
    hubLead: 'Pisa records and transcribes meetings locally on&nbsp;your Mac, recognizes teammates by&nbsp;voice, and exports transcripts to&nbsp;formatted PDF, Markdown for Obsidian, or&nbsp;your <span class="nowrap">AI&nbsp;agent</span> via MCP. Pick the workflow that fits your team.',
    hubFiltersAria: 'Filter use cases by category',
    hubFilterAll: 'All',
    ctaHeading: 'Try Pisa on your next meeting',
    comparisonAria: 'Approach comparison',
    shotZoomAria: 'Open screenshot at full size',
    connectMcp: 'Connect MCP',
    chatAria: 'Examples of an AI agent working with Pisa meeting transcripts via MCP',
    chatTabsAria: 'AI agent query examples',
    chatTabFallback: index => `Scenario ${index + 1}`,
    chatMeta: 'AI agent · Pisa MCP',
    defaultPromptsTitle: 'Ready-to-use prompts for your AI agent',
    copyPromptAria: 'Copy prompt',
    copyLabel: 'Copy',
    mcpConnectTitle: 'Connects with a single command — the server is already inside the app',
    mcpDocLabel: 'All MCP tools',
    mcpCopyAria: 'Copy MCP setup command',
    mcpFineHtml: `For Codex, run <code>${CODEX_MCP_COMMAND}</code>&#8288;. Examples for other clients are in <a class="inline-link" data-lightbox href="/assets/en/settings-mcp.png" aria-label="Pisa Settings, Export &amp; MCP tab. Markdown auto-export and local MCP access setup.">Settings → Export &amp;&nbsp;MCP</a>. The server runs locally over read-only stdio, opens no network ports, and never shares audio.`,
    faqHeading: 'Frequently asked questions',
    relatedHeading: 'More use cases',
    relatedAll: total => `All ${total} use cases`,
  },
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

function applyTypographyToText(text, locale = 'ru') {
  const input = String(text);
  if (locale === 'en') {
    return input
      .replace(
        /(?<=^|[\s(“"—/]|&nbsp;)(\d+(?:[.,]\d+)?)\s+(%|₽|\$|€|(?:[KMGT]?B\+?|[KMGT]?B|RAM|Mbps|Gbps|MHz|GHz|kHz|Hz|ms|dB)(?![\p{L}\p{N}]))/giu,
        '$1&nbsp;$2',
      )
      .replace(/(?<=^|[\s(“"—]|&nbsp;)([KMGT]?B\+?)\s+(RAM)(?![\p{L}\p{N}])/giu, '$1&nbsp;$2');
  }
  return input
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

function typographicHtml(text, locale = 'ru') {
  const html = wrapPisaScheme(escapeHtml(text));
  return html
    .split(/(<code\b[^>]*>[\s\S]*?<\/code>|<[^>]+>|https?:\/\/[^\s<]+)/gi)
    .map((part, index) => (index % 2 === 1 ? part : wrapHyphenatedWords(applyTypographyToText(part, locale))))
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

function renderHeader({ isHub = false, locale = 'ru', alternatePath = '/en/cases/' } = {}) {
  const t = LOCALE_COPY[locale];
  const casesAttrs = isHub
    ? 'class="nav-primary nav-active" aria-current="page"'
    : 'class="nav-primary nav-active"';
  const switchHref = `${alternatePath}?lang=${t.langSwitchQuery}`;
  return `  <header class="header">
    <div class="header-inner wrap">
      <a class="brand" href="${t.homePath}" aria-label="${t.brandAria}"><img src="/assets/mark-header.svg" alt="" width="24" height="24">Pisa</a>
      <nav aria-label="${t.navAria}">
        <a class="nav-secondary" href="${t.mcpHref}">${t.navMcp}</a>
        <a class="nav-secondary" href="${t.featuresHref}">${t.navFeatures}</a>
        <a ${casesAttrs} href="${t.casesPath}">${t.navCases}</a>
        <a class="nav-secondary" href="${t.privacyAnchorHref}">${t.navPrivacy}</a>
        <a class="header-source" href="https://github.com/docomoz/pisa" data-analytics-destination="source">GitHub</a>
        <a class="nav-lang" href="${escapeHtml(switchHref)}" hreflang="${t.langSwitchHreflang}" lang="${t.langSwitchHreflang}" data-analytics-lang="${t.langSwitchQuery}" aria-label="${t.langSwitchAria}">${t.langSwitchCode}</a>
        <a class="button button-small desktop-only" href="${t.installHref}" data-analytics-location="header">${t.downloadShort}</a>
        <button class="button button-small mobile-only header-copy-link" type="button" data-copy-link="${t.siteCopyUrl}" data-default-label="${t.linkShort}" data-copied-label="${t.linkCopiedShort}" data-analytics-location="header" aria-label="${t.headerCopyAria}"><svg class="icon" aria-hidden="true"><use href="#i-link"/></svg><span data-copy-label>${t.linkShort}</span></button>
      </nav>
    </div>
  </header>`;
}

function renderFooter({ locale = 'ru', alternatePath = '/en/cases/' } = {}) {
  const t = LOCALE_COPY[locale];
  const switchHref = `${alternatePath}?lang=${t.langSwitchQuery}`;
  return `  <footer class="footer">
    <div class="footer-inner wrap">
      <div class="footer-brand">
        <a class="brand" href="${t.homePath}" aria-label="${t.brandAria}"><img src="/assets/mark-header.svg" alt="" width="24" height="24">Pisa</a>
        <p>${t.footerTagline}</p>
      </div>
      <div class="footer-links">
        <a href="${t.casesPath}">${t.navCases}</a>
        <a href="${t.privacyPath}">${t.footerPrivacy}</a>
        <a href="https://github.com/docomoz/pisa/releases/latest" data-analytics-destination="source">${t.footerReleases}</a>
        <a href="https://github.com/docomoz/pisa" data-analytics-destination="source">GitHub</a>
        <a href="https://t.me/docomoz">${t.footerContact}</a>
        <a href="${escapeHtml(switchHref)}" hreflang="${t.langSwitchHreflang}" lang="${t.langSwitchHreflang}" data-analytics-lang="${t.langSwitchQuery}">${t.langSwitchFooter}</a>
      </div>
    </div>
  </footer>`;
}

function renderLightbox(locale = 'ru') {
  const t = LOCALE_COPY[locale];
  return `  <dialog class="lightbox" aria-label="${t.lightboxAria}">
    <div class="lightbox-stage">
      <img alt="">
    </div>
    <p class="lightbox-hint" aria-live="polite">${t.lightboxHint}</p>
    <button class="lightbox-close" type="button" aria-label="${t.lightboxClose}"><span aria-hidden="true">×</span></button>
  </dialog>`;
}

function renderHead({
  locale = 'ru',
  title,
  description,
  canonical,
  ruUrl,
  enUrl,
  ogType,
  ogImage,
  ogImageWidth = 1200,
  ogImageHeight = 630,
  ogImageAlt,
  jsonLd,
}) {
  const t = LOCALE_COPY[locale];
  return `<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <script>try{if(/Android|webOS|iPhone|iPod|BlackBerry|IEMobile|Opera Mini/i.test(navigator.userAgent)||(navigator.maxTouchPoints>0&&window.matchMedia('(pointer: coarse) and (max-width: 900px)').matches))document.documentElement.classList.add('is-mobile')}catch{}</script>
  <meta name="theme-color" content="#ffffff">
  <meta name="description" content="${escapeHtml(description)}">
  <title>${escapeHtml(title)}</title>
  <link rel="canonical" href="${escapeHtml(canonical)}">
  <link rel="alternate" hreflang="ru" href="${escapeHtml(ruUrl)}">
  <link rel="alternate" hreflang="en" href="${escapeHtml(enUrl)}">
  <link rel="alternate" hreflang="x-default" href="${escapeHtml(enUrl)}">
  <meta property="og:type" content="${escapeHtml(ogType)}">
  <meta property="og:locale" content="${t.ogLocale}">
  <meta property="og:locale:alternate" content="${t.ogLocaleAlt}">
  <meta property="og:site_name" content="Pisa">
  <meta property="og:title" content="${escapeHtml(title)}">
  <meta property="og:description" content="${escapeHtml(description)}">
  <meta property="og:url" content="${escapeHtml(canonical)}">
  <meta property="og:image" content="${escapeHtml(ogImage)}">
  <meta property="og:image:type" content="image/png">
  <meta property="og:image:width" content="${Number(ogImageWidth)}">
  <meta property="og:image:height" content="${Number(ogImageHeight)}">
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

function renderCaseCardLink(item, locale = 'ru') {
  const t = LOCALE_COPY[locale];
  return `        <a class="case-card-link" href="${t.casesPath}${escapeHtml(item.slug)}/">
          <span class="case-badge">${escapeHtml(item.badge)}</span>
          <h3>${escapeHtml(item.navTitle)}</h3>
          <p>${renderCardSummary(item)}</p>
          <span class="case-card-more">${t.cardMore} <span aria-hidden="true">→</span></span>
        </a>`;
}

function renderHubPage(cases, categories, locale = 'ru') {
  const t = LOCALE_COPY[locale];
  const title = t.hubTitle;
  const description = t.hubDescription;
  const ruUrl = `${SITE_ORIGIN}/cases/`;
  const enUrl = `${SITE_ORIGIN}/en/cases/`;
  const canonical = locale === 'en' ? enUrl : ruUrl;
  const alternatePath = locale === 'en' ? '/cases/' : '/en/cases/';
  const ogImage = locale === 'en' ? `${SITE_ORIGIN}/assets/en/meeting.png` : `${SITE_ORIGIN}/assets/og/cases.png`;
  const ogImageWidth = locale === 'en' ? 2316 : 1200;
  const ogImageHeight = locale === 'en' ? 1408 : 630;
  const ogImageAlt = t.hubOgAlt;

  const jsonLd = {
    '@context': 'https://schema.org',
    '@graph': [
      {
        '@type': 'BreadcrumbList',
        itemListElement: [
          { '@type': 'ListItem', position: 1, name: t.breadcrumbHome, item: `${SITE_ORIGIN}${t.homePath}` },
          { '@type': 'ListItem', position: 2, name: t.breadcrumbCases, item: canonical },
        ],
      },
      {
        '@type': 'CollectionPage',
        name: title,
        description,
        url: canonical,
        inLanguage: t.lang,
        mainEntity: {
          '@type': 'ItemList',
          itemListElement: cases.map((item, index) => ({
            '@type': 'ListItem',
            position: index + 1,
            url: `${SITE_ORIGIN}${t.casesPath}${item.slug}/`,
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
${groupCases.map(item => renderCaseCardLink(item, locale)).join('\n')}
      </div>
    </section>`;
    })
    .join('\n\n');

  return `<!doctype html>
<html lang="${t.lang}">
${renderHead({
  locale,
  title,
  description,
  canonical,
  ruUrl,
  enUrl,
  ogType: 'website',
  ogImage,
  ogImageWidth,
  ogImageHeight,
  ogImageAlt,
  jsonLd,
})}
${normalizeBodyHyphens(`<body>
${renderSvgSprite()}

${renderHeader({ isHub: true, locale, alternatePath })}

  <main id="top">
    <nav class="breadcrumbs wrap" aria-label="${t.breadcrumbsAria}">
      <a href="${t.homePath}">${t.breadcrumbHome}</a>
      <span class="breadcrumbs-sep" aria-hidden="true">/</span>
      <span aria-current="page">${t.breadcrumbCases}</span>
    </nav>

    <section class="hub-hero wrap" aria-labelledby="hub-title">
      <h1 id="hub-title">${t.hubH1}</h1>
      <p class="lead">${t.hubLead}</p>
      <div class="hub-filters" role="group" aria-label="${t.hubFiltersAria}">
        <button class="hub-filter" type="button" data-filter="all" aria-pressed="true">${t.hubFilterAll} <span class="hub-filter-count">${cases.length}</span></button>
${filterButtonsHtml}
      </div>
      <p class="visually-hidden" data-hub-filter-status role="status" aria-live="polite"></p>
    </section>

${groupsHtml}

    <section class="section wrap" aria-labelledby="hub-cta-title">
      <div class="case-cta">
        <img src="/assets/mark.svg" alt="" width="48" height="48">
        <h2 id="hub-cta-title">${t.ctaHeading}</h2>
        <p class="requirements">${DEFAULT_REQUIREMENTS[locale]}</p>
        <a class="button button-large desktop-only" href="${t.installHref}" data-analytics-location="install"><svg class="icon" aria-hidden="true"><use href="#i-apple"/></svg>${t.downloadMac}</a>
        <button class="button button-large mobile-only" type="button" data-copy-link="${t.siteCopyUrl}" data-default-label="${t.copyForMac}" data-copied-label="${t.copiedForMac}" data-analytics-location="install"><svg class="icon" aria-hidden="true"><use href="#i-link"/></svg><span data-copy-label>${t.copyForMac}</span></button>
        <p class="install-steps mobile-only">${t.mobileInstallHint}</p>
      </div>
    </section>
  </main>

${renderFooter({ locale, alternatePath })}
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

function renderComparisonSection(comparison, locale = 'ru') {
  if (!comparison || !Array.isArray(comparison.rows) || !comparison.rows.length) return '';
  const t = LOCALE_COPY[locale];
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
      <div class="comparison-wrap" role="region" aria-label="${t.comparisonAria}" tabindex="0">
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

function renderCaseShot(shot, { priority = false, locale = 'ru' } = {}) {
  if (!shot || !shot.src) return '';
  const t = LOCALE_COPY[locale];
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
        <a data-lightbox data-caption="${escapeHtml(stripHtml(caption))}" href="${escapeHtml(src)}" aria-label="${t.shotZoomAria}">
          <img src="${escapeHtml(src)}" width="${width}" height="${height}" ${imgAttrs} alt="${escapeHtml(alt)}">
          <span class="zoom-hint" aria-hidden="true"><svg class="icon"><use href="#i-expand"/></svg></span>
        </a>
        <figcaption>${caption}</figcaption>
      </figure>`;
}

function renderCasePage(item, caseBySlug, totalCases, locale = 'ru') {
  const t = LOCALE_COPY[locale];
  const slug = String(item.slug);
  const ruUrl = `${SITE_ORIGIN}/cases/${slug}/`;
  const enUrl = `${SITE_ORIGIN}/en/cases/${slug}/`;
  const canonical = locale === 'en' ? enUrl : ruUrl;
  const alternatePath = locale === 'en' ? `/cases/${slug}/` : `/en/cases/${slug}/`;
  const screenshotSrc = normalizeRootPath(item.screenshot?.src);
  const heroShotHtml = renderCaseShot(item.screenshot, { priority: true, locale });
  const secondaryShotHtml = renderCaseShot(item.secondaryScreenshot, { priority: false, locale });
  const ogImage = locale === 'en' ? `${SITE_ORIGIN}${screenshotSrc}` : `${SITE_ORIGIN}/assets/og/${slug}.png`;
  const ogImageWidth = locale === 'en' ? (Number(item.screenshot?.width) || 2316) : 1200;
  const ogImageHeight = locale === 'en' ? (Number(item.screenshot?.height) || 1408) : 630;
  const ogImageAlt = String(item.seoTitle ?? `Pisa — ${item.navTitle ?? ''}`);
  const articleImage = `${SITE_ORIGIN}${screenshotSrc}`;

  const faqs = (Array.isArray(item.faq) ? item.faq : []).map(normalizeFaq);

  const jsonLd = {
    '@context': 'https://schema.org',
    '@graph': [
      {
        '@type': 'BreadcrumbList',
        itemListElement: [
          { '@type': 'ListItem', position: 1, name: t.breadcrumbHome, item: `${SITE_ORIGIN}${t.homePath}` },
          { '@type': 'ListItem', position: 2, name: t.breadcrumbCases, item: `${SITE_ORIGIN}${t.casesPath}` },
          { '@type': 'ListItem', position: 3, name: String(item.navTitle ?? ''), item: canonical },
        ],
      },
      {
        '@type': 'TechArticle',
        headline: String(item.seoTitle ?? ''),
        description: String(item.seoDescription ?? ''),
        inLanguage: t.lang,
        mainEntityOfPage: { '@type': 'WebPage', '@id': canonical },
        image: articleImage,
        about: {
          '@type': 'SoftwareApplication',
          name: 'Pisa',
          applicationCategory: 'BusinessApplication',
          operatingSystem: 'macOS 15+',
          url: `${SITE_ORIGIN}${t.homePath}`,
        },
        publisher: {
          '@type': 'Organization',
          name: 'Pisa',
          url: `${SITE_ORIGIN}${t.homePath}`,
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
  const promptsTitle = ai.promptsTitle ?? item.promptsTitle ?? t.defaultPromptsTitle;
  const prompts = (ai.prompts ?? item.prompts ?? []).map(normalizePrompt);
  const relatedItems = (Array.isArray(item.related) ? item.related : [])
    .map(relSlug => caseBySlug.get(relSlug))
    .filter(Boolean)
    .slice(0, 3);

  return `<!doctype html>
<html lang="${t.lang}">
${renderHead({
  locale,
  title: String(item.seoTitle ?? ''),
  description: String(item.seoDescription ?? ''),
  canonical,
  ruUrl,
  enUrl,
  ogType: 'article',
  ogImage,
  ogImageWidth,
  ogImageHeight,
  ogImageAlt,
  jsonLd,
})}
${normalizeBodyHyphens(`<body>
${renderSvgSprite()}

${renderHeader({ isHub: false, locale, alternatePath })}

  <main id="top">
    <nav class="breadcrumbs wrap" aria-label="${t.breadcrumbsAria}">
      <a href="${t.homePath}">${t.breadcrumbHome}</a>
      <span class="breadcrumbs-sep" aria-hidden="true">/</span>
      <a href="${t.casesPath}">${t.breadcrumbCases}</a>
      <span class="breadcrumbs-sep" aria-hidden="true">/</span>
      <span aria-current="page">${escapeHtml(item.navTitle)}</span>
    </nav>

    <section class="case-hero wrap" aria-labelledby="case-hero-title">
      <span class="case-badge">${escapeHtml(item.badge)}</span>
      <h1 id="case-hero-title">${item.h1 ?? escapeHtml(item.seoTitle)}</h1>
      <p class="lead case-hero-lead">${item.lead ?? escapeHtml(item.seoDescription)}</p>
      <div class="case-hero-actions">
        <a class="button button-large desktop-only" href="${t.installHref}" data-analytics-location="hero"><svg class="icon" aria-hidden="true"><use href="#i-apple"/></svg>${t.downloadMac}</a>
        <button class="button button-large mobile-only" type="button" data-copy-link="${escapeHtml(canonical)}" data-default-label="${t.copyForMac}" data-copied-label="${t.copiedForMac}" data-analytics-location="hero"><svg class="icon" aria-hidden="true"><use href="#i-link"/></svg><span data-copy-label>${t.copyForMac}</span></button>
        <a class="button button-secondary button-large" href="${t.mcpHref}" data-analytics-location="hero">${t.connectMcp}</a>
      </div>
      <p class="requirements">${item.requirements ?? DEFAULT_REQUIREMENTS[locale]}</p>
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
${renderComparisonSection(item.comparison, locale)}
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

      <div class="chat" aria-label="${t.chatAria}">
        <div class="chat-bar">
          <div class="chat-tabs" role="tablist" aria-label="${t.chatTabsAria}">
${tabs.map((tab, index) => {
  const label = tab.label ?? tab.title ?? tab.tab ?? t.chatTabFallback(index);
  const selected = index === 0 ? 'true' : 'false';
  const tabindexAttr = index > 0 ? ' tabindex="-1"' : '';
  return `            <button class="chat-tab" type="button" role="tab" id="tab-${escapeHtml(slug)}-${index}" aria-selected="${selected}" aria-controls="panel-${escapeHtml(slug)}-${index}"${tabindexAttr} data-analytics-tab="case_mcp_${index + 1}">${label}</button>`;
}).join('\n')}
          </div>
          <span class="chat-meta" aria-hidden="true">${t.chatMeta}</span>
        </div>

${tabs.map((tab, index) => renderChatTabPanel(slug, tab, index)).join('\n\n')}

        <div class="chat-foot">${ai.foot ?? DEFAULT_CHAT_FOOT[locale]}</div>
      </div>

      <div class="prompts-block">
        <h3>${promptsTitle}</h3>
        <div class="prompt-grid">
${prompts.map(({ label, text }) => `          <div class="prompt-card">
            ${label ? `<p class="prompt-label">${escapeHtml(label)}</p>\n            ` : ''}<div class="code prompt-code">
              <code>${escapeHtml(text)}</code>
              <button class="copy" type="button" aria-label="${t.copyPromptAria}">${t.copyLabel}</button>
              <span class="copy-status" role="status" aria-live="polite"></span>
            </div>
          </div>`).join('\n')}
        </div>
      </div>

      <div class="mcp-connect">
        <div class="mcp-connect-head">
          <p class="mcp-connect-title">${t.mcpConnectTitle}</p>
          <a class="text-link mcp-doc-link" href="https://github.com/docomoz/pisa/blob/main/docs/mcp.md" data-analytics-destination="source"><span class="mcp-doc-label">${t.mcpDocLabel}</span> <span aria-hidden="true">→</span></a>
        </div>
        <div class="code code-surface">
          <code>${MCP_COMMAND}</code>
          <button class="copy" type="button" aria-label="${t.mcpCopyAria}">${t.copyLabel}</button>
          <span class="copy-status" role="status" aria-live="polite"></span>
        </div>
        <p class="fine mcp-fine">${t.mcpFineHtml}</p>
      </div>
    </section>

    <section class="section wrap" aria-labelledby="faq-title">
      <h2 id="faq-title">${t.faqHeading}</h2>
      <div class="faq-grid">
${faqs.map(({ q, a }, index) => `        <article class="faq-card faq-item${index === 0 ? ' is-open' : ''}">
          <h3>
            <button type="button" class="faq-toggle" aria-expanded="${index === 0 ? 'true' : 'false'}">
              <span class="faq-question">${typographicHtml(q, locale)}</span>
              <svg class="faq-chevron" viewBox="0 0 24 24" aria-hidden="true"><path d="m6 9 6 6 6-6"/></svg>
            </button>
          </h3>
          <p>${typographicHtml(a, locale)}</p>
        </article>`).join('\n')}
      </div>
    </section>

    <section class="section wrap" aria-labelledby="related-title">
      <div class="section-head-row">
        <h2 id="related-title">${t.relatedHeading}</h2>
        <a class="text-link" href="${t.casesPath}">${t.relatedAll(totalCases)} <span aria-hidden="true">→</span></a>
      </div>
      <div class="related-grid">
${relatedItems.map(rel => renderCaseCardLink(rel, locale)).join('\n')}
      </div>
    </section>

    <section class="section wrap" aria-labelledby="case-cta-title">
      <div class="case-cta">
        <img src="/assets/mark.svg" alt="" width="48" height="48">
        <h2 id="case-cta-title">${t.ctaHeading}</h2>
        <p class="requirements">${DEFAULT_REQUIREMENTS[locale]}</p>
        <a class="button button-large desktop-only" href="${t.installHref}" data-analytics-location="install"><svg class="icon" aria-hidden="true"><use href="#i-apple"/></svg>${t.downloadMac}</a>
        <button class="button button-large mobile-only" type="button" data-copy-link="${escapeHtml(canonical)}" data-default-label="${t.copyForMac}" data-copied-label="${t.copiedForMac}" data-analytics-location="install"><svg class="icon" aria-hidden="true"><use href="#i-link"/></svg><span data-copy-label>${t.copyForMac}</span></button>
        <p class="install-steps mobile-only">${t.mobileInstallHint}</p>
      </div>
    </section>
  </main>

${renderFooter({ locale, alternatePath })}

${renderLightbox(locale)}
</body>`)}
</html>
`;
}

function renderSitemap(cases, enCases) {
  const urls = [
    `${SITE_ORIGIN}/`,
    `${SITE_ORIGIN}/privacy/`,
    `${SITE_ORIGIN}/en/`,
    `${SITE_ORIGIN}/en/privacy/`,
    `${SITE_ORIGIN}/cases/`,
    ...cases.map(item => `${SITE_ORIGIN}/cases/${item.slug}/`),
    `${SITE_ORIGIN}/en/cases/`,
    ...enCases.map(item => `${SITE_ORIGIN}/en/cases/${item.slug}/`),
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
  const enCasesModuleUrl = pathToFileURL(path.join(resolvedRoot, 'content/cases/en/index.mjs')).href;
  const { CASES_EN, CASE_CATEGORIES_EN } = await import(enCasesModuleUrl);

  const caseBySlug = new Map(CASES.map(item => [item.slug, item]));
  const enCaseBySlug = new Map(CASES_EN.map(item => [item.slug, item]));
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
    renderHubPage(CASES, CASE_CATEGORIES, 'ru'),
    'text/html; charset=utf-8',
  );

  for (const item of CASES) {
    await writeGenerated(
      `/cases/${item.slug}/index.html`,
      renderCasePage(item, caseBySlug, CASES.length, 'ru'),
      'text/html; charset=utf-8',
    );
  }

  await writeGenerated(
    '/en/cases/index.html',
    renderHubPage(CASES_EN, CASE_CATEGORIES_EN, 'en'),
    'text/html; charset=utf-8',
  );

  for (const item of CASES_EN) {
    await writeGenerated(
      `/en/cases/${item.slug}/index.html`,
      renderCasePage(item, enCaseBySlug, CASES_EN.length, 'en'),
      'text/html; charset=utf-8',
    );
  }

  await writeGenerated('/sitemap.xml', renderSitemap(CASES, CASES_EN), 'application/xml; charset=utf-8');
  await writeGenerated('/robots.txt', renderRobots(), 'text/plain; charset=utf-8');

  return generatedFiles;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const generated = await renderCases();
  console.log(`Rendered ${Object.keys(generated).length} files`);
}
