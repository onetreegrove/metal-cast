export const PIPELINE_STAGES = [
  {
    badge: 'STAGE 01 · MetalCastCore/ADB',
    title: 'ADB 传输通道与多模接入',
    desc: '支持 USB 直连、mDNS 局域网自动发现、Android 11+ 六位配对码、USB 一键切无线与远程 MuMu 端口。Android 10+ 无线真机自动启用专用自适应服务端，按帧回执动态调节 30→60 fps 与 3→8 Mbps，断线支持退避重连。',
    specs: [
      ['协议封装', 'Scrcpy TCP + 无线帧回执'],
      ['断线恢复', '1 / 2 / 4 / 8 / 16 / 30s 退避重连'],
      ['核心源码', 'Sources/MetalCastCore/ADB'],
    ],
  },
  {
    badge: 'STAGE 02 · Android User Space',
    title: 'Android 用户空间与分身路由',
    desc: '精准识别个人空间、工作资料（Work Profile）与 MuMu 分身用户 ID。恢复连接或拖入 APK 安装前严格核对设备硬件序列号与目标 Android 用户，防止跨空间误装或误操。',
    specs: [
      ['分身辅助', 'MetalCastHelper.apk（零联网权限）'],
      ['多屏协同', '支持 MuMu 独立应用屏自动跟随'],
      ['安全保护', '只读模式下自动拦截安装与分身修改'],
    ],
  },
  {
    badge: 'STAGE 03 · Annex-B Bitstream',
    title: '目标屏幕采集与 H.265 / H.264 编码',
    desc: '自动探测设备可用硬件编码器：支持 H.265 优先启用，缺失或首帧启动失败时自动保留分辨率、帧率与码率以 H.264 重试一次。同时为零重编码 MP4 录屏提供原始码流。',
    specs: [
      ['码流解析', '纯 Swift Annex-B NALU 解析器'],
      ['编码回退', 'H.265 失败自动无感切换 H.264'],
      ['核心源码', 'Sources/MetalCastMedia/Parser'],
    ],
  },
  {
    badge: 'STAGE 04 · VideoToolbox',
    title: 'Apple VideoToolbox 原生硬件解码',
    desc: '直接调用 macOS VideoToolbox 框架将 Annex-B 帧组装并硬解为统一内存中的 CVPixelBuffer (NV12)。',
    specs: [
      ['像素格式', '420YpCbCr8BiPlanar (NV12)'],
      ['解码引擎', 'VTDecompressionSession 硬件加速'],
      ['核心源码', 'Sources/MetalCastMedia/Decoder'],
    ],
  },
  {
    badge: 'STAGE 05 · Metal 0-Copy Render',
    title: 'Metal 零拷贝着色器直接渲染',
    desc: '通过 CVMetalTextureCache 将解码后的 NV12 统一内存缓冲区直接映射为 Metal Y/CbCr 纹理，无需 CPU 内存拷贝，经 Shaders.metal 的 BT.709 色彩矩阵一次渲染上屏。',
    specs: [
      ['纹理映射', 'CVMetalTextureCache 零拷贝直通'],
      ['色彩管线', 'Shaders.metal · NV12 → sRGB BT.709'],
      ['核心源码', 'Sources/MetalCastMedia/Render'],
    ],
  },
  {
    badge: 'STAGE 06 · Control & Opus Audio',
    title: '双向控制、焦点剪贴板与音频回传',
    desc: '毫秒级透传键鼠、中文 IME、手游映射与宏事件；仅对获焦可控窗口同步剪贴板并在 Android 12+ 临时静音访问提示；音频优先 128 kbps Opus 并支持硬件异常自动降级 PCM。',
    specs: [
      ['音频解码', 'Opus 128 kbps（自动兼容 PCM）'],
      ['同步群控', '支持按画面比例映射多机触控与导航'],
      ['核心源码', 'Sources/MetalCastCore/Protocol'],
    ],
  },
];

export const MOCK_APPS = [
  { name: '微信', pkg: 'com.tencent.mm', glyph: '微', tag: '置顶常用 · 主空间' },
  { name: '微信（工作分身）', pkg: 'com.tencent.mm · User 10', glyph: '分', tag: '工作资料 · 独立登录' },
  { name: '飞书', pkg: 'com.ss.android.lark', glyph: '飞', tag: '运行中 · 置顶' },
  { name: '高德地图', pkg: 'com.autonavi.minimap', glyph: '图', tag: '最近已停止' },
  { name: '哔哩哔哩', pkg: 'tv.danmaku.bili', glyph: 'B', tag: '运行中 · 置顶' },
  { name: '系统设置', pkg: 'com.android.settings', glyph: '设', tag: '系统应用' },
];

export const SHORTCUT_GROUPS = {
  window: [
    { keys: '⌘⇧F', label: '进入 / 退出沉浸无边框模式', detail: '切换圆角无边框沉浸窗，顶部悬浮条可收起为细线' },
    { keys: '⌘]', label: '切换工作台 / 精简模式', detail: '展开或收起右侧 5 标签设备管理面板，不断开投屏' },
    { keys: '⌘T', label: '显示 / 隐藏快捷工具栏', detail: '精简模式下快速显隐停靠在右侧或底部的工具栏' },
    { keys: '⌘S', label: '打开多任务抽屉', detail: '工作台切入多任务标签；沉浸模式下弹出无边框浮窗' },
    { keys: '⌘K', label: '打开全局快速启动浮窗', detail: '三种模式下随时搜索全部已安装应用与置顶常用' },
    { keys: '⌘B / Esc', label: '返回（Back）', detail: '发送 Android 返回事件（支持群控同步，右键可自定义）' },
    { keys: '⌘H', label: '主屏幕（Home）', detail: '一键返回手机桌面（MuMu 多屏支持返回模拟器桌面）' },
    { keys: '⌘R', label: '旋转手机屏幕', detail: '横竖屏切换，窗口按比例自动贴合并分别记忆尺寸' },
    { keys: '⌘⇧S', label: '原画级截图', detail: '仅截取纯净手机画面，按偏好复制剪贴板或保存 PNG' },
    { keys: '⌘⇧E', label: '零重编码 MP4 录屏', detail: '直接封装编码视频流为 MP4，默认存入截图录屏目录' },
    { keys: '⌘⇧P', label: '熄灭 / 点亮物理屏幕', detail: '投屏时关闭手机物理屏省电防烧屏（支持群控同步）' },
    { keys: '⌘V', label: '粘贴 Mac 剪贴板文本', detail: '将当前 Mac 剪贴板文本发送至获焦可控窗口' },
    { keys: '⌘↑ / ⌘↓', label: '增减手机音量', detail: '远程调节设备媒体音量（支持群控广播）' },
    { keys: '⌘⇧A', label: '启停连点 / 宏回放', detail: '启动或停止当前配置的连点器与触摸宏脚本' },
    { keys: '⌘⇧R', label: '开始 / 结束宏录制', detail: '录制真实手势轨迹，可单独勾选键位与文本录制' },
    { keys: '~', label: '锁定 / 释放鼠标视角', detail: '手游键鼠映射模式下快速锁定 FPS 视角或释放光标' },
  ],
  launcher: [
    { keys: '⌘/', label: '快捷键速查弹窗', detail: '在控制中心随时打开或关闭快捷键速查表' },
    { keys: '⌘,', label: '打开偏好设置', detail: '外观主题、投屏方案库、截图目录与历史配置清理' },
    { keys: '⌘F', label: '搜索投屏方案库', detail: '按方案名、描述或编码/窗口参数实时筛选方案' },
    { keys: '⌘S / ⌘Z', label: '保存 / 撤销设置草稿', detail: '在设备或方案编辑器中快速保存变更或撤销草稿' },
    { keys: '⌘R / ⌘A', label: '刷新目录 / 全选文件', detail: '在共享存储文件管理中刷新当前目录或全选操作项' },
  ],
};

export const STAGE_MODE_LABELS = {
  workbench: '工作台模式 · 展开 5 标签设备管理面板（拖拽可旋转 3D 视角）',
  compact: '精简模式 · 保留纯净标题栏与右侧悬浮快捷工具栏',
  immersive: '沉浸无边框 · 纯净玻璃画面与顶部可收起细线控制条',
  sync: '群控矩阵 · 主控窗口实时广播至多台 USB / Wi-Fi / MuMu 设备',
};
