(function () {
  "use strict";

  const DEVICES = [
    {
      id: "wifi-1",
      name: "PFTM20",
      serial: "10.128.0.151:5555",
      tid: "tid:1",
      isWifi: true,
      badge: "Wi-Fi",
      transportBadge: "Wi-Fi 无线",
      nativeResolution: "2400×1080"
    },
    {
      id: "usb-1",
      name: "Pixel 8 Pro",
      serial: "39141FDJH0042K",
      tid: "tid:3",
      isWifi: false,
      badge: "USB",
      transportBadge: "USB 有线",
      nativeResolution: "2992×1344"
    }
  ];

  const KEYMAPS = [
    {
      id: "gameforpeace.json",
      fileName: "gameforpeace.json",
      title: "和平精英",
      sub: "PUBG Mobile",
      source: "builtin",
      category: "FPS 射击",
      defaultPinned: true,
      keysCount: 28,
      switchKey: "~",
      summary: "WASD 摇杆 · ~ 锁视角 · Q/E 探头 · Alt 小眼睛"
    },
    {
      id: "frag.json",
      fileName: "frag.json",
      title: "FRAG Pro Shooter",
      sub: "射击",
      source: "builtin",
      category: "FPS 射击",
      defaultPinned: false,
      keysCount: 14,
      switchKey: "~",
      summary: "WASD 走位 · 左键开火 · 右键开镜"
    },
    {
      id: "identityv.json",
      fileName: "identityv.json",
      title: "第五人格",
      sub: "Identity V",
      source: "builtin",
      category: "竞技动作",
      defaultPinned: false,
      keysCount: 19,
      switchKey: "~",
      summary: "WASD 移动 · 视角协同 · 技能交互热键"
    },
    {
      id: "tiktok.json",
      fileName: "tiktok.json",
      title: "抖音",
      sub: "TikTok 短视频",
      source: "builtin",
      category: "影音刷屏",
      defaultPinned: true,
      keysCount: 6,
      switchKey: "~",
      summary: "↑/↓ 切视频 · Space 暂停 · ←/→ 滑动"
    },
    {
      id: "test.json",
      fileName: "test.json",
      title: "按键调试预设",
      sub: "测试多点/拖拽",
      source: "builtin",
      category: "调试工具",
      defaultPinned: false,
      keysCount: 5,
      switchKey: "~",
      summary: "多点触控与拖拽连点验证"
    },
    {
      id: "deltaforce.json",
      fileName: "deltaforce.json",
      title: "三角洲行动",
      sub: "Delta Force",
      source: "custom",
      category: "FPS 射击",
      defaultPinned: true,
      keysCount: 31,
      switchKey: "~",
      summary: "WASD · ~ 锁视角 · 战术装备快捷键"
    },
    {
      id: "codm.json",
      fileName: "codm.json",
      title: "使命召唤手游",
      sub: "CODM",
      source: "custom",
      category: "FPS 射击",
      defaultPinned: false,
      keysCount: 24,
      switchKey: "~",
      summary: "FPS 键鼠开镜压枪 · 滑铲与连杀技"
    },
    {
      id: "genshin.json",
      fileName: "genshin.json",
      title: "原神",
      sub: "Genshin Impact",
      source: "custom",
      category: "开放世界",
      defaultPinned: false,
      keysCount: 22,
      switchKey: "~",
      summary: "1–4 切人 · E/Q 元素战技与爆发"
    },
    {
      id: "zzz.json",
      fileName: "zzz.json",
      title: "绝区零",
      sub: "Zenless Zone Zero",
      source: "custom",
      category: "竞技动作",
      defaultPinned: false,
      keysCount: 18,
      switchKey: "~",
      summary: "Space 弹反切人 · 左键连招 · 右键闪避"
    },
    {
      id: "wutheringwaves.json",
      fileName: "wutheringwaves.json",
      title: "鸣潮",
      sub: "Wuthering Waves",
      source: "custom",
      category: "开放世界",
      defaultPinned: false,
      keysCount: 20,
      switchKey: "~",
      summary: "声骸技能 Q · 闪避与钩索映射"
    },
    {
      id: "hok.json",
      fileName: "hok.json",
      title: "王者荣耀",
      sub: "MOBA",
      source: "custom",
      category: "MOBA",
      defaultPinned: false,
      keysCount: 16,
      switchKey: null,
      summary: "WASD 走位 · Q/E/R 技能轮盘方向施法"
    },
    {
      id: "starrail.json",
      fileName: "starrail.json",
      title: "崩坏：星穹铁道",
      sub: "Honkai: Star Rail",
      source: "custom",
      category: "开放世界",
      defaultPinned: false,
      keysCount: 12,
      switchKey: null,
      summary: "Q/E 战技普攻 · 1–4 终结技插队"
    },
    {
      id: "xiaohongshu.json",
      fileName: "xiaohongshu.json",
      title: "小红书",
      sub: "图文/视频浏览",
      source: "custom",
      category: "影音刷屏",
      defaultPinned: false,
      keysCount: 5,
      switchKey: null,
      summary: "方向键翻页 · 空格点赞 · Esc 返回"
    },
    {
      id: "bilibili_pad.json",
      fileName: "bilibili_pad.json",
      title: "B站横屏播放",
      sub: "Bilibili",
      source: "custom",
      category: "影音刷屏",
      defaultPinned: false,
      keysCount: 7,
      switchKey: null,
      summary: "空格暂停 · 左右快进 · 双击点赞"
    }
  ];

  const SHORTCUT_GROUPS = [
    {
      title: "导航与系统按键",
      items: [
        { label: "返回（Back）", keys: ["Cmd", "B"] },
        { label: "主屏幕（Home）", keys: ["Cmd", "H"] },
        { label: "多任务后台（Recents）", keys: ["Cmd", "S"] },
        { label: "熄灭 / 点亮手机屏幕", keys: ["Cmd", "Shift", "P"] }
      ]
    },
    {
      title: "画面、截图与面板",
      items: [
        { label: "原画级截图", keys: ["Cmd", "Shift", "S"] },
        { label: "旋转手机屏幕", keys: ["Cmd", "R"] },
        { label: "展开手机通知栏", keys: ["Cmd", "N"] },
        { label: "展开快捷设置", keys: ["Cmd", "Shift", "N"] },
        { label: "收起下拉面板", keys: ["Cmd", "Shift", "C"] }
      ]
    },
    {
      title: "工具栏与键鼠映射",
      items: [
        { label: "收起 / 唤出侧边工具栏", keys: ["Cmd", "T"] },
        { label: "键鼠视角锁定 / 释放", keys: ["~"] }
      ]
    }
  ];

  const SVG_NS = "http://www.w3.org/2000/svg";
  const supportsNativePopover = typeof HTMLElement !== "undefined" && Object.hasOwn(HTMLElement.prototype, "popover");

  function svgEl(tag, attrs) {
    const node = document.createElementNS(SVG_NS, tag);
    if (attrs) {
      for (const [k, v] of Object.entries(attrs)) {
        node.setAttribute(k, String(v));
      }
    }
    return node;
  }

  function svgIcon(name, size) {
    const s = size || 13;
    const svg = svgEl("svg", {
      width: s,
      height: s,
      viewBox: "0 0 16 16",
      fill: "none",
      stroke: "currentColor",
      "stroke-width": "1.5",
      "stroke-linecap": "round",
      "stroke-linejoin": "round",
      "aria-hidden": "true"
    });

    switch (name) {
      case "wifi":
        svg.append(
          svgEl("path", { d: "M2 6.2a9 9 0 0 1 12 0" }),
          svgEl("path", { d: "M4.6 9a5.4 5.4 0 0 1 6.8 0" }),
          svgEl("path", { d: "M7 11.7a1.8 1.8 0 0 1 2 0" }),
          svgEl("circle", { cx: "8", cy: "13.6", r: ".8", fill: "currentColor", stroke: "none" })
        );
        break;
      case "usb":
        svg.append(
          svgEl("rect", { x: "4.5", y: "1.8", width: "7", height: "12.4", rx: "1.6" }),
          svgEl("line", { x1: "7.2", y1: "11.8", x2: "8.8", y2: "11.8" })
        );
        break;
      case "plus":
        svg.append(
          svgEl("line", { x1: "8", y1: "3", x2: "8", y2: "13" }),
          svgEl("line", { x1: "3", y1: "8", x2: "13", y2: "8" })
        );
        break;
      case "refresh":
        svg.append(
          svgEl("path", { d: "M13.5 8a5.5 5.5 0 1 1-1.6-3.9" }),
          svgEl("polyline", { points: "13.5 2.5 13.5 5.5 10.5 5.5" })
        );
        break;
      case "folder":
        svg.append(
          svgEl("path", { d: "M1.8 4.2a1.2 1.2 0 0 1 1.2-1.2h3l1.4 1.5H13a1.2 1.2 0 0 1 1.2 1.2v6.1A1.2 1.2 0 0 1 13 13H3a1.2 1.2 0 0 1-1.2-1.2z" })
        );
        break;
      case "play":
        svg.setAttribute("fill", "currentColor");
        svg.setAttribute("stroke", "none");
        svg.append(
          svgEl("path", { d: "M4.2 2.8a.8.8 0 0 1 1.2-.68l8.2 5.2a.8.8 0 0 1 0 1.36l-8.2 5.2a.8.8 0 0 1-1.2-.68z" })
        );
        break;
      case "stop":
        svg.setAttribute("fill", "currentColor");
        svg.setAttribute("stroke", "none");
        svg.append(svgEl("rect", { x: "3", y: "3", width: "10", height: "10", rx: "2" }));
        break;
      case "sliders":
        svg.append(
          svgEl("line", { x1: "2.5", y1: "4.5", x2: "13.5", y2: "4.5" }),
          svgEl("circle", { cx: "6", cy: "4.5", r: "1.5", fill: "var(--bg-window)" }),
          svgEl("line", { x1: "2.5", y1: "8", x2: "13.5", y2: "8" }),
          svgEl("circle", { cx: "10.5", cy: "8", r: "1.5", fill: "var(--bg-window)" }),
          svgEl("line", { x1: "2.5", y1: "11.5", x2: "13.5", y2: "11.5" }),
          svgEl("circle", { cx: "5.5", cy: "11.5", r: "1.5", fill: "var(--bg-window)" })
        );
        break;
      case "help":
        svg.append(
          svgEl("circle", { cx: "8", cy: "8", r: "6.2" }),
          svgEl("path", { d: "M6.4 6.2a1.7 1.7 0 0 1 3.3.5c0 1.1-1.7 1.4-1.7 2.4" }),
          svgEl("circle", { cx: "8", cy: "11.7", r: ".7", fill: "currentColor", stroke: "none" })
        );
        break;
      case "close":
        svg.append(
          svgEl("line", { x1: "4", y1: "4", x2: "12", y2: "12" }),
          svgEl("line", { x1: "12", y1: "4", x2: "4", y2: "12" })
        );
        break;
      case "chevronDown":
        svg.append(svgEl("polyline", { points: "4 6 8 10 12 6" }));
        break;
      case "search":
        svg.append(
          svgEl("circle", { cx: "7.2", cy: "7.2", r: "4.5" }),
          svgEl("line", { x1: "10.6", y1: "10.6", x2: "13.8", y2: "13.8" })
        );
        break;
      case "starFilled":
        svg.setAttribute("fill", "currentColor");
        svg.append(
          svgEl("polygon", { points: "8 1.8 9.9 5.7 14.2 6.3 11.1 9.3 11.8 13.6 8 11.6 4.2 13.6 4.9 9.3 1.8 6.3 6.1 5.7" })
        );
        break;
      case "starOutline":
        svg.append(
          svgEl("polygon", { points: "8 1.8 9.9 5.7 14.2 6.3 11.1 9.3 11.8 13.6 8 11.6 4.2 13.6 4.9 9.3 1.8 6.3 6.1 5.7" })
        );
        break;
      case "check":
        svg.setAttribute("stroke-width", "2");
        svg.append(svgEl("polyline", { points: "3.5 8.5 6.5 11.5 12.5 4.5" }));
        break;
      case "sun":
        svg.append(
          svgEl("circle", { cx: "8", cy: "8", r: "2.8" }),
          svgEl("path", { d: "M8 1.5v1.5M8 13v1.5M1.5 8H3M13 8h1.5M3.4 3.4l1.1 1.1M11.5 11.5l1.1 1.1M12.6 3.4l-1.1 1.1M4.5 11.5l-1.1 1.1" })
        );
        break;
      case "moon":
        svg.append(svgEl("path", { d: "M13.2 9.8A5.5 5.5 0 0 1 6.2 2.8a5.6 5.6 0 1 0 7 7z" }));
        break;
      case "speaker":
        svg.append(
          svgEl("polygon", { points: "3 6.2 6 6.2 9.5 3.4 9.5 12.6 6 9.8 3 9.8" }),
          svgEl("path", { d: "M11.8 5.6a3.5 3.5 0 0 1 0 4.8" })
        );
        break;
      case "alert":
        svg.append(
          svgEl("circle", { cx: "8", cy: "8", r: "6.2" }),
          svgEl("line", { x1: "8", y1: "4.8", x2: "8", y2: "8.6" }),
          svgEl("circle", { cx: "8", cy: "11.3", r: ".7", fill: "currentColor", stroke: "none" })
        );
        break;
      default:
        break;
    }
    return svg;
  }

  function el(tag, props, children) {
    const node = document.createElement(tag);
    if (props) {
      for (const [key, val] of Object.entries(props)) {
        if (val === undefined || val === null || val === false) continue;
        if (key === "className") {
          node.className = val;
        } else if (key === "text") {
          node.textContent = String(val);
        } else if (key === "dataset") {
          for (const [dk, dv] of Object.entries(val)) {
            if (dv !== undefined && dv !== null) {
              node.dataset[dk] = String(dv);
            }
          }
        } else if (key === "style") {
          for (const [sk, sv] of Object.entries(val)) {
            node.style.setProperty(sk, String(sv));
          }
        } else if (key.startsWith("on") && typeof val === "function") {
          node.addEventListener(key.slice(2).toLowerCase(), val);
        } else if (val === true) {
          node.setAttribute(key, "");
        } else {
          node.setAttribute(key, String(val));
        }
      }
    }
    if (children !== undefined && children !== null) {
      const list = Array.isArray(children) ? children : [children];
      for (const child of list) {
        if (child === undefined || child === null || child === false) continue;
        if (typeof child === "string" || typeof child === "number") {
          node.appendChild(document.createTextNode(String(child)));
        } else {
          node.appendChild(child);
        }
      }
    }
    return node;
  }

  const initialPinned = {};
  for (const item of KEYMAPS) {
    if (item.defaultPinned) initialPinned[item.id] = true;
  }

  const state = {
    theme: "dark",
    presetMode: "many",
    selectedDeviceId: "wifi-1",
    isRunning: false,
    liveElapsedSec: 252,
    drawerOpen: false,
    shortcutsOpen: false,
    popoverOpenFallback: false,
    popoverFocusedIndex: -1,
    searchQuery: "",
    filterTab: "all",
    keyMapEnabled: true,
    selectedKeyMapId: "gameforpeace.json",
    pinned: initialPinned,
    toast: "",
    toastTimer: null,
    // Video & core preferences
    resolution: "0",
    fps: "0",
    bitrate: "16",
    codec: "h264",
    audioEnabled: true,
    audioVolume: 100,
    alwaysOnTop: false,
    screenOffOnStart: false,
    // Advanced preferences
    audioSource: "output",
    audioDuplicate: false,
    orientation: "auto",
    stayAwake: true,
    powerOffOnClose: false,
    showTouches: false,
    readOnlyMode: false,
    clipboardSync: true,
    invertScroll: false,
    rightClickAction: "back",
    screenshotCopyOnly: false,
    screenshotCustomDir: false
  };

  const root = document.getElementById("proto-root");
  let liveTimerInterval = null;

  // Persistent DOM refs to prevent trigger anchor detachment & input focus loss
  const refs = {
    popoverEl: null,
    popoverTriggerBtn: null,
    triggerNameEl: null,
    triggerBadgeEl: null,
    triggerCountEl: null,
    keyMapSwitchEl: null,
    keyMapRow2El: null,
    favoritesListEl: null,
    keybindHintEl: null,
    popoverFilterBar: null,
    popoverListEl: null,
    popoverSearchInput: null,
    popoverClearBtn: null
  };

  function getActivePresets() {
    if (state.presetMode === "builtin") {
      return KEYMAPS.filter((k) => k.source === "builtin");
    }
    return KEYMAPS;
  }

  function ensureValidSelectedPreset() {
    const available = getActivePresets();
    if (!available.some((k) => k.id === state.selectedKeyMapId)) {
      state.selectedKeyMapId = available[0] ? available[0].id : "gameforpeace.json";
    }
  }

  function selectedDevice() {
    return DEVICES.find((d) => d.id === state.selectedDeviceId) || DEVICES[0];
  }

  function selectedPreset() {
    ensureValidSelectedPreset();
    return getActivePresets().find((k) => k.id === state.selectedKeyMapId) || KEYMAPS[0];
  }

  function isPinned(id) {
    return Boolean(state.pinned[id]);
  }

  function getFilteredPresets() {
    const all = getActivePresets();
    const q = state.searchQuery.trim().toLowerCase();
    return all.filter((item) => {
      if (state.filterTab === "pinned" && !isPinned(item.id)) return false;
      if (state.filterTab === "builtin" && item.source !== "builtin") return false;
      if (state.filterTab === "custom" && item.source !== "custom") return false;
      if (!q) return true;
      const haystack = [item.title, item.sub, item.fileName, item.category, item.summary].join(" ").toLowerCase();
      return haystack.includes(q);
    });
  }

  function nonDefaultAdvancedCount() {
    let count = 0;
    if (state.audioSource !== "output") count++;
    if (state.audioDuplicate) count++;
    if (state.orientation !== "auto") count++;
    if (!state.stayAwake) count++;
    if (state.powerOffOnClose) count++;
    if (state.showTouches) count++;
    if (state.readOnlyMode) count++;
    if (!state.clipboardSync) count++;
    if (state.invertScroll) count++;
    if (state.rightClickAction !== "back") count++;
    if (state.screenshotCopyOnly || state.screenshotCustomDir) count++;
    return count;
  }

  function resetAdvancedPreferences() {
    state.audioSource = "output";
    state.audioDuplicate = false;
    state.orientation = "auto";
    state.stayAwake = true;
    state.powerOffOnClose = false;
    state.showTouches = false;
    state.readOnlyMode = false;
    state.clipboardSync = true;
    state.invertScroll = false;
    state.rightClickAction = "back";
    state.screenshotCopyOnly = false;
    state.screenshotCustomDir = false;
    showToast("已将进阶偏好恢复为默认设置");
  }

  function orientationLabel(val) {
    const map = { auto: "自动", "@0": "竖屏 0°", "@90": "横屏 90°", "@270": "横屏 270°" };
    return map[val] || "自动";
  }

  function audioBadgeText() {
    if (!state.audioEnabled) return "关闭";
    return state.audioSource === "mic" ? "麦克风" : "Mac 转发";
  }

  function formatDuration(totalSec) {
    const hrs = String(Math.floor(totalSec / 3600)).padStart(2, "0");
    const mins = String(Math.floor((totalSec % 3600) / 60)).padStart(2, "0");
    const secs = String(totalSec % 60).padStart(2, "0");
    return hrs + ":" + mins + ":" + secs;
  }

  function showToast(msg) {
    state.toast = msg;
    if (state.toastTimer) clearTimeout(state.toastTimer);
    renderToastOnly();
    state.toastTimer = setTimeout(() => {
      state.toast = "";
      renderToastOnly();
    }, 2200);
  }

  function renderToastOnly() {
    const windowEl = root.querySelector(".mac-window");
    if (!windowEl) return;
    const oldToast = windowEl.querySelector(".toast");
    if (oldToast) oldToast.remove();
    if (state.toast) {
      windowEl.appendChild(el("div", { className: "toast", role: "status", text: state.toast }));
    }
  }

  function syncLiveTimer() {
    if (state.isRunning && !liveTimerInterval) {
      liveTimerInterval = setInterval(() => {
        state.liveElapsedSec += 1;
        const timerNodes = root.querySelectorAll("[data-live-timer]");
        const formatted = formatDuration(state.liveElapsedSec);
        timerNodes.forEach((node) => {
          node.textContent = formatted;
        });
      }, 1000);
    } else if (!state.isRunning && liveTimerInterval) {
      clearInterval(liveTimerInterval);
      liveTimerInterval = null;
    }
  }

  function getActiveOverrides() {
    const items = [];
    if (state.readOnlyMode) {
      items.push({ text: "只读模式已开启（键鼠与熄屏已禁用）· 点击调整", tone: "warn" });
    }
    if (state.audioEnabled && state.audioSource === "mic") {
      items.push({ text: "音频来源：手机麦克风 · 点击调整", tone: "accent" });
    }
    if (state.orientation !== "auto") {
      items.push({ text: "采集方向锁定：" + orientationLabel(state.orientation) + " · 点击调整", tone: "accent" });
    }
    return items;
  }

  function getLiveMetrics() {
    const dev = selectedDevice();
    const resStr =
      state.resolution === "0"
        ? dev.nativeResolution
        : state.resolution === "1080"
        ? "1920×864"
        : "1600×720";
    const fpsStr =
      state.fps === "60" ? "59.8 fps" : state.fps === "120" ? "119.2 fps" : "118.4 fps";
    const bitrateStr =
      state.bitrate === "8" ? "7.6 Mbps" : state.bitrate === "32" ? "28.4 Mbps" : "14.2 Mbps";
    return { resStr, fpsStr, bitrateStr, decodeStr: "1.8 ms" };
  }

  function toggleMirrorSession() {
    state.isRunning = !state.isRunning;
    if (state.isRunning) {
      state.liveElapsedSec = 252;
    }
    syncLiveTimer();
    render();
    showToast(state.isRunning ? "已开启 " + selectedDevice().name + " 原生投屏" : "已停止投屏会话");
  }

  // --- In-Place KeyMap State Updaters (Never detaches Popover Anchor!) ---

  function syncKeyMapCardInPlace() {
    const preset = selectedPreset();
    const totalCount = getActivePresets().length;
    const isOff = !state.keyMapEnabled || state.readOnlyMode;

    if (refs.keyMapSwitchEl) {
      const checked = state.keyMapEnabled && !state.readOnlyMode;
      refs.keyMapSwitchEl.className = "switch" + (checked ? " on" : "");
      refs.keyMapSwitchEl.setAttribute("aria-checked", checked ? "true" : "false");
      refs.keyMapSwitchEl.disabled = state.readOnlyMode;
    }

    if (refs.popoverTriggerBtn) {
      refs.popoverTriggerBtn.className = "keymap-trigger-btn" + (state.keyMapEnabled ? "" : " off");
      refs.popoverTriggerBtn.disabled = state.readOnlyMode;
      refs.popoverTriggerBtn.title = preset.title + " (" + preset.fileName + ")";
    }

    if (refs.triggerNameEl) {
      refs.triggerNameEl.textContent = preset.title;
    }

    if (refs.triggerBadgeEl) {
      refs.triggerBadgeEl.className = "source-badge " + preset.source;
      refs.triggerBadgeEl.textContent = preset.source === "builtin" ? "内置" : "JSON";
    }

    if (refs.triggerCountEl) {
      refs.triggerCountEl.textContent = (state.keyMapEnabled ? "共 " : "已暂停 · ") + totalCount + " 套";
    }

    if (refs.keyMapRow2El) {
      refs.keyMapRow2El.className = "keymap-row-secondary" + (isOff ? " keymap-controls-dimmed" : "");
    }

    if (refs.favoritesListEl) {
      refs.favoritesListEl.replaceChildren(...buildFavoriteNodes());
    }

    if (refs.keybindHintEl) {
      if (state.readOnlyMode) {
        refs.keybindHintEl.textContent = "只读保护中，已禁用键鼠回传";
        refs.keybindHintEl.title = "只读保护中，已禁用键鼠回传";
      } else if (!state.keyMapEnabled) {
        const pausedMsg = "开关开启后自动恢复「" + preset.title + "」";
        refs.keybindHintEl.textContent = pausedMsg;
        refs.keybindHintEl.title = pausedMsg;
      } else {
        const metaMsg = preset.keysCount + " 键" + (preset.switchKey ? " · " + preset.switchKey + " 锁视角" : "") + " · " + preset.summary;
        refs.keybindHintEl.textContent = metaMsg;
        refs.keybindHintEl.title = metaMsg;
      }
    }

    if (isPopoverCurrentlyOpen() && refs.popoverEl) {
      positionPopoverFallback(refs.popoverEl);
    }
  }

  function togglePin(presetId) {
    state.pinned[presetId] = !state.pinned[presetId];
    const preset = KEYMAPS.find((k) => k.id === presetId);
    refreshPopoverContent();
    syncKeyMapCardInPlace();
    if (preset) {
      showToast(isPinned(presetId) ? "已置顶常用方案「" + preset.title + "」" : "已取消置顶「" + preset.title + "」");
    }
  }

  function selectPreset(presetId, closePopoverAfter) {
    state.selectedKeyMapId = presetId;
    if (!state.keyMapEnabled) {
      state.keyMapEnabled = true;
    }
    const preset = KEYMAPS.find((k) => k.id === presetId);
    if (closePopoverAfter) {
      hideKeyMapPopover();
    }
    syncKeyMapCardInPlace();
    refreshPopoverContent();
    refreshFooterOnly();
    if (preset) {
      showToast("已切换键鼠映射：「" + preset.title + "」");
    }
  }

  // --- Popover Open/Close & Positioning Fallback ---

  function positionPopoverFallback(pop) {
    const trigger = refs.popoverTriggerBtn;
    if (!trigger || !pop) return;
    if (typeof CSS !== "undefined" && CSS.supports && CSS.supports("position-area: top span-right")) {
      pop.style.left = "";
      pop.style.top = "";
      pop.style.bottom = "";
      return;
    }
    const rect = trigger.getBoundingClientRect();
    const popWidth = 412;
    const left = Math.max(12, Math.min(rect.left, window.innerWidth - popWidth - 12));
    const bottom = Math.max(12, window.innerHeight - rect.top + 8);
    pop.style.left = left + "px";
    pop.style.bottom = bottom + "px";
    pop.style.top = "auto";
  }

  function isPopoverCurrentlyOpen() {
    if (!refs.popoverEl) return false;
    if (supportsNativePopover) {
      return refs.popoverEl.matches(":popover-open");
    }
    return state.popoverOpenFallback;
  }

  function openPopoverFilteredToPinned() {
    state.filterTab = "pinned";
    state.searchQuery = "";
    if (refs.popoverSearchInput) refs.popoverSearchInput.value = "";
    refreshPopoverContent();
    if (!isPopoverCurrentlyOpen()) {
      if (supportsNativePopover) {
        refs.popoverEl.showPopover();
      } else {
        positionPopoverFallback(refs.popoverEl);
        state.popoverOpenFallback = true;
        refs.popoverEl.classList.add(":popover-open");
        requestAnimationFrame(() => {
          if (refs.popoverSearchInput) refs.popoverSearchInput.focus();
        });
      }
    }
  }

  function hideKeyMapPopover() {
    const pop = refs.popoverEl;
    if (!pop) return;
    if (supportsNativePopover) {
      if (pop.matches(":popover-open")) {
        pop.hidePopover();
      }
    } else {
      state.popoverOpenFallback = false;
      pop.classList.remove(":popover-open");
    }
  }

  function toggleKeyMapPopoverFallback() {
    if (isPopoverCurrentlyOpen()) {
      hideKeyMapPopover();
    } else if (refs.popoverEl) {
      positionPopoverFallback(refs.popoverEl);
      state.popoverOpenFallback = true;
      refs.popoverEl.classList.add(":popover-open");
      requestAnimationFrame(() => {
        if (refs.popoverSearchInput) refs.popoverSearchInput.focus();
      });
    }
  }

  // --- Reusable UI Builders ---

  function renderSegmented(key, label, options, disabled) {
    const cur = String(state[key]);
    return el("div", { className: "seg-group" + (disabled ? " disabled" : "") }, [
      label ? el("span", { className: "seg-label", text: label }) : null,
      el(
        "div",
        { className: "segmented", role: "group", "aria-label": label || key },
        options.map((opt) =>
          el("button", {
            type: "button",
            className: "seg-btn" + (cur === String(opt.value) ? " active" : ""),
            "aria-pressed": cur === String(opt.value) ? "true" : "false",
            text: opt.label,
            onClick: () => {
              state[key] = opt.value;
              render();
            }
          })
        )
      )
    ]);
  }

  function renderSwitchButton(checked, disabled, ariaLabel, onToggle) {
    return el(
      "button",
      {
        type: "button",
        className: "switch" + (checked ? " on" : ""),
        role: "switch",
        "aria-checked": checked ? "true" : "false",
        "aria-label": ariaLabel,
        disabled: Boolean(disabled),
        onClick: onToggle
      },
      [el("span", { className: "switch-knob" })]
    );
  }

  function renderSwitchRow(key, title, desc, disabled) {
    const on = Boolean(state[key]);
    return el("div", { className: "inset-row" + (disabled ? " disabled" : "") }, [
      el("div", { className: "row-text" }, [
        el("div", { className: "row-title", text: title }),
        el("div", { className: "row-desc", text: desc })
      ]),
      renderSwitchButton(on, disabled, title, () => {
        state[key] = !state[key];
        render();
      })
    ]);
  }

  function renderVolumeRow() {
    const disabled = !state.audioEnabled;
    const valSpan = el("span", { className: "slider-val", text: state.audioVolume + "%" });
    const rangeInput = el("input", {
      type: "range",
      min: "0",
      max: "100",
      value: String(state.audioVolume),
      disabled: disabled,
      "aria-label": "Mac 播放音量",
      onInput: (e) => {
        state.audioVolume = Number(e.target.value);
        valSpan.textContent = state.audioVolume + "%";
      },
      onChange: () => {
        render();
      }
    });
    return el("div", { className: "inset-row row-col" + (disabled ? " disabled" : "") }, [
      el(
        "div",
        { style: { display: "flex", "align-items": "center", "justify-content": "space-between" } },
        [el("span", { className: "row-title", text: "Mac 播放音量" }), valSpan]
      ),
      el("div", { className: "slider-row" }, [
        el("span", { style: { color: "var(--text-secondary)", display: "inline-flex" } }, [svgIcon("speaker", 13)]),
        rangeInput
      ])
    ]);
  }

  function renderScreenshotDirRow() {
    const disabled = state.screenshotCopyOnly;
    const pathText = state.screenshotCustomDir ? "~/Pictures/MetalCast" : "桌面 (Desktop)";
    return el("div", { className: "inset-row" + (disabled ? " disabled" : "") }, [
      el("div", { className: "row-text" }, [
        el("div", { className: "row-title", text: "截图保存目录" }),
        el("div", { className: "row-desc", text: pathText })
      ]),
      el("div", { style: { display: "flex", "align-items": "center", gap: "6px", "flex-shrink": "0" } }, [
        state.screenshotCustomDir
          ? el("button", {
              type: "button",
              className: "btn btn-compact btn-ghost",
              text: "默认",
              onClick: () => {
                state.screenshotCustomDir = false;
                render();
                showToast("已恢复默认桌面截图目录");
              }
            })
          : null,
        el("button", {
          type: "button",
          className: "btn btn-compact",
          text: "选择…",
          onClick: () => {
            state.screenshotCustomDir = true;
            render();
            showToast("已选择截图目录：~/Pictures/MetalCast");
          }
        })
      ])
    ]);
  }

  function renderFilterTabs(onChange) {
    const allCount = getActivePresets().length;
    const pinnedCount = getActivePresets().filter((k) => isPinned(k.id)).length;
    const builtinCount = getActivePresets().filter((k) => k.source === "builtin").length;
    const customCount = getActivePresets().filter((k) => k.source === "custom").length;

    const tabs = [
      { id: "all", label: "全部 (" + allCount + ")" },
      { id: "pinned", label: "星标 (" + pinnedCount + ")" },
      { id: "builtin", label: "内置 (" + builtinCount + ")" },
      { id: "custom", label: "自定义 (" + customCount + ")" }
    ];

    return el(
      "div",
      { className: "filter-tabs", role: "tablist", "aria-label": "映射方案筛选" },
      tabs.map((tab) =>
        el("button", {
          type: "button",
          role: "tab",
          "aria-selected": state.filterTab === tab.id ? "true" : "false",
          className: "filter-tab" + (state.filterTab === tab.id ? " active" : ""),
          text: tab.label,
          onClick: () => {
            state.filterTab = tab.id;
            state.popoverFocusedIndex = -1;
            onChange();
          }
        })
      )
    );
  }

  function renderPresetListRow(preset, idx, isFocused) {
    const isSelected = state.selectedKeyMapId === preset.id;
    const pinned = isPinned(preset.id);

    return el(
      "div",
      {
        className: "preset-list-item" + (isSelected ? " active" : "") + (isFocused ? " kbd-focused" : ""),
        dataset: { index: idx }
      },
      [
        el(
          "button",
          {
            type: "button",
            className: "star-btn" + (pinned ? " pinned" : ""),
            title: pinned ? "取消置顶" : "置顶为常用",
            "aria-label": (pinned ? "取消置顶 " : "置顶 ") + preset.title,
            onClick: (e) => {
              e.stopPropagation();
              togglePin(preset.id);
            }
          },
          [svgIcon(pinned ? "starFilled" : "starOutline", 13)]
        ),
        el(
          "button",
          {
            type: "button",
            className: "preset-select-btn",
            onClick: () => {
              selectPreset(preset.id, true);
            }
          },
          [
            el("div", { className: "preset-item-main" }, [
              el("div", { className: "preset-item-title-row" }, [
                el("span", { className: "preset-item-name", text: preset.title }),
                el("span", { className: "preset-item-file", text: preset.fileName })
              ]),
              el("div", { className: "preset-item-sub", text: preset.summary })
            ]),
            el("div", { className: "preset-item-right" }, [
              el("span", { className: "preset-keys-count", text: preset.keysCount + " 键" }),
              el("span", {
                className: "source-badge " + preset.source,
                text: preset.source === "builtin" ? "内置" : "JSON"
              }),
              isSelected ? el("span", { className: "preset-check" }, [svgIcon("check", 12)]) : null
            ])
          ]
        )
      ]
    );
  }

  // --- Top Prototype Review Bar ---

  function renderProtoBar() {
    return [
      el("div", { className: "proto-bar" }, [
        el("div", { className: "proto-brand" }, [
          el("span", { className: "proto-tag", text: "方案 A 精修版" }),
          el("span", { className: "proto-title", text: "状态栏零冗余 × 双行键鼠映射 + Popover 浮层" })
        ]),
        el("div", { className: "proto-actions" }, [
          el("button", {
            type: "button",
            className: "proto-pill-btn" + (state.presetMode === "many" ? " active" : ""),
            text: state.presetMode === "many" ? "14 套方案（压测）" : "5 套内置",
            title: "切换内置 5 套 vs 多方案 14 套",
            onClick: () => {
              state.presetMode = state.presetMode === "many" ? "builtin" : "many";
              ensureValidSelectedPreset();
              render();
            }
          }),
          el("button", {
            type: "button",
            className: "proto-pill-btn" + (state.isRunning ? " live-active" : ""),
            text: state.isRunning ? "投屏中（实时遥测）" : "待机态（零冗余）",
            onClick: toggleMirrorSession
          }),
          el("button", {
            type: "button",
            className: "proto-pill-btn" + (state.readOnlyMode ? " warn-active" : ""),
            text: state.readOnlyMode ? "只读已开启" : "模拟只读覆盖",
            title: "切换只读模式以验证图1位置的条件覆盖提醒",
            onClick: () => {
              state.readOnlyMode = !state.readOnlyMode;
              render();
            }
          }),
          el(
            "button",
            {
              type: "button",
              className: "proto-pill-btn",
              onClick: () => {
                state.theme = state.theme === "dark" ? "light" : "dark";
                render();
              }
            },
            [
              svgIcon(state.theme === "dark" ? "sun" : "moon", 12),
              el("span", { text: state.theme === "dark" ? "浅色" : "深色" })
            ]
          )
        ])
      ]),
      el("div", { className: "proto-rationale" }, [
        el("div", {}, [
          el("strong", { text: "针对截图拥挤问题的精修：" }),
          document.createTextNode(
            "键鼠映射拆为清爽两行——第一行只放开关、完整不截断的方案选择器（内含「共 N 套 ∨」，去除重复「全部」按钮）与 JSON 目录入口；第二行固定展示常用置顶（含高亮当前项，点击不跳位）与键位摘要。"
          )
        ]),
        el("div", { className: "proto-diff-chips" }, [
          el("span", { className: "proto-diff-chip", text: "全名完整展示" }),
          el("span", { className: "proto-diff-chip", text: "常用位置固定" }),
          el("span", { className: "proto-diff-chip", text: "单一 Popover 入口" })
        ])
      ])
    ];
  }

  // --- macOS Window Chrome & Sidebar ---

  function renderTitlebar() {
    const advCount = nonDefaultAdvancedCount();
    return el("header", { className: "mac-titlebar" }, [
      el("div", { className: "titlebar-left" }, [
        el("div", { className: "traffic-lights", "aria-hidden": "true" }, [
          el("span", { className: "tl-dot tl-close" }),
          el("span", { className: "tl-dot tl-min" }),
          el("span", { className: "tl-dot tl-max" })
        ]),
        el("span", { className: "window-title", text: "MetalCast 控制中心" })
      ]),
      el("div", { className: "titlebar-right" }, [
        el(
          "button",
          {
            type: "button",
            className: "title-icon-btn" + (state.drawerOpen ? " active" : ""),
            onClick: () => {
              state.shortcutsOpen = false;
              state.drawerOpen = !state.drawerOpen;
              hideKeyMapPopover();
              render();
            }
          },
          [
            svgIcon("sliders", 13),
            el("span", { text: "进阶偏好" }),
            advCount > 0 ? el("span", { className: "count-badge", text: advCount }) : null
          ]
        ),
        el(
          "button",
          {
            type: "button",
            className: "title-icon-btn" + (state.shortcutsOpen ? " active" : ""),
            title: "快捷键速查 (?)",
            onClick: () => {
              state.drawerOpen = false;
              state.shortcutsOpen = !state.shortcutsOpen;
              hideKeyMapPopover();
              render();
            }
          },
          [svgIcon("help", 13), el("span", { text: "快捷键" })]
        ),
        el("div", { className: "status-pill" + (state.isRunning ? " live" : "") }, [
          el("span", { className: "status-dot" + (state.isRunning ? " pulsing" : "") }),
          el("span", { text: state.isRunning ? "投屏中" : "待机" })
        ])
      ])
    ]);
  }

  function renderSidebar() {
    return el("aside", { className: "sidebar" }, [
      el("div", { className: "sidebar-section" }, [
        el("div", { className: "sidebar-header" }, [
          el("span", { className: "sidebar-heading", text: "已连接设备" }),
          el("div", { style: { display: "flex", gap: "2px" } }, [
            el(
              "button",
              {
                type: "button",
                className: "mini-icon-btn",
                title: "无线发现与手动 IP 连接",
                "aria-label": "连接无线设备",
                onClick: () => showToast("模拟：打开无线连接与配对弹窗")
              },
              [svgIcon("plus", 12)]
            ),
            el(
              "button",
              {
                type: "button",
                className: "mini-icon-btn",
                title: "刷新已连接设备",
                "aria-label": "刷新已连接设备",
                onClick: () => showToast("已刷新本地与 mDNS 设备列表")
              },
              [svgIcon("refresh", 12)]
            )
          ])
        ]),
        el(
          "div",
          { className: "device-list" },
          DEVICES.map((dev) =>
            el(
              "button",
              {
                type: "button",
                className: "device-row" + (state.selectedDeviceId === dev.id ? " selected" : ""),
                onClick: () => {
                  state.selectedDeviceId = dev.id;
                  render();
                }
              },
              [
                el("div", { className: "device-avatar" }, [svgIcon(dev.isWifi ? "wifi" : "usb", 13)]),
                el("div", { className: "device-meta" }, [
                  el("div", { className: "device-name", text: dev.name }),
                  el("div", { className: "device-serial", text: dev.serial })
                ]),
                el("span", { className: "badge-mini", text: dev.badge })
              ]
            )
          )
        )
      ]),
      el("div", { className: "sidebar-spacer" }),
      el(
        "button",
        {
          type: "button",
          className: "wireless-card",
          onClick: () => showToast("模拟：打开无线连接与配对弹窗")
        },
        [
          el("span", { className: "wireless-left" }, [svgIcon("wifi", 13), el("span", { text: "无线连接与发现" })]),
          el("span", { className: "badge-mini", text: "无广播" })
        ]
      )
    ]);
  }

  // --- Workspace Sections ---

  function renderTelemetryStrip() {
    const m = getLiveMetrics();
    return el("div", { className: "telemetry-strip", role: "status", "aria-label": "实时串流遥测" }, [
      el("div", { className: "telemetry-items" }, [
        el("span", { className: "telemetry-live-badge" }, [
          el("span", { className: "status-dot pulsing" }),
          el("span", { text: "实时串流" })
        ]),
        el("span", { className: "telemetry-metric" }, [el("strong", { text: m.fpsStr })]),
        el("span", { className: "telemetry-sep", text: "·" }),
        el("span", { className: "telemetry-metric" }, [el("strong", { text: m.bitrateStr })]),
        el("span", { className: "telemetry-sep", text: "·" }),
        el("span", { className: "telemetry-metric" }, [
          document.createTextNode("解码 "),
          el("strong", { text: m.decodeStr })
        ]),
        el("span", { className: "telemetry-sep", text: "·" }),
        el("span", { className: "telemetry-metric" }, [el("strong", { text: m.resStr })])
      ]),
      el("div", { className: "telemetry-right" }, [
        el("span", { className: "telemetry-tech", text: "Metal NV12 0-Copy" }),
        el("span", { className: "telemetry-timer", dataset: { liveTimer: "1" }, text: formatDuration(state.liveElapsedSec) })
      ])
    ]);
  }

  function renderHeroDeviceCard() {
    const dev = selectedDevice();
    return el("section", { className: "device-action-card", "aria-label": "当前设备" }, [
      el("div", { className: "device-action-top" }, [
        el("div", { className: "device-bar-left" }, [
          el(
            "div",
            { className: "device-avatar", style: { background: "var(--accent-soft)", color: "var(--accent)" } },
            [svgIcon(dev.isWifi ? "wifi" : "usb", 14)]
          ),
          el("div", { style: { display: "flex", "flex-direction": "column", gap: "4px", "min-width": "0" } }, [
            el("div", { className: "device-chips-row" }, [
              el("h1", { className: "device-bar-title", text: dev.name }),
              el("span", { className: "chip green", text: "已授权在线" }),
              el("span", { className: "chip", text: dev.transportBadge })
            ]),
            el("div", { className: "device-chips-row" }, [
              el("span", { className: "chip mono", text: dev.serial }),
              el("span", { className: "chip mono", text: dev.tid })
            ])
          ])
        ]),
        el("div", { className: "device-bar-actions" }, [
          !dev.isWifi
            ? el(
                "button",
                {
                  type: "button",
                  className: "btn",
                  onClick: () => showToast("模拟：正在为 " + dev.name + " 切换 Wi-Fi 无线投屏…")
                },
                [svgIcon("wifi", 13), el("span", { text: "一键切无线" })]
              )
            : null,
          el(
            "button",
            {
              type: "button",
              className: "btn",
              onClick: () => showToast("模拟：打开 " + dev.name + " 手机文件管理器")
            },
            [svgIcon("folder", 13), el("span", { text: "手机文件" })]
          ),
          el(
            "button",
            {
              type: "button",
              className: "btn " + (state.isRunning ? "btn-danger" : "btn-primary"),
              onClick: toggleMirrorSession
            },
            [svgIcon(state.isRunning ? "stop" : "play", 11), el("span", { text: state.isRunning ? "停止投屏" : "开启原生投屏" })]
          )
        ])
      ])
    ]);
  }

  function renderStatusArea() {
    if (state.isRunning) {
      return renderTelemetryStrip();
    }
    const overrides = getActiveOverrides();
    if (overrides.length === 0) return null;

    return el(
      "div",
      { className: "override-strip", "aria-label": "进阶覆盖状态提醒" },
      overrides.map((ov) =>
        el(
          "button",
          {
            type: "button",
            className: "override-pill " + ov.tone,
            onClick: () => {
              state.shortcutsOpen = false;
              state.drawerOpen = true;
              render();
            }
          },
          [svgIcon("alert", 12), el("span", { text: ov.text })]
        )
      )
    );
  }

  function renderCoreWorkbenchGrid() {
    return el("div", { className: "grid-2" }, [
      el("section", { className: "card" }, [
        el("div", { className: "card-header" }, [
          el("h2", { className: "card-title", text: "画面与编码参数" }),
          el("span", { className: "card-caption", text: "下一次连接生效" })
        ]),
        renderSegmented("resolution", "目标分辨率限制", [
          { label: "原生原画", value: "0" },
          { label: "1080P", value: "1080" },
          { label: "720P", value: "720" }
        ]),
        renderSegmented("fps", "最大帧率上限", [
          { label: "自适应", value: "0" },
          { label: "60 fps", value: "60" },
          { label: "120 fps", value: "120" }
        ]),
        renderSegmented("bitrate", "视频比特率", [
          { label: "8 Mbps", value: "8" },
          { label: "16 Mbps", value: "16" },
          { label: "32 Mbps", value: "32" }
        ]),
        renderSegmented("codec", "硬件视频编码", [
          { label: "H.264（高兼容）", value: "h264" },
          { label: "H.265（省带宽）", value: "h265" }
        ])
      ]),
      el("section", { className: "card" }, [
        el("div", { className: "card-header" }, [
          el("h2", { className: "card-title", text: "常用音频与设备行为" }),
          el("span", { className: "card-caption", text: "音量与置顶即时生效" })
        ]),
        el("div", { className: "inset-list" }, [
          renderSwitchRow("audioEnabled", "低延迟音频转发", "将手机媒体与游戏音频通过 Mac 播放", false),
          renderVolumeRow(),
          renderSwitchRow("alwaysOnTop", "投屏窗口置顶显示", "让投屏画面悬浮在其他应用窗口上方", false),
          renderSwitchRow("screenOffOnStart", "启动后自动熄灭手机屏幕", "降低手机发热并保持电脑端触控渲染", state.readOnlyMode)
        ])
      ])
    ]);
  }

  // --- Scheme A Refined: 2-Row KeyMap Card + Native Popover ---

  function buildFavoriteNodes() {
    const pinnedList = getActivePresets().filter((p) => isPinned(p.id));
    const nodes = [el("span", { className: "keymap-favs-label", text: "常用" })];

    if (pinnedList.length === 0) {
      nodes.push(
        el("div", { className: "fav-empty-prompt" }, [
          el("span", { text: "点击列表 ★ 可置顶常用方案" }),
          el("button", {
            type: "button",
            className: "fav-add-btn",
            text: "+ 添加",
            onClick: () => {
              if (supportsNativePopover && refs.popoverEl && !refs.popoverEl.matches(":popover-open")) {
                refs.popoverEl.showPopover();
              } else {
                toggleKeyMapPopoverFallback();
              }
            }
          })
        ])
      );
      return nodes;
    }

    const visiblePinned = pinnedList.slice(0, 4);
    for (const preset of visiblePinned) {
      const isActive = state.keyMapEnabled && state.selectedKeyMapId === preset.id;
      nodes.push(
        el(
          "button",
          {
            type: "button",
            className: "fav-pill" + (isActive ? " active" : ""),
            title: isActive ? "当前方案：" + preset.title : "一键切换至 " + preset.title,
            onClick: () => selectPreset(preset.id, false)
          },
          [
            el("span", { className: "fav-pill-star" }, [svgIcon("starFilled", 10)]),
            el("span", { text: preset.title })
          ]
        )
      );
    }

    if (pinnedList.length > 4) {
      const overflowCount = pinnedList.length - 4;
      nodes.push(
        el("button", {
          type: "button",
          className: "fav-overflow-btn",
          text: "+" + overflowCount,
          title: "查看全部 " + pinnedList.length + " 个常用星标方案",
          onClick: openPopoverFilteredToPinned
        })
      );
    }

    return nodes;
  }

  function refreshPopoverContent() {
    if (refs.popoverFilterBar) {
      const freshTabs = renderFilterTabs(() => refreshPopoverContent());
      refs.popoverFilterBar.replaceChildren(...Array.from(freshTabs.childNodes));
    }
    if (refs.popoverClearBtn) {
      refs.popoverClearBtn.style.display = state.searchQuery ? "inline-flex" : "none";
    }
    if (!refs.popoverListEl) return;

    const list = getFilteredPresets();
    if (state.popoverFocusedIndex >= list.length) {
      state.popoverFocusedIndex = list.length - 1;
    }

    if (list.length === 0) {
      refs.popoverListEl.replaceChildren(
        el("div", { className: "popover-empty", text: "未找到匹配的映射方案，试试清除筛选或打开 JSON 目录" })
      );
      return;
    }

    const showGroups = state.filterTab === "all" && !state.searchQuery.trim();
    if (!showGroups) {
      const nodes = list.map((preset, idx) => renderPresetListRow(preset, idx, idx === state.popoverFocusedIndex));
      refs.popoverListEl.replaceChildren(...nodes);
      return;
    }

    const pinnedItems = list.filter((p) => isPinned(p.id));
    const otherItems = list.filter((p) => !isPinned(p.id));
    const orderedRows = [];
    let flatIdx = 0;

    if (pinnedItems.length > 0) {
      orderedRows.push(el("div", { className: "popover-group-heading", text: "常用置顶 (" + pinnedItems.length + ")" }));
      for (const preset of pinnedItems) {
        orderedRows.push(renderPresetListRow(preset, flatIdx, flatIdx === state.popoverFocusedIndex));
        flatIdx++;
      }
    }

    if (otherItems.length > 0) {
      orderedRows.push(el("div", { className: "popover-group-heading", text: "全部方案 (" + otherItems.length + ")" }));
      for (const preset of otherItems) {
        orderedRows.push(renderPresetListRow(preset, flatIdx, flatIdx === state.popoverFocusedIndex));
        flatIdx++;
      }
    }

    refs.popoverListEl.replaceChildren(...orderedRows);
  }

  function getOrderedPopoverPresets() {
    const list = getFilteredPresets();
    if (state.filterTab === "all" && !state.searchQuery.trim()) {
      return [...list.filter((p) => isPinned(p.id)), ...list.filter((p) => !isPinned(p.id))];
    }
    return list;
  }

  function buildSchemeAPopover() {
    if (refs.popoverEl && document.contains(refs.popoverEl)) {
      refreshPopoverContent();
      return refs.popoverEl;
    }

    const searchInput = el("input", {
      type: "search",
      className: "search-input",
      placeholder: "搜索游戏名、文件名或键位…",
      value: state.searchQuery,
      "aria-label": "搜索键鼠映射方案",
      onInput: (e) => {
        state.searchQuery = e.target.value;
        state.popoverFocusedIndex = 0;
        refreshPopoverContent();
      },
      onKeydown: (e) => {
        const ordered = getOrderedPopoverPresets();
        if (e.key === "ArrowDown") {
          e.preventDefault();
          if (ordered.length > 0) {
            state.popoverFocusedIndex = (state.popoverFocusedIndex + 1) % ordered.length;
            refreshPopoverContent();
            const activeRow = refs.popoverListEl.querySelector(".kbd-focused");
            if (activeRow) activeRow.scrollIntoView({ block: "nearest" });
          }
        } else if (e.key === "ArrowUp") {
          e.preventDefault();
          if (ordered.length > 0) {
            state.popoverFocusedIndex = state.popoverFocusedIndex <= 0 ? ordered.length - 1 : state.popoverFocusedIndex - 1;
            refreshPopoverContent();
            const activeRow = refs.popoverListEl.querySelector(".kbd-focused");
            if (activeRow) activeRow.scrollIntoView({ block: "nearest" });
          }
        } else if (e.key === "Enter") {
          const targetIdx = state.popoverFocusedIndex >= 0 ? state.popoverFocusedIndex : 0;
          if (ordered[targetIdx]) {
            e.preventDefault();
            selectPreset(ordered[targetIdx].id, true);
          }
        }
      }
    });

    const clearBtn = el(
      "button",
      {
        type: "button",
        className: "search-clear-btn",
        title: "清除搜索",
        "aria-label": "清除搜索",
        style: { display: state.searchQuery ? "inline-flex" : "none" },
        onClick: () => {
          state.searchQuery = "";
          searchInput.value = "";
          state.popoverFocusedIndex = -1;
          refreshPopoverContent();
          searchInput.focus();
        }
      },
      [svgIcon("close", 11)]
    );

    const filterBar = renderFilterTabs(() => refreshPopoverContent());
    const listEl = el("div", { className: "popover-list mc-scroll", role: "listbox", "aria-label": "键鼠映射方案列表" });

    refs.popoverSearchInput = searchInput;
    refs.popoverClearBtn = clearBtn;
    refs.popoverFilterBar = filterBar;
    refs.popoverListEl = listEl;

    const pop = el(
      "div",
      {
        id: "keymap-popover",
        popover: "auto",
        className: "keymap-popover",
        role: "dialog",
        "aria-label": "选择键鼠映射方案"
      },
      [
        el("div", { className: "popover-head" }, [
          el("search", {}, [
            el("div", { className: "search-box" }, [
              el("span", { className: "search-icon" }, [svgIcon("search", 12)]),
              searchInput,
              clearBtn
            ])
          ]),
          filterBar
        ]),
        listEl,
        el("div", { className: "popover-footer" }, [
          el("div", { className: "popover-footer-left" }, [
            el(
              "button",
              {
                type: "button",
                className: "btn btn-compact btn-ghost",
                onClick: () => showToast("已重新扫描键鼠映射目录")
              },
              [svgIcon("refresh", 12), el("span", { text: "刷新目录" })]
            ),
            el("span", { className: "popover-kbd-hint", text: "↑↓ 移动 · ↵ 选择 · Esc 关闭" })
          ]),
          el(
            "button",
            {
              type: "button",
              className: "btn btn-compact",
              onClick: () => showToast("模拟：打开 ~/Library/Application Support/MetalCast/keymap")
            },
            [svgIcon("folder", 12), el("span", { text: "打开 JSON 目录" })]
          )
        ])
      ]
    );

    if (supportsNativePopover) {
      pop.addEventListener("beforetoggle", (e) => {
        if (e.newState === "open") {
          state.popoverFocusedIndex = -1;
          refreshPopoverContent();
          positionPopoverFallback(pop);
        }
      });
      pop.addEventListener("toggle", (e) => {
        if (e.newState === "open" && refs.popoverSearchInput) {
          requestAnimationFrame(() => refs.popoverSearchInput.focus());
        }
      });
    }

    refs.popoverEl = pop;
    refreshPopoverContent();
    return pop;
  }

  function renderKeyMapCard() {
    const preset = selectedPreset();
    const totalCount = getActivePresets().length;
    const isOff = !state.keyMapEnabled || state.readOnlyMode;

    const switchBtn = renderSwitchButton(state.keyMapEnabled && !state.readOnlyMode, state.readOnlyMode, "启用键鼠映射", () => {
      state.keyMapEnabled = !state.keyMapEnabled;
      syncKeyMapCardInPlace();
      refreshFooterOnly();
      showToast(state.keyMapEnabled ? "已开启键鼠映射（" + selectedPreset().title + "）" : "已暂停键鼠映射（保留当前预设）");
    });
    refs.keyMapSwitchEl = switchBtn;

    const triggerNameEl = el("span", { className: "keymap-trigger-name", text: preset.title });
    const triggerBadgeEl = el("span", {
      className: "source-badge " + preset.source,
      text: preset.source === "builtin" ? "内置" : "JSON"
    });
    const triggerCountEl = el("span", {
      className: "keymap-trigger-count",
      text: (state.keyMapEnabled ? "共 " : "已暂停 · ") + totalCount + " 套"
    });

    refs.triggerNameEl = triggerNameEl;
    refs.triggerBadgeEl = triggerBadgeEl;
    refs.triggerCountEl = triggerCountEl;

    const triggerProps = {
      type: "button",
      className: "keymap-trigger-btn" + (state.keyMapEnabled ? "" : " off"),
      disabled: state.readOnlyMode,
      title: preset.title + " (" + preset.fileName + ")",
      "aria-haspopup": "dialog"
    };
    if (supportsNativePopover) {
      triggerProps.popovertarget = "keymap-popover";
    } else {
      triggerProps.onClick = toggleKeyMapPopoverFallback;
    }

    const triggerBtn = el("button", triggerProps, [
      el("span", { className: "keymap-trigger-left" }, [triggerNameEl, triggerBadgeEl]),
      el("span", { className: "keymap-trigger-right" }, [triggerCountEl, svgIcon("chevronDown", 11)])
    ]);
    refs.popoverTriggerBtn = triggerBtn;

    const favsWrap = el("div", { className: "keymap-favs-wrap" }, buildFavoriteNodes());
    refs.favoritesListEl = favsWrap;

    const metaText = state.readOnlyMode
      ? "只读保护中，已禁用键鼠回传"
      : !state.keyMapEnabled
      ? "开关开启后自动恢复「" + preset.title + "」"
      : preset.keysCount + " 键" + (preset.switchKey ? " · " + preset.switchKey + " 锁视角" : "") + " · " + preset.summary;

    const keybindHintEl = el("span", {
      className: "keymap-meta-hint",
      text: metaText,
      title: metaText
    });
    refs.keybindHintEl = keybindHintEl;

    const row2 = el(
      "div",
      { className: "keymap-row-secondary" + (isOff ? " keymap-controls-dimmed" : "") },
      [favsWrap, keybindHintEl]
    );
    refs.keyMapRow2El = row2;

    return el("section", { className: "keymap-card", "aria-label": "键鼠映射" }, [
      el("div", { className: "keymap-row-primary" }, [
        el("div", { className: "keymap-row-left" }, [
          el("div", { className: "keymap-toggle-cluster" }, [
            el("h2", { className: "keymap-label", text: "键鼠映射" }),
            switchBtn,
            state.readOnlyMode ? el("span", { className: "chip amber", text: "只读已暂停" }) : null
          ]),
          triggerBtn
        ]),
        el("div", { className: "keymap-row-right" }, [
          el(
            "button",
            {
              type: "button",
              className: "btn btn-compact btn-ghost btn-icon-only",
              title: "重新扫描映射目录",
              "aria-label": "重新扫描映射目录",
              onClick: () => showToast("已重新扫描内置与自定义 JSON 方案")
            },
            [svgIcon("refresh", 12)]
          ),
          el(
            "button",
            {
              type: "button",
              className: "btn btn-compact",
              title: "打开 ~/Library/Application Support/MetalCast/keymap",
              onClick: () => showToast("模拟：打开 ~/Library/Application Support/MetalCast/keymap")
            },
            [svgIcon("folder", 12), el("span", { text: "配置 JSON" })]
          )
        ])
      ]),
      row2
    ]);
  }

  // --- Advanced Preferences Drawer & Shortcuts Modal ---

  function drawerGroup(title, contentNodes) {
    return el("div", {}, [
      el("div", { className: "drawer-group-label", text: title }),
      el("div", { style: { display: "flex", "flex-direction": "column", gap: "9px" } }, contentNodes)
    ]);
  }

  function renderAdvancedPreferencesDrawer() {
    const advCount = nonDefaultAdvancedCount();
    return el(
      "div",
      {
        className: "drawer-backdrop",
        onClick: (e) => {
          if (e.target === e.currentTarget) {
            state.drawerOpen = false;
            render();
          }
        }
      },
      [
        el("aside", { className: "drawer-panel", role: "dialog", "aria-modal": "true", "aria-label": "进阶偏好设置" }, [
          el("div", { className: "drawer-header" }, [
            el("div", {}, [
              el("h2", { className: "drawer-title", text: "进阶偏好设置" }),
              el("div", { className: "drawer-subtitle", text: "所有改动自动持久化 · 标注项支持实时生效" })
            ]),
            el("div", { style: { display: "flex", "align-items": "center", gap: "5px" } }, [
              advCount > 0
                ? el("button", {
                    type: "button",
                    className: "btn btn-compact btn-ghost",
                    text: "恢复默认",
                    onClick: () => {
                      resetAdvancedPreferences();
                      render();
                    }
                  })
                : null,
              el(
                "button",
                {
                  type: "button",
                  className: "mini-icon-btn",
                  title: "关闭 (Esc)",
                  "aria-label": "关闭进阶偏好设置",
                  onClick: () => {
                    state.drawerOpen = false;
                    render();
                  }
                },
                [svgIcon("close", 12)]
              )
            ])
          ]),
          el("div", { className: "drawer-scroll mc-scroll" }, [
            drawerGroup("音频与采集方向", [
              renderSegmented(
                "audioSource",
                "音频来源",
                [
                  { label: "系统媒体", value: "output" },
                  { label: "手机麦克风", value: "mic" }
                ],
                !state.audioEnabled
              ),
              el("div", { className: "inset-list" }, [
                renderSwitchRow(
                  "audioDuplicate",
                  "手机端保留发声",
                  "Android 13+ 转发音频时保留手机扬声器同时播放",
                  !state.audioEnabled || state.audioSource === "mic"
                )
              ]),
              renderSegmented("orientation", "采集方向锁定", [
                { label: "自动", value: "auto" },
                { label: "竖屏 0°", value: "@0" },
                { label: "横屏 90°", value: "@90" },
                { label: "横屏 270°", value: "@270" }
              ])
            ]),
            drawerGroup("设备电源与画面反馈", [
              el("div", { className: "inset-list" }, [
                renderSwitchRow("stayAwake", "保持手机屏幕常亮", "投屏期间阻止设备自动休眠锁屏", state.readOnlyMode),
                renderSwitchRow("powerOffOnClose", "关闭投屏时自动息屏", "结束投屏或关闭窗口时自动熄灭手机屏幕", state.readOnlyMode),
                renderSwitchRow("showTouches", "显示触控点", "在手机画面上显示触控白点，便于演示与调试", state.readOnlyMode)
              ])
            ]),
            drawerGroup("键鼠、剪贴板与只读保护", [
              el("div", { className: "inset-list" }, [
                renderSwitchRow("readOnlyMode", "只读投屏模式", "仅观看画面并禁用键鼠触控回传，防止误操作", false),
                renderSwitchRow("clipboardSync", "双向剪贴板自动同步", "关闭后不再自动互通 Mac 与手机剪贴板（实时生效）", state.readOnlyMode),
                renderSwitchRow("invertScroll", "反转滚轮方向", "切换垂直滚轮方向（实时生效）", state.readOnlyMode)
              ]),
              renderSegmented(
                "rightClickAction",
                "鼠标右键行为（实时生效）",
                [
                  { label: "返回", value: "back" },
                  { label: "主屏幕", value: "home" },
                  { label: "不拦截", value: "ignore" }
                ],
                state.readOnlyMode
              )
            ]),
            drawerGroup("截图输出", [
              el("div", { className: "inset-list" }, [
                renderSwitchRow("screenshotCopyOnly", "截图仅复制到剪贴板", "不保存 PNG 文件到磁盘", false),
                renderScreenshotDirRow()
              ])
            ])
          ])
        ])
      ]
    );
  }

  function renderShortcutsModal() {
    return el(
      "div",
      {
        className: "modal-backdrop",
        onClick: (e) => {
          if (e.target === e.currentTarget) {
            state.shortcutsOpen = false;
            render();
          }
        }
      },
      [
        el("div", { className: "modal-card", role: "dialog", "aria-modal": "true", "aria-label": "快捷键速查" }, [
          el("div", { className: "modal-header" }, [
            el("div", {}, [
              el("h2", { className: "drawer-title", text: "投屏窗口快捷键与手势速查" }),
              el("div", { className: "drawer-subtitle", text: "按 ? 或 Esc 关闭 · 拖放 APK 可静默安装，普通文件推送至 Download" })
            ]),
            el(
              "button",
              {
                type: "button",
                className: "mini-icon-btn",
                "aria-label": "关闭快捷键弹窗",
                onClick: () => {
                  state.shortcutsOpen = false;
                  render();
                }
              },
              [svgIcon("close", 12)]
            )
          ]),
          el("div", { className: "modal-body mc-scroll" }, [
            el(
              "div",
              { className: "shortcut-groups" },
              SHORTCUT_GROUPS.map((group) =>
                el("div", {}, [
                  el("div", { className: "shortcut-group-title", text: group.title }),
                  el(
                    "div",
                    { className: "inset-list" },
                    group.items.map((item) =>
                      el("div", { className: "shortcut-row" }, [
                        el("span", { text: item.label }),
                        el(
                          "span",
                          { className: "kbd-list" },
                          item.keys.flatMap((k, idx) =>
                            idx > 0
                              ? [el("span", { className: "kbd-plus", text: "+" }), el("kbd", { className: "kbd", text: k })]
                              : [el("kbd", { className: "kbd", text: k })]
                          )
                        )
                      ])
                    )
                  )
                ])
              )
            )
          ])
        ])
      ]
    );
  }

  // --- Footer ---

  function getFooterStatusText() {
    const dev = selectedDevice();
    if (state.isRunning) {
      const kmText = state.readOnlyMode ? "只读" : state.keyMapEnabled ? selectedPreset().title : "映射暂停";
      return (
        "投屏运行中 · " +
        dev.name +
        "（" +
        audioBadgeText() +
        "，" +
        (state.codec === "h265" ? "H.265" : "H.264") +
        "，" +
        kmText +
        "）"
      );
    }
    return "已就绪 · 参数改动自动保存";
  }

  function refreshFooterOnly() {
    const footerLeftText = root.querySelector("[data-footer-status-text]");
    if (footerLeftText) {
      footerLeftText.textContent = getFooterStatusText();
    }
  }

  function renderFooter() {
    return el("footer", { className: "mac-footer" }, [
      el("div", { className: "footer-left" }, [
        el("span", {
          className: "status-dot",
          style: { color: state.isRunning ? "var(--success)" : "var(--text-tertiary)" }
        }),
        el("span", { dataset: { footerStatusText: "1" }, text: getFooterStatusText() })
      ]),
      el("div", { className: "footer-right", text: "已接入 " + DEVICES.length + " 台 · 附近无线 0 台" })
    ]);
  }

  // --- Full Render ---

  function render() {
    document.documentElement.setAttribute("data-theme", state.theme);
    ensureValidSelectedPreset();

    const hasOverlay = state.drawerOpen || state.shortcutsOpen;

    const workspaceNodes = [
      renderHeroDeviceCard(),
      renderStatusArea(),
      renderCoreWorkbenchGrid(),
      renderKeyMapCard(),
      el("div", { className: "subtle-footnote" }, [
        el("span", { text: "拖放本地 APK 至投屏画面可静默安装，拖入普通文件推送至 /sdcard/Download" }),
        el("div", { className: "subtle-footnote-hints" }, [
          el("span", {
            text: state.readOnlyMode
              ? "只读投屏已开启 · 键鼠、输入法与剪贴板回传已暂停"
              : "原生输入法直通 · 双向剪贴板 " + (state.clipboardSync ? "已开启" : "已暂停")
          })
        ])
      ])
    ];

    const shellContent = el(
      "div",
      {
        className: "window-shell-content",
        inert: hasOverlay
      },
      [
        renderSidebar(),
        el("main", { className: "workspace" }, [el("div", { className: "workspace-scroll mc-scroll" }, workspaceNodes)])
      ]
    );

    const bodyChildren = [shellContent];
    if (state.drawerOpen) {
      bodyChildren.push(renderAdvancedPreferencesDrawer());
    }
    if (state.shortcutsOpen) {
      bodyChildren.push(renderShortcutsModal());
    }
    bodyChildren.push(buildSchemeAPopover());
    if (state.toast) {
      bodyChildren.push(el("div", { className: "toast", role: "status", text: state.toast }));
    }

    const macWindow = el(
      "div",
      {
        className: "mac-window",
        dataset: { screenLabel: "方案 A 精修版" }
      },
      [renderTitlebar(), el("div", { className: "window-body" }, bodyChildren), renderFooter()]
    );

    root.replaceChildren(...renderProtoBar(), macWindow);
  }

  // Global keyboard shortcuts & fallback popover outside click
  window.addEventListener("keydown", (e) => {
    if (e.key === "Escape") {
      if (!supportsNativePopover && state.popoverOpenFallback) {
        hideKeyMapPopover();
        return;
      }
      if (state.shortcutsOpen) {
        state.shortcutsOpen = false;
        render();
      } else if (state.drawerOpen) {
        state.drawerOpen = false;
        render();
      }
    } else if ((e.key === "?" && !e.target.matches("input, textarea")) || (e.metaKey && e.key === "/")) {
      e.preventDefault();
      state.drawerOpen = false;
      state.shortcutsOpen = !state.shortcutsOpen;
      hideKeyMapPopover();
      render();
    }
  });

  if (!supportsNativePopover) {
    document.addEventListener("click", (e) => {
      if (!state.popoverOpenFallback || !refs.popoverEl) return;
      if (
        refs.popoverEl.contains(e.target) ||
        (refs.popoverTriggerBtn && refs.popoverTriggerBtn.contains(e.target))
      ) {
        return;
      }
      hideKeyMapPopover();
    });
  }

  window.addEventListener("resize", () => {
    if (isPopoverCurrentlyOpen() && refs.popoverEl) {
      positionPopoverFallback(refs.popoverEl);
    }
  });

  render();
})();
