# MetalCast 升级 scrcpy 5.1 的收益与风险

2026-12-18 · 基于 MetalCast `6e8f24a` 和上游 [v4.1](https://github.com/Genymobile/scrcpy/tree/v4.1) 到 [v5.1](https://github.com/Genymobile/scrcpy/releases/tag/v5.1) 的源码比对

**建议把 5.1 作为下一版服务端的候选版本，优先验证稳定性，保留现有 Mac 自由窗口和调帧补丁。** 如果目标是降低多开时的手机编码负担，最值得单独试验的是让支持桌面模式的 Android 17 设备在一块虚拟屏内运行多个应用。当前没有 5.1 的实机性能数据。

## 哪些变化能用上

| 上游能力 | 对 MetalCast 的影响 | 建议 |
| --- | --- | --- |
| [5.1 音视频发送超时](https://github.com/Genymobile/scrcpy/blob/v5.1/server/src/main/java/com/genymobile/scrcpy/device/DesktopConnection.java) | Android 音视频套接字发送阻塞超时设为 10 秒，能让持续写不出去的服务端退出。静止画面和最小化期间没有数据发送，不会仅因空闲触发超时 | 优先验证 Wi-Fi 中断、Mac 休眠和唤醒。识别超时日志，提示重连，避免把断流当成编码器故障 |
| [5.1 虚拟屏命名与列表详情](https://github.com/Genymobile/scrcpy/releases/tag/v5.1) | 可以按窗口设置 `vd_name=MetalCast-<短会话标识>`。通过 `list_displays=true` 检查同分辨率虚拟屏的 ID、名称、类型与密度 | 用于诊断和异常后的交叉核对。保留原有显示 ID、Android 用户及任务校验。无须为每次轮询增加查询 |
| [5.1 初始化期间的尺寸请求](https://github.com/Genymobile/scrcpy/blob/v5.1/server/src/main/java/com/genymobile/scrcpy/video/NewDisplayCapture.java) | 过早的调整请求会被忽略。项目已在进入流式传输后合并窗口尺寸变更 | 回归会话恢复时拖动窗口、切屏、横竖屏变化，检查最后一帧尺寸和点击位置 |
| [5.1 手动旋转](https://github.com/Genymobile/scrcpy/blob/v5.1/server/src/main/java/com/genymobile/scrcpy/device/Device.java) | 在启用自动旋转的主屏上延迟解除方向锁定，对整机投屏更有用 | 保留自由窗口现有的应用方向判断 |
| [5.0 回放音频采集](https://github.com/Genymobile/scrcpy/releases/tag/v5.0) 与 [5.1 修复](https://github.com/Genymobile/scrcpy/releases/tag/v5.1) | 扩大 playback 采集范围，修复失败后的清理，Android 13 排除语音通信。项目的[应用虚拟屏关闭音频](../Sources/MetalCastCore/ADB/ADBManager.swift#L588) | 在整机投屏测试双端播放和退出后音频恢复。此项不能提供每窗口独立音轨 |

## 哪些收益需要 Mac 端自己实现

- **解码与降级。** [5.0 的硬解和视频缓冲](https://github.com/Genymobile/scrcpy/releases/tag/v5.0)、[5.0.1 的驱动修复](https://github.com/Genymobile/scrcpy/releases/tag/v5.0.1) 和 [5.1 的按会话回退](https://github.com/Genymobile/scrcpy/releases/tag/v5.1) 主要在官方桌面客户端。MetalCast 自行使用 [VideoToolbox](../Sources/MetalCastMedia/Decoder/VTDecoder.swift) 和 [Metal](../Sources/MetalCastMedia/Render/MetalRenderer.swift)。建议在创建和重建每个解码会话时读取[实际硬解状态](https://developer.apple.com/documentation/videotoolbox/kvtdecompressionpropertykey_usinghardwareacceleratedvideodecoder)，结合延迟与丢帧决定是否对单个窗口降级。上游公布的 CPU 降幅无法直接套用。
- **Retina 清晰度。** [5.1 改用物理像素](https://github.com/Genymobile/scrcpy/releases/tag/v5.1)。[项目已使用 AppKit 的 convertToBacking](../Sources/MetalCastApp/MirrorWindowController.swift#L754)，并按应用比例和编码上限计算尺寸。无需再次乘以缩放系数。
- **关键帧和连接。** 为关键帧补齐配置发生在[官方客户端解复用器](https://github.com/Genymobile/scrcpy/blob/v5.1/app/src/demuxer.c)。[启动连接修复](https://github.com/Genymobile/scrcpy/pull/7147)调整了官方客户端的监听队列。MetalCast 使用自己的 [AnnexBParser](../Sources/MetalCastMedia/Parser/AnnexBParser.swift) 和 [NWListener](../Sources/MetalCastCore/Network/ScrcpyConnection.swift#L92)，应继续测试休眠后首个关键帧和多路并发建连。

## Android 17 单屏多窗口实验

[上游修复](https://github.com/Genymobile/scrcpy/pull/7055)针对虚拟屏启动器点击图标无响应。[5.1 实现](https://github.com/Genymobile/scrcpy/blob/v5.1/server/src/main/java/com/genymobile/scrcpy/video/NewDisplayCapture.java#L225)要求 API 37 及以上并启用系统装饰。MetalCast [创建虚拟屏时关闭装饰](../Sources/MetalCastCore/ADB/ADBManager.swift#L659)，通过[指定显示 ID 启动应用](../Sources/MetalCastCore/ADB/ADBAppLaunch.swift#L268)，包括当前的「系统自由窗口」路径。仅更新服务端不会触发该修复。

建议仅为「系统自由窗口」增加实验选项。开启装饰后先验证[系统桌面资格](https://source.android.com/docs/core/display/desktop-windowing)、任务落屏和主屏隔离。若无法确认副屏只展示预期内容，应停止该实验路径。默认保留 Mac 自由窗口。

同屏切换和系统自由窗口已能共用一条流。实验的增量价值是让更多机型在同一条流中真正并排显示应用。相比每个应用一条流，可以减少并发编解码会话，但系统负责窗口布局，也会失去按应用独立暂停视频的能力。用相同应用、相同桌面面积和相同操作对比 1、2、4 窗口的首帧时间、手机负载、总码率、Mac 内存和输入延迟，再判断是否推广。

## 本次验证与迁移顺序

1. **版本与协议。** 用 aapt 确认内置 `Resources/scrcpy-server` 版本为 4.1。[定制构建脚本](../AndroidHelper/desktop-server/build.sh)固定 4.1 提交，另行生成 `desktop-server.jar`。4.1 与 5.1 原版的 `Streamer.java`、`ControlMessage.java`、`ControlMessageReader.java`、`DeviceMessageWriter.java`、`Controller.java` 逐字节相同。[上游严格校验版本且不保证跨版本兼容](https://github.com/Genymobile/scrcpy/blob/v5.1/doc/develop.md#server)。让每个服务包携带匹配的启动版本，覆盖[列表查询和视频会话](../Sources/MetalCastCore/ADB/ADBManager.swift#L112)、定制包缺失时的回退、版本展示与打包。保留 4.1 对照版本。
2. **迁移定制补丁。** 在临时目录对 5.1 执行 `git apply --check`，[调帧补丁](../AndroidHelper/desktop-server/metalcast.patch#L153)在 `SurfaceEncoder.streamCapture()` 的初始化部分失配。去掉该处一行旧的上下文即可匹配，调帧逻辑无需改动即可编译。SDK 35 缺少 `BAKLAVA` 和 `CINNAMON_BUN`，临时副本用 API 值 36 和 37 验证了 javac、D8 编译。正式构建建议使用[上游 SDK 37.2 和 Build Tools 37.0.0](https://github.com/Genymobile/scrcpy/blob/v5.1/server/build.gradle)，更新版本、许可证说明和来源校验。
3. **控制消息。** 用当前 [Swift 序列化器](../Sources/MetalCastCore/Protocol/ControlMessage.swift)产生连续 210 字节，交给 5.1 的 [Java 读取器](https://github.com/Genymobile/scrcpy/blob/v5.1/server/src/main/java/com/genymobile/scrcpy/control/ControlMessageReader.java)。原版成功解析 17 条标准消息，覆盖按键、中文文本、触控、悬停、右键、滚动、剪贴板、旋转、应用启动、视频重置和尺寸变更，随后按预期拒绝 `0x80`。临时定制版读完全部 21 条，含 `0x80–0x83` 四档调帧。必须保留[能力声明判断](../Sources/MetalCastApp/DesktopPerformance.swift#L65)。该验证只覆盖解析，未验证设备执行效果。
4. **上线前对照测试。** 先测整机投屏、应用列表、编码器枚举和同屏切换，再运行[自由窗口及压力测试](../README.md#L124)，覆盖 H.264/H.265、方向变化、遮挡、最小化、解码器重建、会话恢复和弱网。确认原版路径不发送私有指令。将 Android 17 系统桌面实验与基础升级分开，独立评估内置 ADB 33.0.2 的更新，便于定位回归。

本次未替换项目资源，未向 Android 设备部署临时构建。离线结果不能证明实际节能、实机输入、系统桌面资格或网络断流后的恢复效果。
