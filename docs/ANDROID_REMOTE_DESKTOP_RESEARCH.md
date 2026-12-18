# MetalCast 能否给 Android 手机增加远程桌面

2026-12-17 · 基于 MetalCast `4f58436` 和内置 scrcpy-server 4.1 的可行性调研

**可行。建议先在 Mac 上提供一个可调尺寸的横屏窗口，让用户在同一块 Android 虚拟屏内打开、切换应用。** 例如手机主屏保持在地图，Mac 上打开浏览器，再切到文件管理器。应用仍在手机上运行，Mac 接收副屏画面，鼠标和键盘操作回传到该屏。要实现这种体验，可以沿用现有视频解码与控制通道。[scrcpy 4.1 虚拟屏说明](https://raw.githubusercontent.com/Genymobile/scrcpy/v4.1/doc/virtual-display.md) · [Android 多屏任务行为](https://developer.android.com/develop/adaptive-apps/guides/support-connected-displays)

## 哪些体验可以提供

| 用户想做的事 | 判断 | 边界 |
| --- | --- | --- |
| 关掉手机实体屏，在 Mac 接着操作手机上的页面 | 整机投屏已有，工具栏可切换物理屏电源 | 两端共享同一页面。熄灭面板与 Android 安全锁屏是两件事。[屏幕电源说明](https://raw.githubusercontent.com/Genymobile/scrcpy/v4.1/doc/device.md) |
| 手机和 Mac 分别用不同应用 | 已有应用投屏可以试，能扩展成共享一块副屏的桌面 | 同一用户仍共享应用数据和剪贴板。打开已在主屏运行的应用时，原任务可能被移动或复用。[Android 启动规则](https://developer.android.com/develop/adaptive-apps/guides/support-connected-displays) |
| 一个桌面里有任务栏，能并排、拖动和缩放多个应用 | 按设备检测后开放 | Android 16 QPR3 在部分机型上提供外接屏桌面。系统还要允许这块虚拟屏使用自由窗口。只出现桌面图标不足以证明支持。[Google 发布说明](https://android-developers.googleblog.com/2026/03/android-devices-extend-seamlessly-to.html) · [AOSP 桌面资格判断](https://source.android.com/docs/core/display/desktop-windowing) |
| 断线后回到原来的全部窗口 | 现有实现无法保证 | scrcpy 退出会销毁新建的屏。关闭销毁内容的选项会将任务移回主屏，存在隐私风险。原会话续接需让手机侧或就近主机独立维持显示会话。[虚拟屏生命周期](https://raw.githubusercontent.com/Genymobile/scrcpy/v4.1/doc/virtual-display.md) |
| 从外地连接留在家里的手机 | 可以另做网络接入 | 优先通过受控加密网络连接手机旁常在线、已获授权的主机。传统 `adb tcpip 5555` 传输未加密，不要将其暴露到公网。[ADB Wi-Fi 架构](https://android.googlesource.com/platform/packages/modules/adb/%2B/refs/heads/main/docs/dev/adb_wifi.md) |

## 现版本能试到哪一步

1. 在已授权、支持应用投屏的 Android 10 及以上测试机上，选一个主屏没在用、支持横屏的应用。先保存内容，避免应用重建页面时丢失进度。
2. 打开「应用管理 → … → 应用投屏设置」，在「显示与窗口」中选择「虚拟屏」，输入 `1920 × 1080`、`240 DPI`，方向设为「横屏」。在「画质」中把编码长边上限设为 `1920`。
3. 保存后重新投屏。观察手机主屏是否保持原页面，再试点按、滚动和中文输入。[投屏设置实现](../Sources/MetalCastApp/ProjectionFieldsView.swift#L143) · [应用投屏说明](../README.md#应用投屏)

这一步能验证独立画面和横屏布局。现版本拖动 Mac 窗口只缩放视频，普通真机也没有统一的副屏应用切换入口。同设备整机投屏和应用投屏目前互斥，这条限制针对 Mac 端会话，与手机实体屏能否正常使用是两个问题。

## 推荐的开发顺序

1. **用一个窗口管理一块副屏。** 在[投屏模式](../Sources/MetalCastApp/ProjectionProfiles.swift#L4)和[会话管理](../Sources/MetalCastApp/SessionManager.swift#L627)中增加桌面模式，按设备、Android 用户和会话识别桌面，切换应用时保留同一显示 ID。先由 Mac 端应用列表选定首个应用，复用[指定用户和屏幕启动应用的逻辑](../Sources/MetalCastCore/ADB/ADBAppLaunch.swift#L250)。没有副屏启动器时，空屏可能一直不出视频帧，应在拿到显示 ID 后启动应用。关闭桌面时不批量强停应用。[副屏启动器机制](https://source.android.com/docs/core/display/multi_display/system-decorations)
2. **让窗口大小真正改变 Android 布局。** [当前启动参数](../Sources/MetalCastCore/ADB/ADBManager.swift#L638)显式关闭了动态尺寸和系统装饰。仅在新模式开启 `flex_display=true`，放开[窗口比例约束](../Sources/MetalCastApp/MirrorWindowController.swift#L729)。拖动结束后，按扣除工具栏的显示区计算目标像素，限制编码长边。为[控制消息](../Sources/MetalCastCore/Protocol/ControlMessage.swift#L3)补充类型 21，宽高各占 2 字节，大端序。保留[视频流中目前跳过的尺寸消息](../Sources/MetalCastCore/Network/ScrcpyConnection.swift#L284)，区分客户端改尺寸和设备旋转，等新画面出现后再更新输入坐标，防止窗口反复跳动。[4.1 消息编号](https://raw.githubusercontent.com/Genymobile/scrcpy/v4.1/server/src/main/java/com/genymobile/scrcpy/control/ControlMessage.java) · [消息解码](https://raw.githubusercontent.com/Genymobile/scrcpy/v4.1/server/src/main/java/com/genymobile/scrcpy/control/ControlMessageReader.java) · [尺寸回报](https://raw.githubusercontent.com/Genymobile/scrcpy/v4.1/server/src/main/java/com/genymobile/scrcpy/device/Streamer.java)
3. **单独配置桌面键鼠。** [现有左键模拟手指](../Sources/MetalCastApp/InputController.swift#L125)，应用窗口有按键白名单。保留滚轮和触摸兼容模式，补充鼠标悬停、可选右键菜单及切换应用快捷键。Android 14 起 scrcpy 4.1 会请求独立焦点，实际输入法和快捷键仍需逐机验证。切屏、锁屏或用户变化时暂停输入，确认目标后恢复，默认关闭自动剪贴板和整机音频。[鼠标事件处理](https://raw.githubusercontent.com/Genymobile/scrcpy/v4.1/server/src/main/java/com/genymobile/scrcpy/control/Controller.java) · [副屏标志](https://raw.githubusercontent.com/Genymobile/scrcpy/v4.1/server/src/main/java/com/genymobile/scrcpy/video/NewDisplayCapture.java)
4. **最后接入系统桌面。** 对能显示副屏启动器、从图标启动应用且能自由调整应用窗口的机型，开放系统桌面。部分 Android 17 设备在 4.1 上可能出现图标能点却无法启动的问题。上游 5.1 已修复，需要评估移植修复或同步升级客户端协议与服务端。失败时保留 Mac 端应用入口，避免自动切到主屏。[5.1 发行说明](https://github.com/Genymobile/scrcpy/releases/tag/v5.1) · [修复与复现记录](https://github.com/Genymobile/scrcpy/pull/7055) · [协议版本要求](https://raw.githubusercontent.com/Genymobile/scrcpy/v4.1/doc/develop.md)

## 其他使用场景

- **使用标准 RDP 客户端直接连接。** 需要实现兼容服务端或网关。更换传输协议本身无法增加 Android 的自由窗口、多用户隔离或断线保活能力。只有明确需要接入现有 RDP 客户端时才值得增加这一层。[Microsoft RDP 说明](https://learn.microsoft.com/en-us/windows/desktop/termserv/remote-desktop-protocol)
- **从 Mac 操作 iPhone。** 苹果的「iPhone 镜像」要求手机在附近、处于锁定状态，并使用同一个 Apple 账户。当前 Android 虚拟屏方案不能直接套用到 iOS。[Apple 支持](https://support.apple.com/zh-cn/120421)
- **完全去掉 ADB。** 普通应用可组合屏幕捕获和经用户启用的无障碍手势做远程协助。目标 API 34 及以上每次新建捕获会话都要授权，Android 15 QPR1 起锁屏会停止这类捕获。AOSP 配套应用流式传输角色限预装特权应用。现有已授权 ADB 方案更适合本项目。[屏幕捕获](https://developer.android.com/media/grow/media-projection) · [手势输入](https://developer.android.com/reference/android/accessibilityservice/AccessibilityService#dispatchGesture(android.accessibilityservice.GestureDescription,%20android.accessibilityservice.AccessibilityService.GestureResultCallback,%20android.os.Handler)) · [系统角色要求](https://source.android.com/docs/core/permissions/app-streaming)

## 如何判断原型可用

| 验证 | 通过条件 |
| --- | --- |
| 主屏使用 A，副屏来回切换 B 和 C，再尝试打开 A | B、C 留在同一副屏，输入不串屏。A 若只支持单实例，应给出迁移提示或阻止启动 |
| 连续改窗口尺寸，切换横竖屏和全屏，再点击画面四角 | 界面重新布局，窗口不回弹，点击位置正确，记录哪些应用会丢失页面状态 |
| 实体屏熄灭、安全锁屏、切换用户、拔线和重连 | 分别记录行为，失去授权或无法确认目标时停止控制。重连重新核对屏幕和用户，不意外展示主屏 |
| 没有启动器、应用拒绝副屏、出现受保护内容 | 能重新选择应用或退出，尊重系统显示限制。[Android 安全窗口](https://developer.android.com/reference/android/view/WindowManager.LayoutParams#FLAG_SECURE) |

**本次验证范围**　核对了仓库内置服务端、Swift 源码和上游文档。`swift test --filter AppMirroringTests` 的 4 项测试通过，覆盖应用列表、启动消息、虚拟屏与整机参数隔离、编码尺寸上限。未接入真机，表中场景均为待验收项。
