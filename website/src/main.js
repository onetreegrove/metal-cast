import { MOCK_APPS, PIPELINE_STAGES, SHORTCUT_GROUPS, STAGE_MODE_LABELS } from './data/content.js';

/**
 * Displays a non-blocking accessible status toast.
 */
let toastTimer = 0;
function showToast(message) {
  const toast = document.getElementById('live-toast');
  if (!toast) return;
  toast.textContent = message;
  toast.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = window.setTimeout(() => {
    toast.hidden = true;
  }, 2600);
}

/**
 * 1. Initialize Hero Interactive 3D WebGL Stage + Toolbar Controls
 */
async function setupStage() {
  const container = document.getElementById('metalcast-3d-stage');
  const modeReadout = document.getElementById('stage-mode-readout');
  const modeButtons = document.querySelectorAll('[data-stage-mode]');
  const pulseBtn = document.getElementById('stage-pulse-btn');
  const resetBtn = document.getElementById('stage-reset-btn');
  const motionBtn = document.getElementById('stage-motion-btn');

  if (!container) return;

  let stage = null;
  const poster = container.querySelector('.stage-poster');
  try {
    const { initMetalCastStage } = await import('./scene/metalCastStage.js');
    stage = initMetalCastStage(container, {
      onInteraction() {
        if (modeReadout) {
          const prev = modeReadout.textContent;
          modeReadout.textContent = '模拟触控已发送';
          window.setTimeout(() => {
            if (modeReadout.textContent === '模拟触控已发送') {
              modeReadout.textContent = prev;
            }
          }, 900);
        }
      },
    });
    document.querySelector('.stage-dock-wrap').hidden = false;
  } catch {
    container.replaceChildren(poster);
    return;
  }

  function syncMotionButtonLabel() {
    if (!motionBtn || !stage) return;
    motionBtn.textContent = stage.isPaused() ? '恢复动效' : '暂停动效';
  }
  syncMotionButtonLabel();

  modeButtons.forEach((btn) => {
    btn.addEventListener('click', () => {
      const mode = btn.getAttribute('data-stage-mode');
      if (!mode) return;
      modeButtons.forEach((other) => {
        const active = other === btn;
        other.classList.toggle('is-active', active);
        other.setAttribute('aria-pressed', active ? 'true' : 'false');
      });
      stage.setMode(mode);
      if (modeReadout) {
        modeReadout.textContent = STAGE_MODE_LABELS[mode] || 'METALCAST 3D';
      }
    });
  });

  if (pulseBtn) {
    pulseBtn.addEventListener('click', () => {
      stage.triggerPulse(0.5, 0.48);
    });
  }

  if (resetBtn) {
    resetBtn.addEventListener('click', () => {
      stage.resetCamera();
    });
  }

  if (motionBtn) {
    motionBtn.addEventListener('click', () => {
      stage.setPaused(!stage.isPaused());
      syncMotionButtonLabel();
    });
  }
}

/**
 * 2. Initialize 3D Isometric Six-Stage Pipeline Dissector
 */
function setupPipelineDissector() {
  const stack = document.getElementById('iso-stack');
  const badgeEl = document.getElementById('detail-badge');
  const titleEl = document.getElementById('detail-title');
  const descEl = document.getElementById('detail-desc');
  const specsEl = document.getElementById('detail-specs');

  if (!stack || !specsEl) return;

  const layers = Array.from(stack.querySelectorAll('[data-stage-index]'));

  function selectStage(index) {
    const data = PIPELINE_STAGES[index];
    if (!data) return;

    layers.forEach((btn, idx) => {
      const selected = idx === index;
      btn.classList.toggle('is-selected', selected);
      btn.setAttribute('aria-selected', selected ? 'true' : 'false');
    });

    if (badgeEl) badgeEl.textContent = data.badge;
    if (titleEl) titleEl.textContent = data.title;
    if (descEl) descEl.textContent = data.desc;

    const fragment = document.createDocumentFragment();
    data.specs.forEach(([k, v]) => {
      const row = document.createElement('div');
      row.className = 'spec-row';

      const dt = document.createElement('dt');
      dt.textContent = k;

      const dd = document.createElement('dd');
      dd.className = 'mono';
      dd.textContent = v;

      row.appendChild(dt);
      row.appendChild(dd);
      fragment.appendChild(row);
    });
    specsEl.replaceChildren(fragment);
  }

  layers.forEach((btn, idx) => {
    btn.addEventListener('click', () => selectStage(idx));
    btn.addEventListener('pointerenter', () => selectStage(idx));
    btn.addEventListener('keydown', (e) => {
      if (e.key === 'ArrowDown' || e.key === 'ArrowRight') {
        e.preventDefault();
        const next = (idx + 1) % layers.length;
        selectStage(next);
        layers[next].focus();
      } else if (e.key === 'ArrowUp' || e.key === 'ArrowLeft') {
        e.preventDefault();
        const prev = (idx - 1 + layers.length) % layers.length;
        selectStage(prev);
        layers[prev].focus();
      }
    });
  });

  selectStage(0);
}

/**
 * 3. Multi-Device Group Sync Lab Simulator
 */
function setupSyncLab() {
  const masterPad = document.getElementById('sync-master-pad');
  const touchToggle = document.getElementById('sync-touch-toggle');
  const logEl = document.getElementById('sync-log');
  const followers = Array.from(document.querySelectorAll('[data-follower]'));
  const cmdButtons = Array.from(document.querySelectorAll('[data-sync-cmd]'));

  if (!masterPad || !logEl) return;

  let pulseResetTimer = 0;

  function fireSyncEvent(label, isTouchEvent) {
    const syncTouch = touchToggle ? touchToggle.checked : true;
    const shouldBroadcast = !isTouchEvent || syncTouch;

    masterPad.classList.add('is-pulsing');
    followers.forEach((card, i) => {
      const status = card.querySelector('[data-follower-status]');
      if (shouldBroadcast) {
        card.classList.add('is-pulsing');
        if (status) {
          status.textContent = `已同步：${label}`;
        }
      } else if (status) {
        status.textContent = '已忽略触控（仅同步硬件按键）';
      }
    });

    logEl.textContent = shouldBroadcast
      ? `[群控广播] 主控发送「${label}」 → 已按比例同步至 2 台跟随设备`
      : `[安全保护] 触控同步已关闭，仅主控执行「${label}」，跟随设备未受影响`;

    clearTimeout(pulseResetTimer);
    pulseResetTimer = window.setTimeout(() => {
      masterPad.classList.remove('is-pulsing');
      followers.forEach((card) => card.classList.remove('is-pulsing'));
    }, 520);
  }

  masterPad.addEventListener('click', () => {
    fireSyncEvent('相对坐标点击 (0.52, 0.48)', true);
  });

  cmdButtons.forEach((btn) => {
    btn.addEventListener('click', () => {
      const cmd = btn.getAttribute('data-sync-cmd') || '硬件指令';
      fireSyncEvent(cmd, false);
    });
  });
}

/**
 * 4. Quick Launch (⌘K) Live Search Simulator
 */
function setupQuickLaunchSearch() {
  const input = document.getElementById('app-search-input');
  const list = document.getElementById('spotlight-results');
  if (!input || !list) return;

  function renderApps(query) {
    const q = query.trim().toLowerCase();
    const matches = MOCK_APPS.filter(
      (app) =>
        !q ||
        app.name.toLowerCase().includes(q) ||
        app.pkg.toLowerCase().includes(q) ||
        app.tag.toLowerCase().includes(q)
    );

    const frag = document.createDocumentFragment();
    if (matches.length === 0) {
      const empty = document.createElement('li');
      empty.className = 'spotlight-item';
      empty.textContent = '无匹配应用，请尝试搜索「微信」「分身」或「飞书」';
      frag.appendChild(empty);
    } else {
      matches.forEach((app) => {
        const li = document.createElement('li');
        li.className = 'spotlight-item';

        const glyph = document.createElement('span');
        glyph.className = 'spotlight-glyph';
        glyph.setAttribute('aria-hidden', 'true');
        glyph.textContent = app.glyph;

        const meta = document.createElement('span');
        meta.className = 'spotlight-meta';

        const strong = document.createElement('strong');
        strong.textContent = app.name;

        const small = document.createElement('small');
        small.textContent = app.tag;

        meta.appendChild(strong);
        meta.appendChild(small);
        li.appendChild(glyph);
        li.appendChild(meta);
        frag.appendChild(li);
      });
    }

    list.replaceChildren(frag);
  }

  input.addEventListener('input', () => renderApps(input.value));
  renderApps('');
}

/**
 * 5. Interactive macOS Shortcut Command Deck
 */
function setupShortcutDeck() {
  const grid = document.getElementById('shortcut-grid');
  const preview = document.getElementById('shortcut-preview');
  const tabs = Array.from(document.querySelectorAll('[data-shortcut-group]'));
  if (!grid) return;

  function renderGroup(groupKey) {
    const items = (SHORTCUT_GROUPS[groupKey] || []).slice(0, 8);
    const frag = document.createDocumentFragment();

    items.forEach((item, idx) => {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = idx === 0 ? 'shortcut-btn is-active' : 'shortcut-btn';

      const kbd = document.createElement('span');
      kbd.className = 'shortcut-keys mono';
      kbd.textContent = item.keys;

      const label = document.createElement('span');
      label.className = 'shortcut-label';
      label.textContent = item.label;

      btn.appendChild(kbd);
      btn.appendChild(label);

      btn.addEventListener('click', () => {
        grid.querySelectorAll('.shortcut-btn').forEach((el) => el.classList.remove('is-active'));
        btn.classList.add('is-active');
        if (preview) {
          preview.textContent = `${item.keys} · ${item.detail}`;
        }
      });

      frag.appendChild(btn);
    });

    grid.replaceChildren(frag);
    if (preview && items[0]) {
      preview.textContent = `${items[0].keys} · ${items[0].detail}`;
    }
  }

  tabs.forEach((tab) => {
    tab.addEventListener('click', () => {
      const key = tab.getAttribute('data-shortcut-group');
      if (!key) return;
      tabs.forEach((t) => {
        const active = t === tab;
        t.classList.toggle('is-active', active);
        t.setAttribute('aria-selected', active ? 'true' : 'false');
      });
      renderGroup(key);
    });
  });

  renderGroup('window');
}

/**
 * 6. Specular Pointer Sheen on Bento Cards
 */
function setupSpecularCards() {
  if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
  const cards = document.querySelectorAll('.tilt-card');
  cards.forEach((card) => {
    card.addEventListener('pointermove', (e) => {
      const rect = card.getBoundingClientRect();
      const x = ((e.clientX - rect.left) / rect.width) * 100;
      const y = ((e.clientY - rect.top) / rect.height) * 100;
      card.style.setProperty('--mx', `${x.toFixed(1)}%`);
      card.style.setProperty('--my', `${y.toFixed(1)}%`);
    });
  });
}

/**
 * 7. Native <dialog> Progressive Enhancement Fallbacks (Invoker Commands + closedby)
 */
function setupDialogFallbacks() {
  const dialog = document.getElementById('install-guide-dialog');
  if (!dialog) return;

  // Reset returnValue on close to prevent stale values across opens
  dialog.addEventListener('close', () => {
    dialog.returnValue = '';
  });

  // Fallback for browsers without native Invoker Commands (`command="show-modal"`)
  if (!('commandForElement' in HTMLButtonElement.prototype)) {
    document
      .querySelectorAll('button[command="show-modal"][commandfor="install-guide-dialog"]')
      .forEach((btn) => {
        btn.addEventListener('click', () => {
          if (!dialog.open) dialog.showModal();
        });
      });
  }

  // Fallback for browsers without `closedby="any"` (e.g., Safari)
  if (!('closedBy' in HTMLDialogElement.prototype)) {
    const outside = (e) => {
      const r = dialog.getBoundingClientRect();
      return e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom;
    };
    let pressedOutside = false;
    dialog.addEventListener('pointerdown', (e) => {
      pressedOutside = outside(e);
    });
    dialog.addEventListener('pointerup', (e) => {
      if (pressedOutside && outside(e)) dialog.close();
    });
  }
}

/**
 * 8. Scroll-Driven Reveal Fallback for Browsers without view() / animation-range
 */
function setupScrollRevealFallback() {
  const supportsSDA = CSS.supports('(animation-timeline: view()) and (animation-range: entry)');
  const wantsMotion = window.matchMedia('(prefers-reduced-motion: no-preference)').matches;
  if (supportsSDA || !wantsMotion) return;

  const blocks = document.querySelectorAll('.reveal-block');
  const observer = new IntersectionObserver(
    (entries) => {
      entries.forEach((entry) => {
        if (entry.isIntersecting) {
          entry.target.classList.add('is-visible');
          observer.unobserve(entry.target);
        }
      });
    },
    { threshold: 0.1 }
  );

  blocks.forEach((el) => {
    el.classList.add('js-reveal-pending');
    observer.observe(el);
  });
}

/**
 * 9. Copy SHA-256 verification command
 */
function setupCopyChecksum() {
  const btn = document.getElementById('copy-shasum-btn');
  if (!btn) return;
  const cmd = document.querySelector('.checksum-bar code').textContent;

  btn.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(cmd);
      showToast('已复制 SHA-256 校验命令');
    } catch {
      showToast('请手动选中上方命令复制');
    }
  });
}

setupStage();
setupPipelineDissector();
setupSyncLab();
setupQuickLaunchSearch();
setupShortcutDeck();
setupSpecularCards();
setupDialogFallbacks();
setupScrollRevealFallback();
setupCopyChecksum();

function setupDemo() {
  const video = document.getElementById('search-demo');
  const choices = document.querySelectorAll('.demo-options button');
  function select(choice) {
    choices.forEach(button => {
      const selected = button === choice;
      button.setAttribute('aria-pressed', String(selected));
      document.getElementById(button.getAttribute('aria-controls')).hidden = !selected;
    });
    if (video.hidden) video.pause();
    else video.play().catch(() => {}); // Native controls remain available.
  }
  choices.forEach(button => button.addEventListener('click', () => select(button)));
  document.querySelector('.hero-cta-row a[href="#demo"]').addEventListener('click', () => select(choices[0]));
  new IntersectionObserver(([entry]) => {
    if (!entry.isIntersecting) video.pause();
  }).observe(document.getElementById('demo'));
}
setupDemo();
