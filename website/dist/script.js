async function copyText(text) {
  if (navigator.clipboard?.writeText) {
    try {
      await navigator.clipboard.writeText(text);
      return true;
    } catch {
      // Fall back to execCommand for insecure local HTTP or restricted WebViews.
    }
  }
  if (typeof document.createElement !== 'function' || !document.body) return false;
  const textarea = document.createElement('textarea');
  textarea.value = text;
  textarea.setAttribute('readonly', '');
  textarea.style.position = 'fixed';
  textarea.style.top = '-9999px';
  textarea.style.left = '-9999px';
  textarea.style.opacity = '0';
  document.body.appendChild(textarea);
  textarea.focus?.({ preventScroll: true });
  textarea.select();
  textarea.setSelectionRange?.(0, text.length);
  let ok = false;
  try {
    ok = Boolean(document.execCommand?.('copy'));
  } catch {
    ok = false;
  }
  textarea.remove();
  return ok;
}

const isEnglishPage = () => Boolean(document.documentElement?.lang?.toLowerCase().startsWith('en'));

document.querySelectorAll('.code').forEach(block => {
  const copy = block.querySelector('.copy');
  const command = block.querySelector('code');
  const status = block.querySelector('.copy-status');
  if (!copy || !command) return;
  const isPrompt = block.classList.contains('prompt-code');
  const defaultCopyLabel = copy.textContent?.trim() || (isEnglishPage() ? 'Copy' : 'Копировать');
  let resetTimer = 0;
  copy.addEventListener('click', async () => {
    const en = isEnglishPage();
    const copied = await copyText(command.textContent);
    if (copied) {
      if (/^brew /.test(command.textContent)) window.pisaTrack?.('copy_install_command');
      else if (isPrompt) window.pisaTrack?.('copy_prompt');
      else if (/\bmcp\s+add\b/.test(command.textContent)) window.pisaTrack?.('copy_mcp_command');
      copy.textContent = en ? 'Copied' : 'Скопировано';
      if (status) status.textContent = en
        ? (isPrompt ? 'Prompt copied' : 'Command copied')
        : (isPrompt ? 'Промпт скопирован' : 'Команда скопирована');
      window.clearTimeout?.(resetTimer);
      resetTimer = window.setTimeout(() => { copy.textContent = defaultCopyLabel; }, 2200);
    } else {
      window.clearTimeout?.(resetTimer);
      copy.textContent = en
        ? (isPrompt ? 'Select text' : 'Select command')
        : (isPrompt ? 'Выделите текст' : 'Выделите команду');
      if (status) status.textContent = en
        ? (isPrompt ? 'Could not copy. Select the text manually.' : 'Could not copy. Select the command manually.')
        : (isPrompt ? 'Не удалось скопировать. Выделите текст вручную.' : 'Не удалось скопировать. Выделите команду вручную.');
    }
  });
});

// Accessible tablists (hero demo/theme switcher, MCP assistant scenarios, screenshot gallery).
document.querySelectorAll('[role="tablist"]').forEach(tablist => {
  const tabs = [...tablist.querySelectorAll('[role="tab"]')];
  if (!tabs.length) return;
  const selectTab = next => {
    const changed = next.getAttribute('aria-selected') !== 'true';
    tabs.forEach(tab => {
      const active = tab === next;
      tab.setAttribute('aria-selected', String(active));
      tab.tabIndex = active ? 0 : -1;
      const panel = document.getElementById(tab.getAttribute('aria-controls'));
      if (panel) panel.hidden = !active;
    });
    if (changed) {
      const tabId = next.dataset?.analyticsTab ?? next.getAttribute?.('data-analytics-tab');
      if (tabId) window.pisaTrack?.('tab_select', tabId);
    }
    if (typeof CustomEvent === 'function' && typeof tablist.dispatchEvent === 'function') {
      tablist.dispatchEvent(new CustomEvent('pisa:tabchange', { detail: { tab: next } }));
    }
  };
  tabs.forEach((tab, index) => {
    tab.addEventListener('click', () => selectTab(tab));
    tab.addEventListener('keydown', event => {
      let target = null;
      if (event.key === 'ArrowRight') target = tabs[(index + 1) % tabs.length];
      else if (event.key === 'ArrowLeft') target = tabs[(index - 1 + tabs.length) % tabs.length];
      else if (event.key === 'Home') target = tabs[0];
      else if (event.key === 'End') target = tabs[tabs.length - 1];
      if (!target) return;
      event.preventDefault();
      selectTab(target);
      target.focus();
    });
  });
});

// Quick link handoff when visitors open the Mac app page on a phone.
let copyLiveRegion = null;
const announceCopyStatus = message => {
  if (typeof document.createElement !== 'function' || !document.body) return;
  if (!copyLiveRegion) {
    copyLiveRegion = document.querySelector('[data-copy-live]');
    if (!copyLiveRegion) {
      copyLiveRegion = document.createElement('p');
      copyLiveRegion.className = 'visually-hidden';
      copyLiveRegion.setAttribute('data-copy-live', '');
      copyLiveRegion.setAttribute('role', 'status');
      copyLiveRegion.setAttribute('aria-live', 'polite');
      document.body.appendChild(copyLiveRegion);
    }
  }
  copyLiveRegion.textContent = message;
};

document.querySelectorAll('[data-copy-link]').forEach(button => {
  const labelNode = button.querySelector?.('[data-copy-label]') ?? button;
  const defaultLabel = button.dataset?.defaultLabel ?? button.getAttribute?.('data-default-label') ?? labelNode.textContent?.trim() ?? 'Скопировать ссылку для Mac';
  const copiedLabel = button.dataset?.copiedLabel ?? button.getAttribute?.('data-copied-label') ?? 'Ссылка скопирована';
  let resetTimer = 0;

  button.addEventListener('click', async () => {
    const url = button.dataset?.copyLink ?? button.getAttribute?.('data-copy-link') ?? window.location.href ?? window.location.origin;
    const copied = await copyText(url);
    window.clearTimeout?.(resetTimer);
    if (copied) {
      window.pisaTrack?.('copy_site_link', button.dataset?.analyticsLocation ?? button.getAttribute?.('data-analytics-location'));
      labelNode.textContent = copiedLabel;
      announceCopyStatus(copiedLabel);
      resetTimer = window.setTimeout(() => { labelNode.textContent = defaultLabel; }, 2200);
    } else {
      const en = isEnglishPage();
      labelNode.textContent = en ? 'Copy address from browser' : 'Скопируйте адрес в браузере';
      announceCopyStatus(en ? 'Could not copy. Copy the address from your browser bar.' : 'Не удалось скопировать. Скопируйте адрес из строки браузера.');
      resetTimer = window.setTimeout(() => { labelNode.textContent = defaultLabel; }, 2200);
    }
  });
});

// Screenshots open in place over a lightened page. Without <dialog> support the
// links still lead to the image files.
const lightbox = document.querySelector('.lightbox');
if (lightbox && typeof lightbox.showModal === 'function') {
  const stage = lightbox.querySelector('.lightbox-stage');
  const image = lightbox.querySelector('img');
  const hint = lightbox.querySelector('.lightbox-hint');
  const closeButton = lightbox.querySelector('.lightbox-close');
  let opener = null;

  const isTouchZoomDevice = () =>
    document.documentElement.classList.contains('is-mobile') ||
    Boolean(window.matchMedia?.('(max-width: 860px), (pointer: coarse)')?.matches);

  const syncZoomState = zoomed => {
    lightbox.classList.toggle('is-zoomed', zoomed);
    if (hint) {
      const en = isEnglishPage();
      hint.textContent = en
        ? (zoomed ? 'Tap to zoom out' : 'Tap screenshot to zoom')
        : (zoomed ? 'Нажмите, чтобы уменьшить' : 'Нажмите на снимок, чтобы приблизить');
    }
    if (stage) {
      if (zoomed) {
        window.requestAnimationFrame?.(() => {
          stage.scrollLeft = 0;
          stage.scrollTop = 0;
        });
      } else {
        stage.scrollLeft = 0;
        stage.scrollTop = 0;
      }
    }
  };

  document.querySelectorAll('a[data-lightbox]').forEach(link => {
    link.addEventListener('click', event => {
      if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      event.preventDefault();
      opener = link;
      image.src = link.href;
      image.alt = link.querySelector('img')?.alt ?? link.getAttribute('aria-label') ?? '';
      syncZoomState(false);
      document.documentElement.classList.add('lightbox-open');
      lightbox.showModal();
    });
  });

  image?.addEventListener('click', event => {
    if (!isTouchZoomDevice()) return;
    event.stopPropagation();
    syncZoomState(!lightbox.classList.contains('is-zoomed'));
  });

  closeButton?.addEventListener('click', event => {
    event.stopPropagation();
    lightbox.close();
  });

  // Backdrop click closes it; Escape is handled natively by <dialog>.
  lightbox.addEventListener('click', event => {
    if (event.target === lightbox || event.target === stage) {
      lightbox.close();
    } else if (!isTouchZoomDevice()) {
      lightbox.close();
    }
  });

  lightbox.addEventListener('close', () => {
    document.documentElement.classList.remove('lightbox-open');
    syncZoomState(false);
    opener?.focus({ preventScroll: true });
  });
}

// Hero demo screencast player with chapter progress and reduced-motion support.
const heroVideo = document.getElementById?.('hero-demo-video');
if (heroVideo) {
  const demoPanel = document.getElementById?.('panel-demo');
  const heroTablist = document.querySelector('.shot-tabs');
  const toggleButton = document.querySelector('.video-toggle');
  const chapters = [...document.querySelectorAll('.video-chapter')];
  const reducedMotion = window.matchMedia?.('(prefers-reduced-motion: reduce)')?.matches ?? false;
  let userPaused = reducedMotion;
  let rafId = 0;

  const syncToggle = () => {
    if (!toggleButton) return;
    const paused = Boolean(heroVideo.paused);
    toggleButton.classList?.toggle('is-paused', paused);
    toggleButton.setAttribute('aria-label', paused ? 'Воспроизвести' : 'Пауза');
  };

  const updateChapters = time => {
    if (!chapters.length) return;
    const t = Number.isFinite(time) ? time : 0;
    let activeIndex = chapters.findIndex((chapter, index) => {
      const start = Number(chapter.dataset?.start ?? chapter.getAttribute('data-start') ?? 0);
      const end = Number(chapter.dataset?.end ?? chapter.getAttribute('data-end') ?? 0);
      return index === chapters.length - 1 ? t >= start : t >= start && t < end;
    });
    if (activeIndex < 0) activeIndex = 0;

    chapters.forEach((chapter, index) => {
      const start = Number(chapter.dataset?.start ?? chapter.getAttribute('data-start') ?? 0);
      const end = Number(chapter.dataset?.end ?? chapter.getAttribute('data-end') ?? 0);
      const active = index === activeIndex;
      const done = index < activeIndex;
      chapter.classList?.toggle('is-active', active);
      chapter.classList?.toggle('is-done', done);
      if (active) chapter.setAttribute('aria-current', 'true');
      else chapter.removeAttribute('aria-current');

      let progress = 0;
      if (done) progress = 100;
      else if (active) {
        const span = Math.max(0.01, end - start);
        progress = Math.max(0, Math.min(100, ((t - start) / span) * 100));
      }
      chapter.style?.setProperty('--progress', `${progress.toFixed(2)}%`);
    });
  };

  const stopRaf = () => {
    if (!rafId) return;
    window.cancelAnimationFrame?.(rafId);
    rafId = 0;
  };

  const startRaf = () => {
    if (rafId || typeof window.requestAnimationFrame !== 'function') return;
    const tick = () => {
      rafId = 0;
      updateChapters(heroVideo.currentTime);
      if (!heroVideo.paused && !heroVideo.ended && !demoPanel?.hidden) {
        rafId = window.requestAnimationFrame(tick);
      }
    };
    rafId = window.requestAnimationFrame(tick);
  };

  const playVideo = () => {
    const result = heroVideo.play?.();
    if (result && typeof result.catch === 'function') result.catch(() => syncToggle());
  };

  const togglePlayPause = () => {
    if (heroVideo.paused) {
      userPaused = false;
      playVideo();
      window.pisaTrack?.('demo_video_interaction', 'play');
    } else {
      userPaused = true;
      heroVideo.pause?.();
      window.pisaTrack?.('demo_video_interaction', 'pause');
    }
    syncToggle();
  };

  if (reducedMotion) {
    heroVideo.autoplay = false;
    heroVideo.removeAttribute?.('autoplay');
    heroVideo.pause?.();
  }
  syncToggle();
  updateChapters(heroVideo.currentTime || 0);

  toggleButton?.addEventListener('click', togglePlayPause);
  heroVideo.addEventListener('click', togglePlayPause);

  chapters.forEach(chapter => {
    chapter.addEventListener('click', () => {
      const start = Number(chapter.dataset?.start ?? chapter.getAttribute('data-start') ?? 0);
      const chapterKey = chapter.dataset?.analyticsChapter ?? chapter.getAttribute?.('data-analytics-chapter');
      heroVideo.currentTime = start;
      userPaused = false;
      updateChapters(start);
      playVideo();
      syncToggle();
      if (chapterKey) window.pisaTrack?.('demo_video_interaction', `chapter_${chapterKey}`);
    });
  });

  heroVideo.addEventListener('play', () => {
    syncToggle();
    startRaf();
  });
  heroVideo.addEventListener('pause', () => {
    stopRaf();
    syncToggle();
  });
  heroVideo.addEventListener('timeupdate', () => updateChapters(heroVideo.currentTime));
  heroVideo.addEventListener('seeked', () => updateChapters(heroVideo.currentTime));
  heroVideo.addEventListener('loadedmetadata', () => updateChapters(heroVideo.currentTime));

  heroTablist?.addEventListener('pisa:tabchange', () => {
    if (demoPanel?.hidden) {
      stopRaf();
      heroVideo.pause?.();
      syncToggle();
    } else if (!userPaused && !reducedMotion) {
      playVideo();
      syncToggle();
    }
  });
}

// Category filter on the /cases/ hub.
const hubFilters = document.querySelector('.hub-filters');
if (hubFilters) {
  const buttons = [...hubFilters.querySelectorAll('.hub-filter')];
  const groups = [...document.querySelectorAll('.hub-group')];
  const status = document.querySelector('[data-hub-filter-status]');
  const getFilter = button => button.dataset?.filter ?? button.getAttribute('data-filter');
  const getGroupId = group => group.dataset?.categoryId ?? group.getAttribute('data-category-id');
  const validFilters = new Set(buttons.map(getFilter).filter(Boolean));

  const applyFilter = (filter, { updateHash = true } = {}) => {
    const next = validFilters.has(filter) ? filter : 'all';
    let activeLabel = '';
    buttons.forEach(button => {
      const active = getFilter(button) === next;
      button.setAttribute('aria-pressed', String(active));
      if (active) activeLabel = button.textContent.replace(/\s*\d+\s*$/, '').trim();
    });
    groups.forEach(group => {
      group.hidden = next !== 'all' && getGroupId(group) !== next;
    });
    if (status) {
      status.textContent = next === 'all'
        ? (isEnglishPage() ? 'Showing all use cases' : 'Показаны все сценарии')
        : (isEnglishPage() ? `Showing category: ${activeLabel}` : `Показана категория: ${activeLabel}`);
    }
    if (updateHash && window.history?.replaceState) {
      const targetUrl = next === 'all'
        ? `${window.location.pathname}${window.location.search}`
        : `${window.location.pathname}${window.location.search}#cat-${next}`;
      window.history.replaceState(null, '', targetUrl);
    }
  };

  buttons.forEach(button => {
    button.addEventListener('click', () => {
      const next = getFilter(button);
      const changed = button.getAttribute('aria-pressed') !== 'true';
      applyFilter(next);
      if (changed) window.pisaTrack?.('cases_filter_select', validFilters.has(next) ? next : 'all');
    });
  });

  const hashMatch = window.location.hash?.match(/^#cat-([a-z0-9-]+)$/i);
  if (hashMatch && validFilters.has(hashMatch[1])) {
    applyFilter(hashMatch[1], { updateHash: false });
  }
}

// Mobile-only accordions in #features and .faq-grid (<= 640px).
const isMobileAccordion = () => Boolean(window.matchMedia?.('(max-width: 640px)')?.matches);
const wireMobileAccordion = (toggles, itemSelector) => {
  if (!toggles.length) return;
  const setOpen = (toggle, open) => {
    toggle.setAttribute('aria-expanded', String(open));
    (toggle.closest?.(itemSelector) || toggle.closest?.('article'))?.classList?.toggle('is-open', open);
  };
  toggles.forEach(toggle => {
    toggle.addEventListener('click', () => {
      if (!isMobileAccordion()) return;
      const shouldOpen = toggle.getAttribute('aria-expanded') !== 'true';
      toggles.forEach(other => {
        setOpen(other, other === toggle ? shouldOpen : false);
      });
    });
  });
};
wireMobileAccordion([...document.querySelectorAll('.feature-toggle')], 'article');
wireMobileAccordion([...document.querySelectorAll('.faq-grid .faq-toggle')], '.faq-item');

// Track opening the alternative Homebrew installation spoiler.
const homebrewSpoiler = document.querySelector?.('details.install-alt');
homebrewSpoiler?.addEventListener?.('toggle', () => {
  if (homebrewSpoiler.open) window.pisaTrack?.('homebrew_spoiler_open');
});
