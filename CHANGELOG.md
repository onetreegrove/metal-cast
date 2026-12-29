# MetalCast 更新日志

## 1.0.1 - 2026-12-29

### 改进与修复

- 减少中文输入时反复弹出的剪贴板提示。Android 12 及以上设备在可控投屏期间会尝试关闭当前用户所有应用的剪贴板访问提示，正常结束时恢复原设置。若意外断连后提示仍关闭，可在 Android 隐私设置中重新开启。
- 修复 APK 文件选择器与安装确认框冲突导致鼠标点击失效的问题。
- 将「USB 切换到无线」移至控制中心的设备列表，方便直接选择目标设备。
- 统一确认框和提示框的布局与样式。

### 下载与安装

支持 macOS 13 及以上的 Apple Silicon 和 Intel Mac。下载 Universal DMG 或 ZIP，使用同版本的 `SHA256SUMS.txt` 校验后，退出旧版并将 MetalCast 拖入「应用程序」。应用采用本地 ad-hoc 签名，未经 Apple 公证。首次打开请参考[安装说明](https://github.com/onetreegrove/metal-cast/blob/v1.0.1/docs/RELEASE.md)。

## 1.0.0 - 2026-12-25

MetalCast 首个正式版，支持 macOS 13 及以上的 Apple Silicon 和 Intel Mac。启动后点击菜单栏图标打开控制中心，选择已授权的 Android 设备即可投屏。

### 主要功能

- 通过 USB 或 Wi-Fi 连接多台设备，在工作台、精简和沉浸模式间切换。支持批量平铺窗口和无线断流重连。
- 支持键鼠映射、连点、宏录制和群控。群控默认关闭，可单独开启触控、滚动和导航键同步。
- 可截图、录制无声 MP4、传输文件、管理应用和工作资料。上传中断后可在清理账本中核对结果。
- 只读保护限制设备输入、应用安装与卸载、分身创建与删除。文件管理保持独立权限。剪贴板仅在投屏窗口获得焦点时自动同步。
- 在「偏好设置 → 关于与更新」查看版本和更新日志。默认每天检查正式版，可关闭自动检查或选择包含预发布版。

### 下载与安装

1. 下载下方的 Universal DMG 或 ZIP，以及同次发布的 `SHA256SUMS.txt`。用 `shasum -a 256` 核对安装包摘要。
2. 将 MetalCast 拖入「应用程序」。应用仅使用本地 ad-hoc 签名，未经 Apple 公证。首次打开可能被 macOS 拦截，请参考[首次打开说明](https://github.com/onetreegrove/metal-cast#首次打开-metalcast)。
3. 本次从 1.0.0 起编号。若曾使用同名旧包或更高版本号的早期构建，请先结束录屏与传输，退出旧应用，按[迁移说明](https://github.com/onetreegrove/metal-cast/blob/main/docs/RELEASE.md)备份后手动安装。请勿沿用旧校验文件。

### 已知限制

- 同一 Mac 用户请只运行一个 MetalCast 实例。多个进程同时使用上传账本可能丢失恢复记录，或将进行中的上传误标为待清理。请勿在运行中替换账本或备份。
- 本次在 Apple Silicon Mac 上验证。Intel Mac、macOS 13、物理 USB 转无线和两台 Android 真机联动尚未完成实机验收。
