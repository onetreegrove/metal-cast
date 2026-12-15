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
      transportBadge: "Wi-Fi 无线"
    },
    {
      id: "usb-1",
      name: "Pixel 8 Pro",
      serial: "39141FDJH0042K",
      tid: "tid:3",
      isWifi: false,
      badge: "USB",
      transportBadge: "USB 有线"
    }
  ];

  const KEYMAPS = [
    { id: "none", title: "关闭映射", desc: "普通桌面鼠标与触控透传模式" },
    { id: "gameforpeace", title: "和平精英", desc: "WASD 摇杆、~ 锁定无边界视角、M 地图自动释放鼠标" },
    { id: "tiktok", title: "抖音", desc: "方向键上下切换短视频、热键快速点赞" },
    { id: "identityv", title: "第五人格", desc: "多点触控与视角协同映射配置" },
    { id: "frag", title: "FRAG", desc: "FPS 左键开火、右键开镜与走位预设" }
  ];

  const SCHEMES = {
    A: {
      id: "A",
      name: "方案 A：精简主台 + 偏好抽屉",
      recommended: true,
      rationale: "彻底去除页签与静态宣传卡：主界面一屏只放高频参数与常用开关，低频进阶项收进右上角「进阶偏好」抽屉，快捷键收进「?」速查浮层。",
      chips: ["主屏零滚动", "高频/低频分离", "抽屉可随时呼出"]
    },
    B: {
      id: "B",
      name: "方案 B：左侧统一导航",
      recommended: false,
      rationale: "借鉴 macOS 系统设置：把设备切换与 4 个控制区收拢到左侧边栏，右侧取消一切页签，使用 1px 分隔的扁平分组列表呈现。",
      chips: ["系统设置直觉", "零顶部页签", "分类各司其职"]
    },
    C: {
      id: "C",
      name: "方案 C：单页分组折叠",
      recommended: false,
      rationale: "不设页签也不藏进抽屉：高频区常驻，低频区以 3 个带实时摘要的折叠组放在下方，收起状态也能一眼确认全部关键设置。",
      chips: ["单页全局可见", "摘要实时反馈", "按需原地展开"]
    }
  };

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

  const ICONS = {
    wifi: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"><path d="M2 6.2a9 9 0 0 1 12 0"/><path d="M4.6 9a5.4 5.4 0 0 1 6.8 0"/><path d="M7 11.7a1.8 1.8 0 0 1 2 0"/><circle cx="8" cy="13.6" r=".8" fill="currentColor" stroke="none"/></svg>`,
    usb: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><rect x="4.5" y="1.8" width="7" height="12.4" rx="1.6"/><line x1="7.2" y1="11.8" x2="8.8" y2="11.8"/></svg>`,
    plus: `<svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"><line x1="8" y1="3" x2="8" y2="13"/><line x1="3" y1="8" x2="13" y2="8"/></svg>`,
    refresh: `<svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M13.5 8a5.5 5.5 0 1 1-1.6-3.9"/><polyline points="13.5 2.5 13.5 5.5 10.5 5.5"/></svg>`,
    folder: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><path d="M1.8 4.2a1.2 1.2 0 0 1 1.2-1.2h3l1.4 1.5H13a1.2 1.2 0 0 1 1.2 1.2v6.1A1.2 1.2 0 0 1 13 13H3a1.2 1.2 0 0 1-1.2-1.2z"/></svg>`,
    play: `<svg width="11" height="11" viewBox="0 0 16 16" fill="currentColor"><path d="M4.2 2.8a.8.8 0 0 1 1.2-.68l8.2 5.2a.8.8 0 0 1 0 1.36l-8.2 5.2a.8.8 0 0 1-1.2-.68z"/></svg>`,
    stop: `<svg width="10" height="10" viewBox="0 0 16 16" fill="currentColor"><rect x="3" y="3" width="10" height="10" rx="2"/></svg>`,
    sliders: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"><line x1="2.5" y1="4.5" x2="13.5" y2="4.5"/><circle cx="6" cy="4.5" r="1.5" fill="var(--bg-window)"/><line x1="2.5" y1="8" x2="13.5" y2="8"/><circle cx="10.5" cy="8" r="1.5" fill="var(--bg-window)"/><line x1="2.5" y1="11.5" x2="13.5" y2="11.5"/><circle cx="5.5" cy="11.5" r="1.5" fill="var(--bg-window)"/></svg>`,
    help: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="6.2"/><path d="M6.4 6.2a1.7 1.7 0 0 1 3.3.5c0 1.1-1.7 1.4-1.7 2.4"/><circle cx="8" cy="11.7" r=".7" fill="currentColor" stroke="none"/></svg>`,
    close: `<svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"><line x1="4" y1="4" x2="12" y2="12"/><line x1="12" y1="4" x2="4" y2="12"/></svg>`,
    chevronRight: `<svg width="11" height="11" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><polyline points="6 3.5 10.5 8 6 12.5"/></svg>`,
    sun: `<svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"><circle cx="8" cy="8" r="2.8"/><path d="M8 1.5v1.5M8 13v1.5M1.5 8H3M13 8h1.5M3.4 3.4l1.1 1.1M11.5 11.5l1.1 1.1M12.6 3.4l-1.1 1.1M4.5 11.5l-1.1 1.1"/></svg>`,
    moon: `<svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M13.2 9.8A5.5 5.5 0 0 1 6.2 2.8a5.6 5.6 0 1 0 7 7z"/></svg>`,
    display: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"><rect x="1.8" y="2.5" width="12.4" height="8.5" rx="1.4"/><line x1="5.5" y1="13.5" x2="10.5" y2="13.5"/><line x1="8" y1="11" x2="8" y2="13.5"/></svg>`,
    speaker: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><polygon points="3 6.2 6 6.2 9.5 3.4 9.5 12.6 6 9.8 3 9.8"/><path d="M11.8 5.6a3.5 3.5 0 0 1 0 4.8"/></svg>`,
    gamepad: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><rect x="1.8" y="4.5" width="12.4" height="7" rx="3.2"/><line x1="4.8" y1="8" x2="6.8" y2="8"/><line x1="5.8" y1="7" x2="5.8" y2="9"/><circle cx="10.3" cy="7.2" r=".7" fill="currentColor" stroke="none"/><circle cx="11.7" cy="8.8" r=".7" fill="currentColor" stroke="none"/></svg>`,
    keyboard: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><rect x="1.6" y="3.5" width="12.8" height="9" rx="1.5"/><line x1="4.5" y1="9.8" x2="11.5" y2="9.8"/><line x1="4" y1="6.4" x2="5.2" y2="6.4"/><line x1="7.4" y1="6.4" x2="8.6" y2="6.4"/><line x1="10.8" y1="6.4" x2="12" y2="6.4"/></svg>`,
    check: `<svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polyline points="3.5 8.5 6.5 11.5 12.5 4.5"/></svg>`
  };

  const state = {
    scheme: "A",
    theme: "dark",
    selectedDeviceId: "wifi-1",
    isRunning: false,
    drawerOpen: false,
    shortcutsOpen: false,
    navSection: "stream",
    accordions: {
      audioCapture: false,
      deviceDisplay: false,
      inputCapture: false
    },
    toast: "",
    toastTimer: null,
    // Settings synced with real MetalCast SessionManager
    resolution: "0",
    fps: "0",
    bitrate: "16",
    codec: "h264",
    orientation: "auto",
    audioEnabled: true,
    audioVolume: 100,
    audioSource: "output",
    audioDuplicate: false,
    screenOffOnStart: false,
    alwaysOnTop: false,
    stayAwake: true,
    powerOffOnClose: false,
    showTouches: false,
    readOnlyMode: false,
    clipboardSync: true,
    invertScroll: false,
    rightClickAction: "back",
    screenshotCopyOnly: false,
    screenshotCustomDir: false,
    keyMapId: "gameforpeace"
  };

  const root = document.getElementById("proto-root");

  function selectedDevice() {
    return DEVICES.find((d) => d.id === state.selectedDeviceId) || DEVICES[0];
  }

  function showToast(msg) {
    state.toast = msg;
    if (state.toastTimer) clearTimeout(state.toastTimer);
    render();
    state.toastTimer = setTimeout(() => {
      state.toast = "";
      render();
    }, 2200);
  }

  function nonDefaultAdvancedCount() {
    let count = 0;
    if (state.audioVolume !== 100) count++;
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

  function resolutionLabel(val) {
    return val === "0" ? "原生原画" : val + "P";
  }

  function fpsLabel(val) {
    return val === "0" ? "自适应" : val + " fps";
  }

  function orientationLabel(val) {
    const map = { auto: "自动", "@0": "竖屏 0°", "@90": "横屏 90°", "@270": "横屏 270°" };
    return map[val] || "自动";
  }

  function rightClickLabel(val) {
    const map = { back: "返回", home: "主屏幕", ignore: "不拦截" };
    return map[val] || "返回";
  }

  function audioBadgeText() {
    if (!state.audioEnabled) return "关闭";
    return state.audioSource === "mic" ? "麦克风" : "Mac 转发";
  }

  function keyMapLabel() {
    const item = KEYMAPS.find((k) => k.id === state.keyMapId);
    return item ? (item.id === "none" ? "关闭" : item.title) : "关闭";
  }

  function renderSegmented(key, label, options, disabled = false) {
    const cur = String(state[key]);
    return `
      <div class="seg-group ${disabled ? "disabled" : ""}">
        ${label ? `<span class="seg-label">${label}</span>` : ""}
        <div class="segmented">
          ${options
            .map(
              (opt) => `
              <button type="button" class="seg-btn ${cur === String(opt.value) ? "active" : ""}" data-seg-key="${key}" data-seg-val="${opt.value}">
                ${opt.label}
              </button>`
            )
            .join("")}
        </div>
      </div>
    `;
  }

  function renderSwitchRow(key, title, desc, disabled = false) {
    const on = Boolean(state[key]);
    return `
      <div class="inset-row ${disabled ? "disabled" : ""}">
        <div class="row-text">
          <div class="row-title">${title}</div>
          <div class="row-desc">${desc}</div>
        </div>
        <button type="button" class="switch ${on ? "on" : ""}" data-toggle="${key}" aria-pressed="${on}">
          <span class="switch-knob"></span>
        </button>
      </div>
    `;
  }

  function renderVolumeRow() {
    const disabled = !state.audioEnabled;
    return `
      <div class="inset-row row-col ${disabled ? "disabled" : ""}">
        <div style="display:flex;align-items:center;justify-content:space-between;">
          <span class="row-title">Mac 播放音量</span>
          <span class="slider-val" data-volume-text>${state.audioVolume}%</span>
        </div>
        <div class="slider-row">
          <span style="color:var(--text-secondary);display:inline-flex;">${ICONS.speaker}</span>
          <input type="range" min="0" max="100" value="${state.audioVolume}" data-range="audioVolume" />
        </div>
      </div>
    `;
  }

  function renderScreenshotDirRow() {
    const disabled = state.screenshotCopyOnly;
    const pathText = state.screenshotCustomDir ? "~/Pictures/MetalCast" : "桌面 (Desktop)";
    return `
      <div class="inset-row ${disabled ? "disabled" : ""}">
        <div class="row-text">
          <div class="row-title">截图保存目录</div>
          <div class="row-desc">${pathText}</div>
        </div>
        <div style="display:flex;align-items:center;gap:6px;flex-shrink:0;">
          ${state.screenshotCustomDir ? `<button type="button" class="btn btn-compact btn-ghost" data-action="reset-shot-dir">默认</button>` : ""}
          <button type="button" class="btn btn-compact" data-action="pick-shot-dir">选择…</button>
        </div>
      </div>
    `;
  }

  function renderDeviceBar() {
    const dev = selectedDevice();
    return `
      <div class="device-action-bar">
        <div class="device-bar-left">
          <div class="device-avatar" style="background:var(--accent-soft);color:var(--accent);">${dev.isWifi ? ICONS.wifi : ICONS.usb}</div>
          <div style="min-width:0;">
            <div style="display:flex;align-items:center;gap:7px;flex-wrap:wrap;">
              <span class="device-bar-title">${dev.name}</span>
              <span class="chip green">已授权在线</span>
              <span class="chip">${dev.transportBadge}</span>
              <span class="chip mono">${dev.serial}</span>
            </div>
          </div>
        </div>
        <div class="device-bar-actions">
          ${!dev.isWifi ? `<button type="button" class="btn" data-action="switch-wifi">${ICONS.wifi}<span>切无线</span></button>` : ""}
          <button type="button" class="btn" data-action="open-files">${ICONS.folder}<span>手机文件</span></button>
          <button type="button" class="btn ${state.isRunning ? "btn-danger" : "btn-primary"}" data-action="toggle-mirror">
            ${state.isRunning ? `${ICONS.stop}<span>停止投屏</span>` : `${ICONS.play}<span>开启原生投屏</span>`}
          </button>
        </div>
      </div>
    `;
  }

  function renderSignalStrip() {
    return `
      <div class="signal-strip">
        <div class="signal-items">
          <span class="signal-item">分辨率 <strong>${resolutionLabel(state.resolution)}</strong></span>
          <span class="signal-item">帧率 <strong>${fpsLabel(state.fps)}</strong></span>
          <span class="signal-item">码率 <strong>${state.bitrate} Mbps</strong></span>
          <span class="signal-item">编码 <strong>${state.codec === "h265" ? "H.265" : "H.264"}</strong></span>
          <span class="signal-item">音频 <strong>${audioBadgeText()}</strong></span>
          <span class="signal-item">映射 <strong>${keyMapLabel()}</strong></span>
          ${state.readOnlyMode ? `<span class="chip" style="background:var(--warning-soft);color:var(--warning);">只读模式</span>` : ""}
        </div>
        <span class="signal-tech">VideoToolbox · Metal NV12</span>
      </div>
    `;
  }

  function renderVideoCard(includeOrientation = false) {
    return `
      <div class="card">
        <div class="card-header">
          <span class="card-title">画面与编码参数</span>
          <span class="card-caption">下一次连接生效</span>
        </div>
        ${renderSegmented("resolution", "目标分辨率限制", [
          { label: "原生原画", value: "0" },
          { label: "1080P", value: "1080" },
          { label: "720P", value: "720" }
        ])}
        ${renderSegmented("fps", "最大帧率上限", [
          { label: "自适应", value: "0" },
          { label: "60 fps", value: "60" },
          { label: "120 fps", value: "120" }
        ])}
        ${renderSegmented("bitrate", "视频比特率", [
          { label: "8 Mbps", value: "8" },
          { label: "16 Mbps", value: "16" },
          { label: "32 Mbps", value: "32" }
        ])}
        ${renderSegmented("codec", "硬件视频编码", [
          { label: "H.264（高兼容）", value: "h264" },
          { label: "H.265（省带宽）", value: "h265" }
        ])}
        ${
          includeOrientation
            ? renderSegmented("orientation", "采集方向锁定", [
                { label: "自动", value: "auto" },
                { label: "竖屏 0°", value: "@0" },
                { label: "横屏 90°", value: "@90" },
                { label: "横屏 270°", value: "@270" }
              ])
            : ""
        }
      </div>
    `;
  }

  function renderCoreAudioBehaviorCard() {
    return `
      <div class="card">
        <div class="card-header">
          <span class="card-title">常用音频与设备行为</span>
          <span class="card-caption">音量与置顶即时生效</span>
        </div>
        <div class="inset-list">
          ${renderSwitchRow("audioEnabled", "低延迟音频转发", "将手机媒体与游戏音频通过 Mac 播放")}
          ${renderVolumeRow()}
          ${renderSwitchRow("alwaysOnTop", "投屏窗口置顶显示", "让投屏画面悬浮在其他应用窗口上方")}
          ${renderSwitchRow("screenOffOnStart", "启动后自动熄灭手机屏幕", "降低手机发热并保持电脑端触控渲染", state.readOnlyMode)}
        </div>
      </div>
    `;
  }

  function renderSchemeA() {
    return `
      <div class="workspace-scroll">
        ${renderDeviceBar()}
        ${renderSignalStrip()}
        <div class="grid-2">
          ${renderVideoCard(false)}
          ${renderCoreAudioBehaviorCard()}
        </div>
        <div class="keymap-strip">
          <div class="keymap-strip-left">
            <span class="keymap-label">键鼠映射</span>
            ${KEYMAPS.map(
              (km) => `
              <button type="button" class="preset-pill ${state.keyMapId === km.id ? "active" : ""}" data-keymap="${km.id}">
                ${km.title}
              </button>`
            ).join("")}
          </div>
          <button type="button" class="btn btn-compact" data-action="open-keymap-dir">${ICONS.folder}<span>配置 JSON</span></button>
        </div>
        <div class="subtle-footnote">
          <span>拖放本地 APK 至投屏画面可静默安装，拖入普通文件推送至 /sdcard/Download</span>
          <div class="subtle-footnote-hints">
            <span>原生输入法直通</span>
            <span>双向剪贴板 ${state.clipboardSync && !state.readOnlyMode ? "已开启" : "已暂停"}</span>
          </div>
        </div>
      </div>
    `;
  }

  function renderSchemeB() {
    const nav = state.navSection;
    let bodyHtml = "";

    if (nav === "stream") {
      bodyHtml = `
        <div class="grid-2">
          ${renderVideoCard(false)}
          <div class="card">
            <div class="card-header">
              <span class="card-title">画面方向与显示</span>
              <span class="card-caption">减少横竖屏跳变</span>
            </div>
            ${renderSegmented("orientation", "采集方向锁定", [
              { label: "自动", value: "auto" },
              { label: "竖屏 0°", value: "@0" },
              { label: "横屏 90°", value: "@90" },
              { label: "横屏 270°", value: "@270" }
            ])}
            <div class="inset-list" style="margin-top:4px;">
              ${renderSwitchRow("alwaysOnTop", "投屏窗口置顶显示", "让投屏画面悬浮在其他窗口上方，切换即时生效")}
              ${renderSwitchRow("showTouches", "显示触控点", "在手机画面上显示触控白点，便于演示与调试", state.readOnlyMode)}
            </div>
          </div>
        </div>
      `;
    } else if (nav === "audioPower") {
      bodyHtml = `
        <div class="grid-2">
          <div class="card">
            <div class="card-header">
              <span class="card-title">音频转发与输出</span>
              <span class="card-caption">音量调节即时生效</span>
            </div>
            <div class="inset-list">
              ${renderSwitchRow("audioEnabled", "低延迟音频转发", "将手机媒体与游戏音频通过 Mac 扬声器播放")}
              ${renderVolumeRow()}
              ${renderSwitchRow("audioDuplicate", "手机端保留发声", "Android 13+ 转发音频时保留手机扬声器同时播放", !state.audioEnabled || state.audioSource === "mic")}
            </div>
            ${renderSegmented(
              "audioSource",
              "音频来源",
              [
                { label: "系统媒体", value: "output" },
                { label: "手机麦克风", value: "mic" }
              ],
              !state.audioEnabled
            )}
          </div>
          <div class="card">
            <div class="card-header">
              <span class="card-title">手机屏幕与电源策略</span>
              <span class="card-caption">投屏连接周期控制</span>
            </div>
            <div class="inset-list">
              ${renderSwitchRow("screenOffOnStart", "启动后自动熄灭手机屏幕", "保持电脑端持续渲染与触控，降低发热", state.readOnlyMode)}
              ${renderSwitchRow("stayAwake", "保持手机屏幕常亮", "投屏期间阻止设备自动休眠锁屏", state.readOnlyMode)}
              ${renderSwitchRow("powerOffOnClose", "关闭投屏时自动息屏", "结束投屏或关闭窗口时自动熄灭手机屏幕", state.readOnlyMode)}
            </div>
          </div>
        </div>
      `;
    } else if (nav === "keymap") {
      bodyHtml = `
        <div class="card">
          <div class="card-header">
            <span class="card-title">游戏 / 应用键鼠映射预设</span>
            <button type="button" class="btn btn-compact" data-action="open-keymap-dir">${ICONS.folder}<span>打开配置目录 JSON</span></button>
          </div>
          <div class="keymap-grid">
            ${KEYMAPS.map(
              (km) => `
              <button type="button" class="keymap-tile ${state.keyMapId === km.id ? "active" : ""}" data-keymap="${km.id}">
                <div class="keymap-tile-top">
                  <span>${km.title}</span>
                  ${state.keyMapId === km.id ? `<span style="color:var(--accent);display:inline-flex;">${ICONS.check}</span>` : ""}
                </div>
                <div class="keymap-tile-desc">${km.desc}</div>
              </button>`
            ).join("")}
          </div>
        </div>
      `;
    } else {
      bodyHtml = `
        <div class="grid-2">
          <div class="card">
            <div class="card-header">
              <span class="card-title">键鼠控制与剪贴板</span>
              <span class="card-caption">大多数支持实时生效</span>
            </div>
            <div class="inset-list">
              ${renderSwitchRow("readOnlyMode", "只读投屏模式", "仅观看画面并禁用键鼠触控回传，防止误操作")}
              ${renderSwitchRow("clipboardSync", "双向剪贴板自动同步", "关闭后不再自动互通 Mac 与手机剪贴板", state.readOnlyMode)}
              ${renderSwitchRow("invertScroll", "反转滚轮方向", "切换投屏窗口内的垂直滚轮滚动方向，即时生效", state.readOnlyMode)}
            </div>
            ${renderSegmented(
              "rightClickAction",
              "鼠标右键行为",
              [
                { label: "返回", value: "back" },
                { label: "主屏幕", value: "home" },
                { label: "不拦截", value: "ignore" }
              ],
              state.readOnlyMode
            )}
          </div>
          <div class="card">
            <div class="card-header">
              <span class="card-title">截图与拖放输出</span>
              <span class="card-caption">无损 PNG 截图偏好</span>
            </div>
            <div class="inset-list">
              ${renderSwitchRow("screenshotCopyOnly", "截图仅复制到剪贴板", "截图后直接写入剪贴板，不保存 PNG 文件到磁盘")}
              ${renderScreenshotDirRow()}
            </div>
            <div class="row-desc" style="padding:2px 2px 0;">
              提示：支持拖放本地 APK 至投屏画面静默安装，拖放普通文件推送至手机 Download 目录。
            </div>
          </div>
        </div>
      `;
    }

    return `
      <div class="workspace-scroll">
        ${renderDeviceBar()}
        ${renderSignalStrip()}
        ${bodyHtml}
      </div>
    `;
  }

  function renderSchemeC() {
    const audioSummary = state.audioEnabled
      ? `${audioBadgeText()} · ${state.audioVolume}% · ${orientationLabel(state.orientation)}`
      : `音频已关闭 · ${orientationLabel(state.orientation)}`;
    const powerSummary = [
      state.stayAwake ? "常亮" : "允许休眠",
      state.powerOffOnClose ? "关窗息屏" : "",
      state.showTouches ? "触控白点" : ""
    ]
      .filter(Boolean)
      .join(" · ");
    const inputSummary = [
      state.readOnlyMode ? "只读" : `右键${rightClickLabel(state.rightClickAction)}`,
      state.clipboardSync && !state.readOnlyMode ? "剪贴板同步" : "剪贴板关闭",
      state.screenshotCopyOnly ? "截图仅复制" : state.screenshotCustomDir ? "自定义目录" : "截图存桌面"
    ].join(" · ");

    return `
      <div class="workspace-scroll">
        ${renderDeviceBar()}
        ${renderSignalStrip()}
        <div class="grid-2">
          ${renderVideoCard(false)}
          <div class="card">
            <div class="card-header">
              <span class="card-title">核心控制与键鼠映射</span>
              <span class="card-caption">即时生效</span>
            </div>
            <div class="inset-list">
              ${renderSwitchRow("audioEnabled", "低延迟音频转发", "通过 Mac 扬声器或耳机播放手机音频")}
              ${renderSwitchRow("alwaysOnTop", "投屏窗口置顶显示", "悬浮在其他窗口上方")}
              ${renderSwitchRow("screenOffOnStart", "启动后自动熄灭手机屏幕", "保持电脑端渲染与触控", state.readOnlyMode)}
            </div>
            <div class="seg-group">
              <span class="seg-label">键鼠映射预设</span>
              <div style="display:flex;gap:5px;flex-wrap:wrap;">
                ${KEYMAPS.map(
                  (km) => `
                  <button type="button" class="preset-pill ${state.keyMapId === km.id ? "active" : ""}" data-keymap="${km.id}">
                    ${km.title}
                  </button>`
                ).join("")}
              </div>
            </div>
          </div>
        </div>

        <div class="accordion ${state.accordions.audioCapture ? "open" : ""}">
          <button type="button" class="accordion-trigger" data-accordion="audioCapture">
            <div class="accordion-left">
              <span class="accordion-chevron">${ICONS.chevronRight}</span>
              <span class="accordion-title">音频与采集方向进阶</span>
            </div>
            <div class="accordion-right">
              <span class="accordion-summary">${audioSummary}</span>
            </div>
          </button>
          ${
            state.accordions.audioCapture
              ? `<div class="accordion-body">
                  <div class="inset-list">
                    ${renderVolumeRow()}
                    ${renderSwitchRow("audioDuplicate", "手机端保留发声", "Android 13+ 转发音频时保留手机扬声器同时播放", !state.audioEnabled || state.audioSource === "mic")}
                  </div>
                  <div class="grid-2">
                    ${renderSegmented(
                      "audioSource",
                      "音频来源",
                      [
                        { label: "系统媒体", value: "output" },
                        { label: "手机麦克风", value: "mic" }
                      ],
                      !state.audioEnabled
                    )}
                    ${renderSegmented("orientation", "采集方向锁定", [
                      { label: "自动", value: "auto" },
                      { label: "竖屏 0°", value: "@0" },
                      { label: "横屏 90°", value: "@90" },
                      { label: "横屏 270°", value: "@270" }
                    ])}
                  </div>
                </div>`
              : ""
          }
        </div>

        <div class="accordion ${state.accordions.deviceDisplay ? "open" : ""}">
          <button type="button" class="accordion-trigger" data-accordion="deviceDisplay">
            <div class="accordion-left">
              <span class="accordion-chevron">${ICONS.chevronRight}</span>
              <span class="accordion-title">设备电源与触控反馈</span>
            </div>
            <div class="accordion-right">
              <span class="accordion-summary">${powerSummary}</span>
            </div>
          </button>
          ${
            state.accordions.deviceDisplay
              ? `<div class="accordion-body">
                  <div class="inset-list">
                    ${renderSwitchRow("stayAwake", "保持手机屏幕常亮", "投屏期间阻止设备自动休眠锁屏", state.readOnlyMode)}
                    ${renderSwitchRow("powerOffOnClose", "关闭投屏时自动息屏", "结束投屏或关闭窗口时自动熄灭手机屏幕", state.readOnlyMode)}
                    ${renderSwitchRow("showTouches", "显示触控点", "在手机画面上显示触控白点，便于演示或键位调试", state.readOnlyMode)}
                  </div>
                </div>`
              : ""
          }
        </div>

        <div class="accordion ${state.accordions.inputCapture ? "open" : ""}">
          <button type="button" class="accordion-trigger" data-accordion="inputCapture">
            <div class="accordion-left">
              <span class="accordion-chevron">${ICONS.chevronRight}</span>
              <span class="accordion-title">输入、剪贴板与截图输出</span>
            </div>
            <div class="accordion-right">
              <span class="accordion-summary">${inputSummary}</span>
            </div>
          </button>
          ${
            state.accordions.inputCapture
              ? `<div class="accordion-body">
                  <div class="inset-list">
                    ${renderSwitchRow("readOnlyMode", "只读投屏模式", "仅观看画面并禁用键鼠触控回传，防止误操作")}
                    ${renderSwitchRow("clipboardSync", "双向剪贴板自动同步", "关闭后不再自动互通 Mac 与手机剪贴板内容", state.readOnlyMode)}
                    ${renderSwitchRow("invertScroll", "反转滚轮方向", "切换投屏窗口内的垂直滚轮滚动方向，即时生效", state.readOnlyMode)}
                    ${renderSwitchRow("screenshotCopyOnly", "截图仅复制到剪贴板", "截图后直接写入剪贴板，不保存 PNG 文件到磁盘")}
                    ${renderScreenshotDirRow()}
                  </div>
                  ${renderSegmented(
                    "rightClickAction",
                    "鼠标右键行为",
                    [
                      { label: "返回", value: "back" },
                      { label: "主屏幕", value: "home" },
                      { label: "不拦截", value: "ignore" }
                    ],
                    state.readOnlyMode
                  )}
                </div>`
              : ""
          }
        </div>
      </div>
    `;
  }

  function renderDrawer() {
    if (state.scheme !== "A" || !state.drawerOpen) return "";
    return `
      <div class="drawer-backdrop" data-action="close-drawer">
        <div class="drawer-panel" onclick="event.stopPropagation()">
          <div class="drawer-header">
            <div>
              <div class="drawer-title">进阶偏好设置</div>
              <div class="drawer-subtitle">所有改动自动持久化 · 标注项支持实时生效</div>
            </div>
            <button type="button" class="mini-icon-btn" data-action="close-drawer" title="关闭 (Esc)">${ICONS.close}</button>
          </div>
          <div class="drawer-scroll">
            <div>
              <div class="drawer-group-label">音频与采集方向</div>
              <div style="display:flex;flex-direction:column;gap:9px;">
                ${renderSegmented(
                  "audioSource",
                  "音频来源",
                  [
                    { label: "系统媒体", value: "output" },
                    { label: "手机麦克风", value: "mic" }
                  ],
                  !state.audioEnabled
                )}
                <div class="inset-list">
                  ${renderSwitchRow("audioDuplicate", "手机端保留发声", "Android 13+ 转发音频时保留手机扬声器同时播放", !state.audioEnabled || state.audioSource === "mic")}
                </div>
                ${renderSegmented("orientation", "采集方向锁定", [
                  { label: "自动", value: "auto" },
                  { label: "竖屏 0°", value: "@0" },
                  { label: "横屏 90°", value: "@90" },
                  { label: "横屏 270°", value: "@270" }
                ])}
              </div>
            </div>

            <div>
              <div class="drawer-group-label">设备电源与画面反馈</div>
              <div class="inset-list">
                ${renderSwitchRow("stayAwake", "保持手机屏幕常亮", "投屏期间阻止设备自动休眠锁屏", state.readOnlyMode)}
                ${renderSwitchRow("powerOffOnClose", "关闭投屏时自动息屏", "结束投屏或关闭窗口时自动熄灭手机屏幕", state.readOnlyMode)}
                ${renderSwitchRow("showTouches", "显示触控点", "在手机画面上显示触控白点，便于演示与调试", state.readOnlyMode)}
              </div>
            </div>

            <div>
              <div class="drawer-group-label">键鼠、剪贴板与只读保护</div>
              <div style="display:flex;flex-direction:column;gap:9px;">
                <div class="inset-list">
                  ${renderSwitchRow("readOnlyMode", "只读投屏模式", "仅观看画面并禁用键鼠触控回传，防止误操作")}
                  ${renderSwitchRow("clipboardSync", "双向剪贴板自动同步", "关闭后不再自动互通 Mac 与手机剪贴板（实时生效）", state.readOnlyMode)}
                  ${renderSwitchRow("invertScroll", "反转滚轮方向", "切换垂直滚轮方向（实时生效）", state.readOnlyMode)}
                </div>
                ${renderSegmented(
                  "rightClickAction",
                  "鼠标右键行为（实时生效）",
                  [
                    { label: "返回", value: "back" },
                    { label: "主屏幕", value: "home" },
                    { label: "不拦截", value: "ignore" }
                  ],
                  state.readOnlyMode
                )}
              </div>
            </div>

            <div>
              <div class="drawer-group-label">截图输出</div>
              <div class="inset-list">
                ${renderSwitchRow("screenshotCopyOnly", "截图仅复制到剪贴板", "不保存 PNG 文件到磁盘")}
                ${renderScreenshotDirRow()}
              </div>
            </div>
          </div>
        </div>
      </div>
    `;
  }

  function renderShortcutsModal() {
    if (!state.shortcutsOpen) return "";
    return `
      <div class="modal-backdrop" data-action="close-shortcuts">
        <div class="modal-card" onclick="event.stopPropagation()">
          <div class="modal-header">
            <div>
              <div class="drawer-title">投屏窗口快捷键与手势速查</div>
              <div class="drawer-subtitle">按 ? 或 Esc 关闭 · 拖放 APK 可静默安装，普通文件推送至 Download</div>
            </div>
            <button type="button" class="mini-icon-btn" data-action="close-shortcuts">${ICONS.close}</button>
          </div>
          <div class="modal-body">
            <div class="shortcut-groups">
              ${SHORTCUT_GROUPS.map(
                (group) => `
                <div>
                  <div class="shortcut-group-title">${group.title}</div>
                  <div class="inset-list">
                    ${group.items
                      .map(
                        (item) => `
                        <div class="shortcut-row">
                          <span>${item.label}</span>
                          <span class="kbd-list">
                            ${item.keys
                              .map(
                                (k, idx) =>
                                  `${idx > 0 ? `<span class="kbd-plus">+</span>` : ""}<kbd class="kbd">${k}</kbd>`
                              )
                              .join("")}
                          </span>
                        </div>`
                      )
                      .join("")}
                  </div>
                </div>`
              ).join("")}
            </div>
          </div>
        </div>
      </div>
    `;
  }

  function renderSidebar() {
    const navItems = [
      { id: "stream", label: "画面与编码", icon: ICONS.display, sub: resolutionLabel(state.resolution) },
      { id: "audioPower", label: "音频与电源", icon: ICONS.speaker, sub: state.audioEnabled ? `${state.audioVolume}%` : "静音" },
      { id: "keymap", label: "键鼠映射", icon: ICONS.gamepad, sub: keyMapLabel() },
      { id: "inputCapture", label: "输入与截图", icon: ICONS.keyboard, sub: state.readOnlyMode ? "只读" : "正常" }
    ];

    return `
      <aside class="sidebar">
        <div class="sidebar-section">
          <div class="sidebar-header">
            <span class="sidebar-heading">已连接设备</span>
            <div style="display:flex;gap:2px;">
              <button type="button" class="mini-icon-btn" data-action="add-wifi" title="连接无线设备">${ICONS.plus}</button>
              <button type="button" class="mini-icon-btn" data-action="scan-devices" title="刷新设备">${ICONS.refresh}</button>
            </div>
          </div>
          ${DEVICES.map(
            (dev) => `
            <button type="button" class="device-row ${state.selectedDeviceId === dev.id ? "selected" : ""}" data-device="${dev.id}">
              <div class="device-avatar">${dev.isWifi ? ICONS.wifi : ICONS.usb}</div>
              <div class="device-meta">
                <div class="device-name">${dev.name}</div>
                <div class="device-serial">${dev.serial}</div>
              </div>
              <span class="badge-mini">${dev.badge}</span>
            </button>`
          ).join("")}
        </div>

        ${
          state.scheme === "B"
            ? `<div class="sidebar-section">
                <div class="sidebar-header"><span class="sidebar-heading">控制区</span></div>
                <div class="nav-list">
                  ${navItems
                    .map(
                      (item) => `
                      <button type="button" class="nav-item ${state.navSection === item.id ? "active" : ""}" data-nav="${item.id}">
                        <span class="nav-item-left"><span class="nav-icon">${item.icon}</span><span>${item.label}</span></span>
                        <span class="nav-sub">${item.sub}</span>
                      </button>`
                    )
                    .join("")}
                </div>
              </div>`
            : ""
        }

        <div class="sidebar-spacer"></div>

        <button type="button" class="wireless-card" data-action="add-wifi">
          <span class="wireless-left">${ICONS.wifi}<span>无线连接与发现</span></span>
          <span class="badge-mini">无广播</span>
        </button>
      </aside>
    `;
  }

  function render() {
    document.documentElement.setAttribute("data-theme", state.theme);
    const scheme = SCHEMES[state.scheme];
    const advCount = nonDefaultAdvancedCount();
    const dev = selectedDevice();

    const workspaceContent =
      state.scheme === "A"
        ? renderSchemeA()
        : state.scheme === "B"
        ? renderSchemeB()
        : renderSchemeC();

    const footerStatus = state.isRunning
      ? `投屏运行中 · ${dev.name}（${audioBadgeText()}，${state.codec === "h265" ? "H.265" : "H.264"}${state.readOnlyMode ? "，只读" : ""}）`
      : "已就绪 · 参数改动自动保存";

    root.innerHTML = `
      <div class="proto-bar">
        <div class="proto-brand">
          <span class="proto-tag">UI 架构重构对比</span>
          <span class="proto-title">MetalCast 控制中心 · 无页签方案</span>
        </div>
        <div class="proto-schemes">
          ${Object.values(SCHEMES)
            .map(
              (s) => `
              <button type="button" class="proto-scheme-btn ${state.scheme === s.id ? "active" : ""}" data-scheme="${s.id}">
                <span>${s.name}</span>
                ${s.recommended ? `<span class="proto-rec">推荐</span>` : ""}
              </button>`
            )
            .join("")}
        </div>
        <div class="proto-actions">
          <button type="button" class="proto-pill-btn ${state.isRunning ? "active" : ""}" data-action="toggle-mirror">
            ${state.isRunning ? "投屏中" : "待机态"}
          </button>
          <button type="button" class="proto-pill-btn" data-action="toggle-theme">
            ${state.theme === "dark" ? `${ICONS.sun}<span>浅色</span>` : `${ICONS.moon}<span>深色</span>`}
          </button>
        </div>
      </div>

      <div class="proto-rationale">
        <div><strong>${scheme.name}：</strong>${scheme.rationale}</div>
        <div class="proto-diff-chips">
          ${scheme.chips.map((c) => `<span class="proto-diff-chip">${c}</span>`).join("")}
        </div>
      </div>

      <div class="mac-window" data-screen-label="方案 ${scheme.id}">
        <div class="mac-titlebar">
          <div class="titlebar-left">
            <div class="traffic-lights">
              <span class="tl-dot tl-close"></span>
              <span class="tl-dot tl-min"></span>
              <span class="tl-dot tl-max"></span>
            </div>
            <span class="window-title">MetalCast 控制中心</span>
          </div>
          <div class="titlebar-right">
            ${
              state.scheme === "A"
                ? `<button type="button" class="title-icon-btn ${state.drawerOpen ? "active" : ""}" data-action="toggle-drawer">
                    ${ICONS.sliders}
                    <span>进阶偏好</span>
                    ${advCount > 0 ? `<span class="count-badge">${advCount}</span>` : ""}
                  </button>`
                : ""
            }
            <button type="button" class="title-icon-btn ${state.shortcutsOpen ? "active" : ""}" data-action="open-shortcuts" title="快捷键速查 (?)">
              ${ICONS.help}
              <span>快捷键</span>
            </button>
            <div class="status-pill ${state.isRunning ? "live" : ""}">
              <span class="status-dot"></span>
              <span>${state.isRunning ? "投屏中" : "待机"}</span>
            </div>
          </div>
        </div>

        <div class="window-body">
          ${renderSidebar()}
          <main class="workspace">
            ${workspaceContent}
          </main>
          ${renderDrawer()}
          ${renderShortcutsModal()}
          ${state.toast ? `<div class="toast">${state.toast}</div>` : ""}
        </div>

        <div class="mac-footer">
          <div class="footer-left">
            <span class="status-dot" style="color:${state.isRunning ? "var(--success)" : "var(--text-tertiary)"};background:currentColor;"></span>
            <span>${footerStatus}</span>
          </div>
          <div class="footer-right">已接入 ${DEVICES.length} 台 · 附近无线 0 台</div>
        </div>
      </div>
    `;
  }

  root.addEventListener("click", (e) => {
    const schemeBtn = e.target.closest("[data-scheme]");
    if (schemeBtn) {
      state.scheme = schemeBtn.getAttribute("data-scheme");
      state.drawerOpen = false;
      render();
      return;
    }

    const deviceBtn = e.target.closest("[data-device]");
    if (deviceBtn) {
      state.selectedDeviceId = deviceBtn.getAttribute("data-device");
      render();
      return;
    }

    const navBtn = e.target.closest("[data-nav]");
    if (navBtn) {
      state.navSection = navBtn.getAttribute("data-nav");
      render();
      return;
    }

    const segBtn = e.target.closest("[data-seg-key]");
    if (segBtn) {
      const key = segBtn.getAttribute("data-seg-key");
      const val = segBtn.getAttribute("data-seg-val");
      state[key] = val;
      render();
      return;
    }

    const toggleBtn = e.target.closest("[data-toggle]");
    if (toggleBtn) {
      const key = toggleBtn.getAttribute("data-toggle");
      state[key] = !state[key];
      render();
      return;
    }

    const kmBtn = e.target.closest("[data-keymap]");
    if (kmBtn) {
      state.keyMapId = kmBtn.getAttribute("data-keymap");
      render();
      return;
    }

    const accBtn = e.target.closest("[data-accordion]");
    if (accBtn) {
      const key = accBtn.getAttribute("data-accordion");
      state.accordions[key] = !state.accordions[key];
      render();
      return;
    }

    const actionEl = e.target.closest("[data-action]");
    if (!actionEl) return;
    const action = actionEl.getAttribute("data-action");
    switch (action) {
      case "toggle-theme":
        state.theme = state.theme === "dark" ? "light" : "dark";
        render();
        break;
      case "toggle-mirror":
        state.isRunning = !state.isRunning;
        showToast(state.isRunning ? `已开启 ${selectedDevice().name} 原生投屏` : "已停止投屏会话");
        break;
      case "toggle-drawer":
        state.drawerOpen = !state.drawerOpen;
        render();
        break;
      case "close-drawer":
        state.drawerOpen = false;
        render();
        break;
      case "open-shortcuts":
        state.shortcutsOpen = true;
        render();
        break;
      case "close-shortcuts":
        state.shortcutsOpen = false;
        render();
        break;
      case "pick-shot-dir":
        state.screenshotCustomDir = true;
        showToast("已选择截图目录：~/Pictures/MetalCast");
        break;
      case "reset-shot-dir":
        state.screenshotCustomDir = false;
        showToast("已恢复默认桌面截图目录");
        break;
      case "switch-wifi":
        showToast("模拟：正在为 Pixel 8 Pro 切换 Wi-Fi 无线投屏…");
        break;
      case "open-files":
        showToast(`模拟：打开 ${selectedDevice().name} 手机文件管理器`);
        break;
      case "open-keymap-dir":
        showToast("模拟：打开 ~/Library/Application Support/MetalCast/keymap");
        break;
      case "add-wifi":
        showToast("模拟：打开无线连接与配对弹窗");
        break;
      case "scan-devices":
        showToast("已刷新本地与 mDNS 设备列表");
        break;
      default:
        break;
    }
  });

  root.addEventListener("input", (e) => {
    const range = e.target.closest("[data-range]");
    if (!range) return;
    const key = range.getAttribute("data-range");
    const val = Number(range.value);
    state[key] = val;
    const textEl = root.querySelector("[data-volume-text]");
    if (textEl) textEl.textContent = val + "%";
  });

  root.addEventListener("change", (e) => {
    if (e.target.closest("[data-range]")) {
      render();
    }
  });

  window.addEventListener("keydown", (e) => {
    if (e.key === "Escape") {
      if (state.shortcutsOpen) {
        state.shortcutsOpen = false;
        render();
      } else if (state.drawerOpen) {
        state.drawerOpen = false;
        render();
      }
    } else if (e.key === "?" || (e.metaKey && e.key === "/")) {
      e.preventDefault();
      state.shortcutsOpen = !state.shortcutsOpen;
      render();
    }
  });

  render();
})();
