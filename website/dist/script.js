document.querySelectorAll('.code').forEach(block => {
  const copy = block.querySelector('.copy');
  const command = block.querySelector('code');
  const status = block.querySelector('.copy-status');
  if (!copy || !command) return;
  const isPrompt = block.classList.contains('prompt-code');
  let resetTimer = 0;
  copy.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(command.textContent);
      if (/^(xattr|brew) /.test(command.textContent)) window.pisaTrack?.('copy_install_command');
      copy.textContent = 'Скопировано';
      if (status) status.textContent = isPrompt ? 'Промпт скопирован' : 'Команда скопирована';
      window.clearTimeout(resetTimer);
      resetTimer = window.setTimeout(() => { copy.textContent = 'Копировать'; }, 2200);
    } catch {
      window.clearTimeout(resetTimer);
      copy.textContent = isPrompt ? 'Выделите текст' : 'Выделите команду';
      if (status) status.textContent = isPrompt ? 'Не удалось скопировать. Выделите текст вручную.' : 'Не удалось скопировать. Выделите команду вручную.';
    }
  });
});

// Accessible tablists (hero demo/theme switcher, MCP assistant scenarios, screenshot gallery).
document.querySelectorAll('[role="tablist"]').forEach(tablist => {
  const tabs = [...tablist.querySelectorAll('[role="tab"]')];
  if (!tabs.length) return;
  const selectTab = next => {
    tabs.forEach(tab => {
      const active = tab === next;
      tab.setAttribute('aria-selected', String(active));
      tab.tabIndex = active ? 0 : -1;
      const panel = document.getElementById(tab.getAttribute('aria-controls'));
      if (panel) panel.hidden = !active;
    });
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
const shareButton = document.querySelector('.mobile-share');
shareButton?.addEventListener('click', async () => {
  const url = shareButton.dataset.shareUrl || window.location.origin;
  const reset = label => {
    shareButton.textContent = label;
    window.setTimeout(() => { shareButton.textContent = 'Скопировать ссылку для Mac'; }, 2200);
  };
  try {
    await navigator.clipboard.writeText(url);
    reset('Ссылка скопирована');
  } catch {
    reset('Скопируйте адрес в браузере');
  }
});

// Screenshots open in place over a lightened page. Without <dialog> support the
// links still lead to the image files.
const lightbox = document.querySelector('.lightbox');
if (lightbox && typeof lightbox.showModal === 'function') {
  const image = lightbox.querySelector('img');
  let opener = null;
  document.querySelectorAll('a[data-lightbox]').forEach(link => {
    link.addEventListener('click', event => {
      if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      event.preventDefault();
      opener = link;
      image.src = link.href;
      image.alt = link.querySelector('img')?.alt ?? link.getAttribute('aria-label') ?? '';
      document.documentElement.classList.add('lightbox-open');
      lightbox.showModal();
    });
  });
  // Any click closes it: on the picture, around it or on the close button. Escape is handled by <dialog>.
  lightbox.addEventListener('click', () => lightbox.close());
  lightbox.addEventListener('close', () => {
    document.documentElement.classList.remove('lightbox-open');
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
    } else {
      userPaused = true;
      heroVideo.pause?.();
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
      heroVideo.currentTime = start;
      userPaused = false;
      updateChapters(start);
      playVideo();
      syncToggle();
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
        ? 'Показаны все сценарии'
        : `Показана категория: ${activeLabel}`;
    }
    if (updateHash && window.history?.replaceState) {
      const targetUrl = next === 'all'
        ? `${window.location.pathname}${window.location.search}`
        : `${window.location.pathname}${window.location.search}#cat-${next}`;
      window.history.replaceState(null, '', targetUrl);
    }
  };

  buttons.forEach(button => {
    button.addEventListener('click', () => applyFilter(getFilter(button)));
  });

  const hashMatch = window.location.hash?.match(/^#cat-([a-z0-9-]+)$/i);
  if (hashMatch && validFilters.has(hashMatch[1])) {
    applyFilter(hashMatch[1], { updateHash: false });
  }
}
