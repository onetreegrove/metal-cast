import * as THREE from 'three';

/**
 * Draws a rounded rectangle path on a 2D canvas context.
 */
function roundRectPath(ctx, x, y, w, h, r) {
  const radius = Math.min(r, w / 2, h / 2);
  ctx.beginPath();
  ctx.moveTo(x + radius, y);
  ctx.arcTo(x + w, y, x + w, y + h, radius);
  ctx.arcTo(x + w, y + h, x, y + h, radius);
  ctx.arcTo(x, y + h, x, y, radius);
  ctx.arcTo(x, y, x + w, y, radius);
  ctx.closePath();
}

/**
 * Creates a live, synchronized CanvasTexture representing an Android 15 screen
 * being mirrored through MetalCast's zero-copy VideoToolbox + Metal pipeline.
 */
export function createAndroidScreenTexture({
  deviceLabel = 'Pixel 9 Pro · USB-C',
  accentColor = '#6bb4ff',
  secondaryColor = '#4ade80',
  badgeText = '60 FPS · NV12',
} = {}) {
  const width = 512;
  const height = 1024;
  const canvas = document.createElement('canvas');
  canvas.width = width;
  canvas.height = height;
  const ctx = canvas.getContext('2d');

  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  texture.anisotropy = 8;

  const ripples = [];

  function triggerRipple(u = 0.5, v = 0.52, color = accentColor) {
    ripples.push({
      x: u * width,
      y: (1 - v) * height,
      age: 0,
      color,
    });
    if (ripples.length > 8) ripples.shift();
  }

  const appCards = [
    { name: '相机', glyph: '◉', c1: '#1d4ed8', c2: '#38bdf8' },
    { name: '图库', glyph: '◫', c1: '#7c3aed', c2: '#c084fc' },
    { name: '地图', glyph: '◈', c1: '#059669', c2: '#34d399' },
    { name: '终端', glyph: '⌘', c1: '#334155', c2: '#94a3b8' },
    { name: '音乐', glyph: '♪', c1: '#be123c', c2: '#fb7185' },
    { name: '日历', glyph: '◰', c1: '#d97706', c2: '#fbbf24' },
    { name: '文件', glyph: '▤', c1: '#0284c7', c2: '#67e8f9' },
    { name: '分身', glyph: '⧉', c1: '#4f46e5', c2: '#818cf8' },
  ];

  function render(time, dt, mode = 'workbench') {
    // Base obsidian wallpaper gradient
    const bg = ctx.createLinearGradient(0, 0, width, height);
    bg.addColorStop(0, '#0d1322');
    bg.addColorStop(0.42, '#131d33');
    bg.addColorStop(1, '#090d16');
    ctx.fillStyle = bg;
    ctx.fillRect(0, 0, width, height);

    // Subtle animated ambient aurora blobs inside screen
    const ox1 = width * (0.28 + Math.sin(time * 0.65) * 0.14);
    const oy1 = height * (0.24 + Math.cos(time * 0.5) * 0.08);
    const glow1 = ctx.createRadialGradient(ox1, oy1, 10, ox1, oy1, 290);
    glow1.addColorStop(0, 'rgba(107, 180, 255, 0.34)');
    glow1.addColorStop(1, 'rgba(107, 180, 255, 0)');
    ctx.fillStyle = glow1;
    ctx.fillRect(0, 0, width, height);

    const ox2 = width * (0.76 + Math.cos(time * 0.55) * 0.12);
    const oy2 = height * (0.68 + Math.sin(time * 0.45) * 0.09);
    const glow2 = ctx.createRadialGradient(ox2, oy2, 10, ox2, oy2, 260);
    glow2.addColorStop(0, 'rgba(74, 222, 128, 0.22)');
    glow2.addColorStop(1, 'rgba(74, 222, 128, 0)');
    ctx.fillStyle = glow2;
    ctx.fillRect(0, 0, width, height);

    // Status bar
    ctx.fillStyle = 'rgba(243, 245, 249, 0.92)';
    ctx.font = '600 22px -apple-system, BlinkMacSystemFont, sans-serif';
    ctx.textAlign = 'left';
    ctx.fillText('09:50', 36, 56);

    // Front camera cutout pill
    roundRectPath(ctx, width / 2 - 22, 32, 44, 28, 14);
    ctx.fillStyle = '#06080d';
    ctx.fill();

    // Signal + Battery
    ctx.textAlign = 'right';
    ctx.fillStyle = secondaryColor;
    ctx.font = '600 18px ui-monospace, SFMono-Regular, monospace';
    ctx.fillText('5G  98%', width - 34, 54);

    // Live Cast Telemetry Header Card
    roundRectPath(ctx, 28, 92, width - 56, 162, 28);
    ctx.fillStyle = 'rgba(18, 24, 38, 0.78)';
    ctx.fill();
    ctx.lineWidth = 1.5;
    ctx.strokeStyle = 'rgba(107, 180, 255, 0.28)';
    ctx.stroke();

    // Status pulse dot
    const pulse = 0.55 + 0.45 * Math.sin(time * 4.5);
    ctx.beginPath();
    ctx.arc(58, 130, 7, 0, Math.PI * 2);
    ctx.fillStyle = secondaryColor;
    ctx.fill();
    ctx.beginPath();
    ctx.arc(58, 130, 12 + pulse * 5, 0, Math.PI * 2);
    ctx.strokeStyle = `rgba(74, 222, 128, ${0.42 - pulse * 0.25})`;
    ctx.lineWidth = 2;
    ctx.stroke();

    ctx.textAlign = 'left';
    ctx.fillStyle = '#f3f5f9';
    ctx.font = '700 22px -apple-system, BlinkMacSystemFont, sans-serif';
    ctx.fillText('MetalCast 零拷贝推流中', 80, 137);

    ctx.fillStyle = 'rgba(178, 186, 201, 0.9)';
    ctx.font = '500 17px ui-monospace, SFMono-Regular, monospace';
    ctx.fillText(deviceLabel, 54, 174);

    // Pill badge
    roundRectPath(ctx, 52, 196, 210, 36, 18);
    ctx.fillStyle = 'rgba(11, 116, 229, 0.24)';
    ctx.fill();
    ctx.strokeStyle = 'rgba(107, 180, 255, 0.45)';
    ctx.lineWidth = 1;
    ctx.stroke();
    ctx.fillStyle = '#8ec5ff';
    ctx.font = '600 16px ui-monospace, SFMono-Regular, monospace';
    ctx.fillText(badgeText, 70, 220);

    // Mode pill on right
    const modeLabelMap = {
      workbench: 'WORKBENCH',
      compact: 'COMPACT',
      immersive: 'IMMERSIVE',
      sync: 'GROUP SYNC',
    };
    roundRectPath(ctx, width - 178, 196, 126, 36, 18);
    ctx.fillStyle = mode === 'sync' ? 'rgba(255, 179, 64, 0.22)' : 'rgba(74, 222, 128, 0.16)';
    ctx.fill();
    ctx.fillStyle = mode === 'sync' ? '#ffb340' : '#4ade80';
    ctx.textAlign = 'center';
    ctx.font = '700 14px ui-monospace, SFMono-Regular, monospace';
    ctx.fillText(modeLabelMap[mode] || 'METAL', width - 115, 220);

    // Live NV12 -> Metal Frame Latency Waveform Card
    roundRectPath(ctx, 28, 278, width - 56, 218, 28);
    ctx.fillStyle = 'rgba(16, 20, 32, 0.72)';
    ctx.fill();
    ctx.strokeStyle = 'rgba(255, 255, 255, 0.09)';
    ctx.lineWidth = 1.5;
    ctx.stroke();

    ctx.textAlign = 'left';
    ctx.fillStyle = 'rgba(178, 186, 201, 0.85)';
    ctx.font = '600 17px -apple-system, BlinkMacSystemFont, sans-serif';
    ctx.fillText('VideoToolbox → Metal 画面传输', 54, 318);

    ctx.textAlign = 'right';
    ctx.fillStyle = '#6bb4ff';
    ctx.font = '700 22px ui-monospace, SFMono-Regular, monospace';
    ctx.fillText('示意', width - 52, 318);

    // Grid lines
    ctx.strokeStyle = 'rgba(255, 255, 255, 0.06)';
    ctx.lineWidth = 1;
    for (let i = 0; i < 4; i += 1) {
      const gy = 348 + i * 34;
      ctx.beginPath();
      ctx.moveTo(52, gy);
      ctx.lineTo(width - 52, gy);
      ctx.stroke();
    }

    // Animated waveform
    ctx.beginPath();
    const startX = 52;
    const endX = width - 52;
    const baseY = 428;
    for (let x = startX; x <= endX; x += 6) {
      const norm = (x - startX) / (endX - startX);
      const wave =
        Math.sin(norm * 10 - time * 3.8) * 16 +
        Math.cos(norm * 21 - time * 2.2) * 7 +
        Math.sin(norm * 4.5 + time * 1.4) * 9;
      const y = baseY - 20 + wave;
      if (x === startX) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    }
    ctx.strokeStyle = accentColor;
    ctx.lineWidth = 3.5;
    ctx.stroke();

    // Waveform area fill
    ctx.lineTo(endX, 466);
    ctx.lineTo(startX, 466);
    ctx.closePath();
    const waveGrad = ctx.createLinearGradient(0, 350, 0, 470);
    waveGrad.addColorStop(0, 'rgba(107, 180, 255, 0.34)');
    waveGrad.addColorStop(1, 'rgba(107, 180, 255, 0.0)');
    ctx.fillStyle = waveGrad;
    ctx.fill();

    // App Icon Grid (4x2) — Pinned Quick Launch representation
    ctx.textAlign = 'left';
    ctx.fillStyle = 'rgba(178, 186, 201, 0.78)';
    ctx.font = '600 17px -apple-system, BlinkMacSystemFont, sans-serif';
    ctx.fillText('置顶常用 · ⌘K 快速启动', 34, 540);

    const cols = 4;
    const iconSize = 86;
    const gapX = 28;
    const gapY = 38;
    const gridStartX = (width - (cols * iconSize + (cols - 1) * gapX)) / 2;
    const gridStartY = 564;

    appCards.forEach((app, idx) => {
      const col = idx % cols;
      const row = Math.floor(idx / cols);
      const x = gridStartX + col * (iconSize + gapX);
      const y = gridStartY + row * (iconSize + gapY + 14);
      const bob = Math.sin(time * 2 + idx * 0.7) * 2.5;

      roundRectPath(ctx, x, y + bob, iconSize, iconSize, 22);
      const g = ctx.createLinearGradient(x, y, x + iconSize, y + iconSize);
      g.addColorStop(0, app.c1);
      g.addColorStop(1, app.c2);
      ctx.fillStyle = g;
      ctx.fill();

      ctx.strokeStyle = 'rgba(255,255,255,0.22)';
      ctx.lineWidth = 1.5;
      ctx.stroke();

      ctx.fillStyle = '#ffffff';
      ctx.font = '700 34px -apple-system, BlinkMacSystemFont, sans-serif';
      ctx.textAlign = 'center';
      ctx.fillText(app.glyph, x + iconSize / 2, y + bob + 54);

      ctx.fillStyle = 'rgba(226, 232, 240, 0.88)';
      ctx.font = '500 16px -apple-system, BlinkMacSystemFont, sans-serif';
      ctx.fillText(app.name, x + iconSize / 2, y + iconSize + 24);
    });

    // Bottom Dock Bar
    roundRectPath(ctx, 32, height - 138, width - 64, 86, 30);
    ctx.fillStyle = 'rgba(255, 255, 255, 0.08)';
    ctx.fill();
    ctx.strokeStyle = 'rgba(255, 255, 255, 0.14)';
    ctx.lineWidth = 1.2;
    ctx.stroke();

    const dockLabels = ['◁', '○', '▢', '⌘S'];
    dockLabels.forEach((label, i) => {
      const cx = 94 + i * 108;
      const cy = height - 95;
      ctx.fillStyle = i === 3 ? accentColor : 'rgba(243, 245, 249, 0.86)';
      ctx.font = '600 24px ui-monospace, SFMono-Regular, monospace';
      ctx.textAlign = 'center';
      ctx.fillText(label, cx, cy + 8);
    });

    // Home gesture pill
    roundRectPath(ctx, width / 2 - 74, height - 28, 148, 8, 4);
    ctx.fillStyle = 'rgba(243, 245, 249, 0.45)';
    ctx.fill();

    // Subtle BT.709 Metal scan shimmer
    const scanY = ((time * 180) % (height + 240)) - 120;
    const scanGrad = ctx.createLinearGradient(0, scanY - 70, 0, scanY + 70);
    scanGrad.addColorStop(0, 'rgba(107, 180, 255, 0)');
    scanGrad.addColorStop(0.5, 'rgba(107, 180, 255, 0.09)');
    scanGrad.addColorStop(1, 'rgba(107, 180, 255, 0)');
    ctx.fillStyle = scanGrad;
    ctx.fillRect(0, scanY - 70, width, 140);

    // Interactive touch / sync ripples
    for (let i = ripples.length - 1; i >= 0; i -= 1) {
      const r = ripples[i];
      r.age += dt;
      if (r.age > 1.15) {
        ripples.splice(i, 1);
        continue;
      }
      const p = r.age / 1.15;
      const radius = 14 + p * 120;
      const alpha = (1 - p) * 0.85;

      ctx.beginPath();
      ctx.arc(r.x, r.y, radius, 0, Math.PI * 2);
      ctx.strokeStyle = r.color;
      ctx.globalAlpha = alpha;
      ctx.lineWidth = 4 * (1 - p) + 1;
      ctx.stroke();

      ctx.beginPath();
      ctx.arc(r.x, r.y, 8 * (1 - p * 0.5), 0, Math.PI * 2);
      ctx.fillStyle = r.color;
      ctx.fill();
      ctx.globalAlpha = 1;
    }

    texture.needsUpdate = true;
  }

  // Initial static render so it looks great even before first animation frame
  render(0.4, 0.016, 'workbench');

  return { texture, render, triggerRipple };
}

/**
 * Creates a crisp CanvasTexture for the macOS MetalCast Workbench 5-Tab Inspector panel.
 */
export function createInspectorTexture() {
  const width = 460;
  const height = 960;
  const canvas = document.createElement('canvas');
  canvas.width = width;
  canvas.height = height;
  const ctx = canvas.getContext('2d');

  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  texture.anisotropy = 8;

  function render(time) {
    // Obsidian titanium panel surface (matches MCTheme dark)
    ctx.fillStyle = '#14161d';
    ctx.fillRect(0, 0, width, height);

    // Subtle right-edge highlight
    ctx.strokeStyle = 'rgba(255, 255, 255, 0.08)';
    ctx.lineWidth = 2;
    ctx.strokeRect(1, 1, width - 2, height - 2);

    // Top 5-tab bar
    const tabs = ['控制', '多任务', '应用', '文件', '设置'];
    const tabW = (width - 36) / tabs.length;
    roundRectPath(ctx, 18, 22, width - 36, 48, 12);
    ctx.fillStyle = '#1c1f29';
    ctx.fill();

    tabs.forEach((label, idx) => {
      const tx = 22 + idx * tabW;
      if (idx === 0) {
        roundRectPath(ctx, tx, 26, tabW - 8, 40, 9);
        ctx.fillStyle = '#0b74e5';
        ctx.fill();
      }
      ctx.fillStyle = idx === 0 ? '#ffffff' : '#9ca7bb';
      ctx.font = '600 16px -apple-system, BlinkMacSystemFont, sans-serif';
      ctx.textAlign = 'center';
      ctx.fillText(label, tx + (tabW - 8) / 2, 52);
    });

    // Section 1: Quick Hardware Controls
    ctx.textAlign = 'left';
    ctx.fillStyle = '#8a94a8';
    ctx.font = '600 15px -apple-system, BlinkMacSystemFont, sans-serif';
    ctx.fillText('设备快捷控制', 24, 108);

    const actions = [
      ['返回 ⌘B', '主屏幕 ⌘H'],
      ['物理息屏 ⌘⇧P', '旋转画面 ⌘R'],
      ['原画截图 ⌘⇧S', 'MP4 录屏 ⌘⇧E'],
    ];

    actions.forEach((pair, r) => {
      pair.forEach((title, c) => {
        const bx = 24 + c * 212;
        const by = 124 + r * 66;
        roundRectPath(ctx, bx, by, 198, 52, 12);
        ctx.fillStyle = r === 2 && c === 1 ? 'rgba(255, 107, 99, 0.16)' : '#222631';
        ctx.fill();
        ctx.strokeStyle =
          r === 2 && c === 1 ? 'rgba(255, 107, 99, 0.42)' : 'rgba(255, 255, 255, 0.08)';
        ctx.lineWidth = 1.2;
        ctx.stroke();

        ctx.fillStyle = r === 2 && c === 1 ? '#ff8b85' : '#f3f5f9';
        ctx.font = '600 16px -apple-system, BlinkMacSystemFont, sans-serif';
        ctx.textAlign = 'center';
        ctx.fillText(title, bx + 99, by + 32);
      });
    });

    // Section 2: Six-stage Pipeline Telemetry
    ctx.textAlign = 'left';
    ctx.fillStyle = '#8a94a8';
    ctx.font = '600 15px -apple-system, BlinkMacSystemFont, sans-serif';
    ctx.fillText('六阶段实时诊断', 24, 356);

    roundRectPath(ctx, 24, 372, width - 48, 304, 16);
    ctx.fillStyle = '#1c1f29';
    ctx.fill();
    ctx.strokeStyle = 'rgba(255, 255, 255, 0.08)';
    ctx.lineWidth = 1.2;
    ctx.stroke();

    const stages = [
      ['01  ADB 传输通道', 'USB 3.2'],
      ['02  Android 用户空间', 'User 0 · 已授权'],
      ['03  目标编码屏幕', 'H.265 · 60fps'],
      ['04  VideoToolbox 硬解', 'NV12'],
      ['05  Metal 0-Copy 呈现', 'BT.709'],
      ['06  控制与剪贴板通道', '焦点已锁定'],
    ];

    stages.forEach(([name, metric], idx) => {
      const sy = 412 + idx * 45;
      const glow = 0.65 + 0.35 * Math.sin(time * 3 - idx * 0.6);

      ctx.beginPath();
      ctx.arc(46, sy - 5, 5, 0, Math.PI * 2);
      ctx.fillStyle = `rgba(74, 222, 128, ${glow})`;
      ctx.fill();

      ctx.textAlign = 'left';
      ctx.fillStyle = '#e2e8f0';
      ctx.font = '500 15px -apple-system, BlinkMacSystemFont, sans-serif';
      ctx.fillText(name, 64, sy);

      ctx.textAlign = 'right';
      ctx.fillStyle = '#6bb4ff';
      ctx.font = '600 14px ui-monospace, SFMono-Regular, monospace';
      ctx.fillText(metric, width - 42, sy);

      if (idx < stages.length - 1) {
        ctx.strokeStyle = 'rgba(255, 255, 255, 0.05)';
        ctx.beginPath();
        ctx.moveTo(42, sy + 16);
        ctx.lineTo(width - 42, sy + 16);
        ctx.stroke();
      }
    });

    // Section 3: Profile & Group Sync card
    roundRectPath(ctx, 24, 704, width - 48, 222, 16);
    ctx.fillStyle = '#222631';
    ctx.fill();
    ctx.strokeStyle = 'rgba(107, 180, 255, 0.25)';
    ctx.stroke();

    ctx.textAlign = 'left';
    ctx.fillStyle = '#f3f5f9';
    ctx.font = '700 18px -apple-system, BlinkMacSystemFont, sans-serif';
    ctx.fillText('投屏方案 · 原生极速 60fps', 46, 746);

    ctx.fillStyle = '#9ca7bb';
    ctx.font = '500 15px ui-monospace, SFMono-Regular, monospace';
    ctx.fillText('Bitrate: 8.0 Mbps · Opus 128kbps', 46, 778);
    ctx.fillText('Shader: Shaders.metal (BT.709)', 46, 806);
    ctx.fillText('Clipboard: Focus-Gated Bi-Dir', 46, 834);

    // Live bitrate progress bar
    roundRectPath(ctx, 46, 864, width - 92, 14, 7);
    ctx.fillStyle = '#14161d';
    ctx.fill();
    const fillW = (width - 92) * (0.72 + Math.sin(time * 1.9) * 0.12);
    roundRectPath(ctx, 46, 864, fillW, 14, 7);
    const barGrad = ctx.createLinearGradient(46, 0, width - 46, 0);
    barGrad.addColorStop(0, '#0b74e5');
    barGrad.addColorStop(1, '#4ade80');
    ctx.fillStyle = barGrad;
    ctx.fill();

    texture.needsUpdate = true;
  }

  render(0);
  return { texture, render };
}

/**
 * Creates a crisp CanvasTexture for the Compact Mode floating right-side dock.
 */
export function createCompactDockTexture() {
  const width = 128;
  const height = 768;
  const canvas = document.createElement('canvas');
  canvas.width = width;
  canvas.height = height;
  const ctx = canvas.getContext('2d');

  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  texture.anisotropy = 4;

  roundRectPath(ctx, 6, 6, width - 12, height - 12, 34);
  ctx.fillStyle = 'rgba(22, 26, 36, 0.94)';
  ctx.fill();
  ctx.strokeStyle = 'rgba(107, 180, 255, 0.35)';
  ctx.lineWidth = 3;
  ctx.stroke();

  const glyphs = ['◁', '○', '⌘S', '⏻', '↻', '◉', '⌘⇧E', '✦'];
  glyphs.forEach((g, idx) => {
    const cy = 78 + idx * 88;
    roundRectPath(ctx, 24, cy - 30, 80, 60, 18);
    ctx.fillStyle = idx === 6 ? 'rgba(255, 107, 99, 0.22)' : 'rgba(255, 255, 255, 0.06)';
    ctx.fill();

    ctx.fillStyle = idx === 6 ? '#ff8b85' : idx === 2 ? '#6bb4ff' : '#f3f5f9';
    ctx.font = '600 22px ui-monospace, SFMono-Regular, monospace';
    ctx.textAlign = 'center';
    ctx.fillText(g, width / 2, cy + 8);
  });

  texture.needsUpdate = true;
  return texture;
}
