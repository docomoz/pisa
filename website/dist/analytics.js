const measurementId = document.querySelector('meta[name="pisa-ga-measurement-id"]')?.content;

if (measurementId && /^G-[A-Z0-9]+$/.test(measurementId)) {
  const script = document.createElement('script');
  script.async = true;
  script.src = `https://www.googletagmanager.com/gtag/js?id=${encodeURIComponent(measurementId)}`;
  document.head.appendChild(script);

  window.dataLayer = window.dataLayer || [];
  function gtag() { window.dataLayer.push(arguments); }
  gtag('js', new Date());
  const allowedUtmParams = ['utm_source', 'utm_medium', 'utm_campaign', 'utm_content', 'utm_term'];
  let pageLocation = window.location.origin + window.location.pathname;
  try {
    const currentUrl = new URL(pageLocation + (window.location.search || ''));
    const cleanUrl = new URL(pageLocation);
    for (const key of allowedUtmParams) {
      const value = currentUrl.searchParams.get(key);
      if (value) cleanUrl.searchParams.set(key, value);
    }
    pageLocation = cleanUrl.href;
  } catch {}
  let pageReferrer = '';
  try { if (document.referrer) pageReferrer = new URL(document.referrer).origin; } catch {}
  const pageTitle = document.title?.trim() || 'Pisa';
  const siteLocale = document.documentElement?.lang?.toLowerCase().startsWith('en') ? 'en' : 'ru';
  gtag('config', measurementId, {
    page_location: pageLocation,
    page_referrer: pageReferrer,
    page_title: pageTitle,
    site_locale: siteLocale,
    allow_google_signals: false,
    allow_ad_personalization_signals: false,
  });

  // Only fixed event names and enumerated values are sent, never user input or URLs.
  const locations = new Set(['header', 'hero', 'install']);
  const destinations = new Set(['source', 'install_guide', 'privacy', 'issues']);
  const caseCategories = new Set(['all', 'it', 'management', 'ai', 'business', 'calls']);
  const languages = new Set(['ru', 'en']);
  const tabIds = new Set([
    'demo', 'theme_light', 'theme_dark',
    'mcp_day', 'mcp_promises', 'mcp_spec',
    'gallery_labeling', 'gallery_navigation', 'gallery_settings',
    'case_mcp_1', 'case_mcp_2',
  ]);
  const videoActions = new Set(['play', 'pause', 'chapter_player', 'chapter_search', 'chapter_voices', 'chapter_terms']);
  const simpleEvents = new Set(['copy_install_command', 'copy_mcp_command', 'copy_prompt', 'contact_click', 'homebrew_spoiler_open']);
  window.pisaTrack = (name, value) => {
    if ((name === 'install_guide_click' || name === 'mcp_guide_click') && locations.has(value)) {
      gtag('event', name, { cta_location: value });
    } else if (name === 'download_click' || name === 'copy_site_link') {
      if (locations.has(value)) gtag('event', name, { cta_location: value });
      else gtag('event', name);
    } else if (name === 'github_click' && destinations.has(value)) {
      gtag('event', name, { github_destination: value });
    } else if (name === 'cases_filter_select' && caseCategories.has(value)) {
      gtag('event', name, { case_category: value });
    } else if (name === 'tab_select' && tabIds.has(value)) {
      gtag('event', name, { tab_id: value });
    } else if (name === 'demo_video_interaction' && videoActions.has(value)) {
      gtag('event', name, { video_action: value });
    } else if (name === 'language_switch' && languages.has(value)) {
      gtag('event', name, { target_language: value });
    } else if (simpleEvents.has(name)) {
      gtag('event', name);
    }
  };
  document.addEventListener('click', event => {
    const link = event.target.closest?.('a');
    if (!link) return;
    const href = link.getAttribute('href');
    const langTarget = link.getAttribute('data-analytics-lang');
    if (langTarget && languages.has(langTarget)) {
      if (!event.defaultPrevented && event.button === 0 && !event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey && (!link.target || link.target === '_self') && link.href) {
        event.preventDefault();
        let navigated = false;
        const navigate = () => {
          if (!navigated) { navigated = true; window.location.assign(link.href); }
        };
        gtag('event', 'language_switch', { target_language: langTarget, event_callback: navigate, event_timeout: 350 });
        window.setTimeout(navigate, 350);
      } else {
        window.pisaTrack('language_switch', langTarget);
      }
      return;
    }
    if (href === '#install-guide' || href === '/#install-guide' || href === '/ru/#install-guide' || href === '/en/#install-guide') {
      window.pisaTrack('install_guide_click', link.getAttribute('data-analytics-location'));
    } else if (href === '#mcp' || href === '/#mcp' || href === '/ru/#mcp' || href === '/en/#mcp') {
      window.pisaTrack('mcp_guide_click', link.getAttribute('data-analytics-location'));
    } else if (href === '/download') {
      const location = link.getAttribute('data-analytics-location');
      const params = locations.has(location) ? { cta_location: location } : {};
      // Let the event leave the page before a same-tab download redirect.
      if (!event.defaultPrevented && event.button === 0 && !event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey && !link.hasAttribute('download') && (!link.target || link.target === '_self')) {
        event.preventDefault();
        let navigated = false;
        const navigate = () => {
          if (!navigated) { navigated = true; window.location.assign(link.href); }
        };
        gtag('event', 'download_click', { ...params, event_callback: navigate, event_timeout: 700 });
        window.setTimeout(navigate, 700);
      } else {
        window.pisaTrack('download_click', location);
      }
    } else if (href?.startsWith('https://github.com/docomoz/pisa')) {
      window.pisaTrack('github_click', link.getAttribute('data-analytics-destination'));
    } else if (href === 'https://t.me/docomoz' || href === 'mailto:maxim@docomoz.com') {
      window.pisaTrack('contact_click');
    }
  });
}
