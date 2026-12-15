# ⚡️ MetalCast

> **macOS 原生专享的极速 Android 投屏与控制工具**  
> 抛弃 Qt 与 FFmpeg 重型跨平台包袱，基于 **Swift + SwiftUI + AppKit + VideoToolbox + Metal** 全栈重构，打造专属于 Mac 生态的一等公民体验。

---

## ✨ 核心特性

- 📱 **多设备独立投屏**
  - 在控制中心依次选择每台已授权的 USB 或 Wi-Fi 设备，分别点击「开始投屏」。每台设备都有自己的窗口，支持单独操作、置顶、静音、旋转和运行宏。
  - 在设备列表查看连接状态，选中设备后查看实时帧率、码率和解码耗时。已在投屏的设备可「显示窗口」或「停止投屏」，也可从菜单栏分别管理。

- 🚀 **全硬件加速与零拷贝架构**
  - **Apple VideoToolbox 硬解**：将 Android H.264 / H.265 码流按完整视频帧组装并解码为原生 `CVPixelBuffer (NV12)`。
  - **Metal 0-Copy 极速渲染**：借助 `CVMetalTextureCache` 实现统一内存零拷贝映射，搭配定制 BT.709 MSL 矩阵着色器，CPU 占用极低（~3%-5%），端到端延迟低至 **~35ms**。
- 🖥️ **100% 纯净视窗与独立停靠栏**
  - 操作栏完全移出手机投屏显示区，绝不遮挡游戏技能、背包或底部导航。
  - **支持右侧独立停靠栏与底部独立停靠栏**一键平滑切换（点击 `⇄` 按钮）。
  - 支持 **`Cmd + T`** 随时一键折叠/唤出侧边栏，享受全面沉浸体验。
- 📱 **物理息屏控制（省电降温）**
  - 投屏期间一键熄灭手机物理屏幕（🌙），Mac 端画面与操作保持畅通，大幅减少手机发热与功耗。
- 📋 **双向剪贴板实时无感同步**
  - 启用后，Mac 与手机可自动同步文本。关闭时，手机端同时关闭自动上送。
- 📦 **拖拽安装与文件推流**
  - 直接拖拽 `.apk` 安装包进视窗，ADB 自动静默安装并实时提示结果。
  - 拖入普通文件后会打开文件管理器，遇到同名文件可选择跳过或保留两份。默认上传到 `/sdcard/Download/`。
- ⌨️ **丰富原生快捷键与触控手势**
  - 支持 Mac 触控板双指平滑无级滚动。
  - 鼠标右键默认触发 Android `返回 (Back)`。
  - 键盘快捷键全面对齐 macOS 肌肉记忆。

---

## ⌨️ 常用快捷键速查

| 快捷键 | 功能说明 |
| :--- | :--- |
| `Cmd + B` / `Esc` / `鼠标右键` | **返回键 (Back)** |
| `Cmd + H` | **回到桌面 (Home)** |
| `Cmd + S` | **多任务后台 (Recents)** |
| `Cmd + V` | 将 Mac 剪贴板文本粘贴到当前可控投屏窗口 |
| `Cmd + T` | **收起 / 展开独立操作工具栏** |
| `Cmd + Shift + P` | **熄灭 / 点亮手机物理屏幕** |
| `Cmd + Shift + S` | **纯净高清截图**（仅截取手机画面并写入剪贴板及桌面） |
| `Cmd + Shift + A` | 在投屏窗口开始 / 停止当前连点任务或宏回放 |
| `Cmd + Shift + R` | 在投屏窗口开始 / 结束宏录制 |
| `Cmd + ↑` / `Cmd + ↓` | **音量增加 / 音量减小** |

---

## 多窗口使用说明

- 控制中心选中哪台设备，就编辑哪台的设置。键盘和快捷键跟随投屏窗口焦点，拖放只发给接收文件的窗口。关闭一个窗口或单台设备掉线时，其他设备继续投屏。断线后需要重新开始投屏，宏不会自动重启。
- 画质、音量、只读模式、键位方案和窗口布局按 ADB 序列号保存。新设备继承原有默认偏好。无线地址或连接方式变化时可能使用另一份设置。截图目录、脚本库和键位预设库共享。
- 第二个及后续窗口默认在 Mac 本地静音，点击工具栏扬声器可单独解除。希望降低负载时，可在开始投屏前将次要设备设为 720P、30 fps、8 Mbps，并关闭该设备的音频转发。
- 同一台手机可能同时出现在 USB 和 Wi-Fi 列表中。请只使用其中一条连接。通过「一键切无线」切换时，如该设备正在投屏，确认停止后再切换。
- 实现与验证细节见[多设备独立投屏方案](docs/MULTI_DEVICE_MIRRORING_PLAN.md)。

## 只读与剪贴板

单窗口保留双向自动同步。多窗口同时运行时，仅有焦点、允许控制且开启同步的投屏窗口与 Mac 自动交换文本。焦点切换不补发已有内容。从其他应用复制后，可在目标投屏窗口按 `Cmd + V` 明确粘贴。

只读投屏只接收画面和已选音频，禁用触控、按键、宏、剪贴板同步及投屏窗口的文件和 APK 拖放。单独打开的手机文件管理器仍可使用。运行中切换只读或自动同步时，确认后将只停止该设备的投屏及录制，重新投屏后使用新设置。取消会保留当前会话。

## 连点器与宏录制

在可控制的投屏窗口点击工具栏的**手指轻点**按钮。选择「连点 → 添加步骤」，在手机画面上取点（拖动为滑动），或添加等待、按键、文本。可拖动排序、修改按压时长，在「运行参数」设置轮数、定时时刻、倍速或停止条件。脚本可保存到脚本库，也可导入、导出 JSON。

「录制」记录手动操作；键位映射和文本均需单独勾选。启用文本录制后，输入内容会以明文保存在脚本中；回放粘贴会覆盖手机剪贴板，不会自动恢复。脚本库位置：`~/Library/Application Support/MetalCast/autoclick/`。

定时倒计时期间按暂停，到点后也不会输入。继续时如果已经错过原定时刻，任务会立即启动。脚本文件最多 32 MiB，单轮最多 10 万个事件，录制文本按 JSON 转义后计入 8 MiB 限额。

窗口最小化或失焦时回放继续，可从 Mac 菜单栏的 MetalCast 图标停止。方向改变会暂停回放，恢复原方向后可继续；断线、关窗或 Mac 睡眠时停止。默认最长运行 4 小时。状态条统计本机发送的按下次数，不代表手机已执行的次数。

## 📂 源码模块结构

```text
metal-cast/
├── Package.swift               # Swift Package 模块定义文件
├── build_app.sh                # Release 原生应用一键打包脚本
├── Resources/                  # 内置通用架构二进制依赖
│   ├── adb                     # Universal adb (x86_64 + arm64)
│   └── scrcpy-server           # scrcpy 协议服务端 JAR
├── Sources/
│   ├── MetalCastCore/          # 核心通信协议、ADB 进程与二进制消息编解码
│   │   ├── ADB/                # ADB 进程派生与多设备扫描管理
│   │   ├── Network/            # Network.framework TCP 会话与包头切分
│   │   └── Protocol/           # scrcpy 控制指令与状态事件序列化
│   ├── MetalCastMedia/         # 0-Copy 音视频解码与渲染流水线
│   │   ├── Parser/             # Annex-B NALU 切分与 SPS/PPS 动态重构
│   │   ├── Decoder/            # VideoToolbox 硬解会话管理
│   │   ├── Render/             # Metal MTKView 与 CVMetalTextureCache 渲染器
│   │   └── Shaders.metal       # NV12 ➔ sRGB BT.709 Metal 片段着色器
│   ├── MetalCastCLI/           # 命令行极速验证与网络帧率统计工具
│   └── MetalCastApp/           # 完整 macOS App 交互与图形窗口
│       ├── DashboardView.swift # 控制中心主面板 (SwiftUI)
│       ├── MirrorWindowController.swift # 独立视窗与动态比例保持
│       ├── MirrorMTKView.swift # 手机视窗与手势拖拽注入
│       ├── CapsuleToolbarView.swift # 独立停靠操作侧边栏 (DockToolbar)
│       ├── ClipboardManager.swift # 双向剪贴板无感同步监控器
│       ├── MirrorSession.swift  # 单路投屏、媒体、控制及资源清理
│       └── SessionManager.swift # 设备发现与多窗口会话管理
└── docs/
    ├── ARCHITECTURE_AND_PLAN.md # 深度架构设计与各阶段落地演进计划
    └── prototype/               # 原型交互演示 (HTML 可交互预览)
```

---

## 🛠️ 构建与运行指南

### 环境要求
- **操作系统**：macOS 13.0 (Ventura) 及以上
- **处理器架构**：Apple Silicon (M1/M2/M3/M4) 或 Intel Mac
- **构建工具**：Xcode 14.0+ / Swift 5.9+

### 1. 一键编译并打包 Release 应用（推荐）
```bash
./build_app.sh
```
编译成功后，将在 `output/` 目录下生成独立的 **`MetalCast.app`**。你可以直接运行：
```bash
open output/MetalCast.app
```
也可以直接将 `MetalCast.app` 拖入 `/Applications` 应用程序目录中日常使用。

### 2. 命令行快速烟测与流诊断
```bash
swift run metalcast-cli
```

该命令会向第一台可用的 Android 设备推送并启动服务，只采集视频，关闭音频、控制和剪贴板。首帧等待上限为 12 秒，收到后再采样 6 秒。无设备、未收到首帧、采样期无新增画面、服务异常退出或连接中断均返回非零退出码。

只验证已打包应用的 Metal 初始化可运行以下命令，不会启动 ADB。

```bash
output/MetalCast.app/Contents/MacOS/MetalCast --check-renderer
```

### 3. 开发环境即时运行
```bash
swift run MetalCast
```

---

## 🗺️ 后续路线图 (Roadmap)

- [x] **M1**: 架构脚手架与 ADB 进程管理、scrcpy 协议打通
- [x] **M2**: Annex-B 语法分析与 VideoToolbox + Metal NV12 零拷贝硬解渲染
- [x] **M3**: macOS 原生交互上屏与右侧独立停靠工具栏
- [x] **M4**: 双向剪贴板同步、文件/APK拖拽静默安装、物理息屏控制
- [ ] **M5**: FPS 射击游戏按键映射宏与鼠标锁定视角控制 (`CGEventTap` + `CGWarpMouseCursorPosition`)
- [x] **M6** 多设备独立投屏与多窗口控制
- [ ] 后续规划包括多设备群控与无线 Wi-Fi 自动保活发现

---

## 📄 开源许可

本项目遵循 MIT 开源协议。
