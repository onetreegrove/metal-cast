# MetalCast 多设备独立投屏方案

首版只做多窗口独立控制。用户先打开 A 手机，再从同一个控制中心打开 B 手机。两台同时显示画面，在 A 上运行连点任务时仍能用键鼠操作 B。关闭、断开或重新连接 B，A 的画面、任务和连接时长保持不变。首版不做同步输入、群控或网格预览。

**建议保留一个 App 进程和一个控制中心，把现有单路投屏逻辑提取成可同时运行的多个 `MirrorSession`。** 每个会话持有一个独立窗口和一套连接。沿用现有 scrcpy 服务端、VideoToolbox 解码和 Metal 渲染。先以两台真机验证隔离，再用四台测试负载，台数仅作为测试规模。

## 实现与验证记录

[SessionManager](../Sources/MetalCastApp/SessionManager.swift) 维护按连接索引的会话表，[MirrorSession](../Sources/MetalCastApp/MirrorSession.swift) 管理单次投屏。每次向设备推送独立命名的服务文件，使用系统分配的本地端口和独立 reverse。窗口按序列号存储偏好，额外窗口默认本地静音。新增 30 fps 档位，可在多路投屏时手动选择。

- 运行 `swift test` 可检查会话隔离、重复启动、旧回调、剪贴板交接、脚本保存冲突、双路回环控制和 ADB 命令目标等。详见 [MirrorSessionTests](../Tests/MetalCastAppTests/MirrorSessionTests.swift)。
- [双设备集成测试](../Tests/MetalCastAppTests/MultiDeviceSmokeTests.swift) 默认关闭。用 `Resources/adb devices -l` 查看已获授权设备的当前 transport ID，再以 `METALCAST_MIRROR_TRANSPORTS=ID1,ID2 swift test --filter livePair` 运行。将 ID1 和 ID2 替换为实际数字。测试会推送临时服务并解码画面，第一台只读，第二台建立控制通道。测试不显示窗口，不发送键鼠操作，不保存画面，关闭音频、自动亮屏和剪贴板同步。
- 2026-12-15 以两台 Android 14 设备（redroid、OPPO PFTM20）完成短时集成测试。两路均收到首帧，停止第一路后第二路统计继续更新且控制通道就绪。测试前后原有投屏隧道和服务数量一致。下文保留设计时的代码现状描述和待做的人工验收清单。

## 1. 用户如何操作

| 场景 | 界面与行为 |
| --- | --- |
| A 正在投屏，控制中心选中 B | 左侧 A 显示「投屏中」。右侧只显示 B 的状态、设置和「开始投屏」，A 继续运行。 |
| 连续点击同一台设备 | 连接中显示「取消连接」。已投屏显示「显示窗口」「停止投屏」。重复启动复用现有窗口，最小化时恢复。 |
| 两台手机型号相同 | 列表、窗口标题、顶部胶囊提示、连点面板和菜单栏统一显示型号、USB 或 Wi-Fi、可区分的短标识。窄窗口也能查看完整标识。新窗口默认错开放置。 |
| 从 A 切到 B 操作 | 键盘、输入法和快捷键跟随投屏窗口焦点。工具栏、鼠标、滚轮、拖放只操作事件所在的窗口。A 的后台宏继续执行。 |
| 手动关闭应用投屏 | 按设备保存「仅停止投屏」（默认）、「同时关闭应用」或「每次询问」。全部停止要批量确认。需要关闭应用时，保留原会话和屏幕直到核对设备、Android 用户、包名及显示屏归属，再按用户强制停止应用。校验失败仅清理投屏并报告原因。 |
| 断线、切换、重连或退出 | 清理对应会话，不因关闭策略强制停止应用。错误留在该设备行，支持单独重试。关闭控制中心保留投屏和文件传输。 |
| 从菜单栏操作 | 按设备列出显示窗口、停止连点或录制、停止投屏。退出应用时统一清理所有会话，保留现有文件传输退出确认。 |

控制中心的选中行、接收键盘事件的窗口、每个窗口绑定的连接分别维护。比如控制中心选中 B，用户随后点击 A 的「返回」，应由 A 的 `InputController` 直接写入 A 的连接。整个过程中无需查询当前选中设备。

```mermaid
flowchart TB
    T["共享 ADBDeviceTracker"] --> M["SessionManager · 设备列表与会话表"]
    UI["控制中心与菜单栏"] -->|"按 ID 启动、聚焦或停止"| M
    M --> A["MirrorSession A"]
    M --> B["MirrorSession B"]
    A --> WA["窗口 A · 输入与宏 A"]
    A --> CA["连接 A · 解码与音频 A"]
    B --> WB["窗口 B · 输入与宏 B"]
    B --> CB["连接 B · 解码与音频 B"]
    WA -->|"控制"| CA
    CA -->|"画面"| WA
    WB -->|"控制"| CB
    CB -->|"画面"| WB
```

## 2. 改动集中在哪里

| 当前实现 | 调整方式 |
| --- | --- |
| [SessionManager.swift](../Sources/MetalCastApp/SessionManager.swift) 用 `guard !isRunning` 限制启动，进程、窗口、解码器、定时器和 `sessionGeneration` 各只有一份。 | 保留 `SessionManager.shared` 管理设备发现、无线配对、默认配置和会话表。新增 `MirrorSession.swift`，将从启动到停止的整套资源与回调移入实例。 |
| [DashboardView.swift](../Sources/MetalCastApp/DashboardView.swift) 用 `isOtherDeviceMirroring` 禁用第二台，状态栏和设置确认读取全局状态。 | 根据所选设备查找会话，按行展示状态。扫描结果单独展示，避免覆盖单台设备的失败原因。 |
| [MirrorMTKView.swift](../Sources/MetalCastApp/MirrorMTKView.swift) 已独立创建 `InputController` 和 `GameInputController`，拖放仍依赖全局 `mirroringSerial`。 | 保留输入路径。窗口通过注入的会话操作处理拖放、旋转和静音，移除对全局当前投屏的查询。 |
| [MirrorWindowController.swift](../Sources/MetalCastApp/MirrorWindowController.swift) 已按窗口接收连接和处理快捷键，静音调用全局管理器，窗口位置共用一组偏好键。 | 每窗绑定自己的音频播放器、键位预设及布局。窗口事件携带会话 ID，关闭时只释放本窗资源。 |
| [ClipboardManager.swift](../Sources/MetalCastApp/ClipboardManager.swift) 只有一个定时器和弱连接，后启动的会替换前一个，任意停止都会关闭监听。 | 继续只监听一次 Mac 剪贴板，增加当前同步会话 ID，双向都校验来源与归属。 |
| [MetalCastApp.swift](../Sources/MetalCastApp/MetalCastApp.swift) 的菜单栏及两条退出路径只处理一路。 | 逐个会话展示，退出时并发清理。 |

### 会话与设备标识

- **列表与去重**沿用 [ADBDevice.id](../Sources/MetalCastCore/ADB/ADBDevice.swift)，其中包含序列号及可用的 transport ID。单个 ADB 端点下，同一行在启动、运行和停止期间只占一个位置。
- **连接绑定**使用 `endpoint + serverGeneration + transportId + serial`，参考 [ADBDeviceTracker](../Sources/MetalCastCore/ADB/Sync/ADBDeviceTracker.swift) 和 [ADBFileService.openSession](../Sources/MetalCastCore/ADB/ADBFileService.swift)。保留现有共享跟踪器，消费事件时保留目前被丢弃的代次。投屏无需打开文件会话或探测存储权限。
- **单次启动**生成新的 `sessionID`（UUID）。即使同一行立即重开，旧窗口关闭、进程退出、超时、首帧和清理完成的回调也只能作用于旧 ID。移除字典项前再次比较 ID。
- **物理设备**可能同时以 USB 与 Wi-Fi 两条连接出现。已知来自同一次「切无线」的两条记录应互斥，切换时先提示仅停止该设备。外部已建立的双路连接若缺少可靠关联，提示核对，避免仅凭型号合并。首版不承诺自动识别所有双路连接。

`SessionManager` 在 `@MainActor` 上维护 `[ADBDevice.ID: MirrorSession]`，对界面提供 `startOrFocus(device:)`、`session(for:)`、`focus(id:)`、`stop(id:)`、`stopAllAndAwaitCleanup(timeout:)`。启动前同步占位，随后才执行第一个 `await`。菜单和确认弹窗捕获创建时的 ID，执行时重新校验。

每个 `MirrorSession` 按「连接中 → 投屏中 → 停止中 → 已结束」流转，启动失败或取消可从连接中直接进入停止中。停止中禁止重复启动，清理完再释放占位，最后一次错误由设备行保留。SwiftUI 行和详情用 `@ObservedObject` 订阅各自的会话，会话表负责增删。视频帧继续在现有媒体回调中传递，界面每秒更新各路统计。

### 启动与清理

1. **启动时**从点击时的设备和偏好生成不可变的 `MirrorLaunchOptions`，进入「连接中」。核对设备在线且已授权，推送服务端，为本次创建独立的 `scid`、解析器、解码器、可选音频播放器、窗口及 `ScrcpyConnection`。每次异步返回后检查会话仍有效。
2. **先监听，再建隧道**，消除当前从 27200～28000 随机选取端口后才监听的冲突风险。改造 [ScrcpyConnection.startListening](../Sources/MetalCastCore/Network/ScrcpyConnection.swift)，在 IPv4 回环地址上使用 `.any` 端口，监听就绪后返回 `listener.port`，再为该设备建立 `adb reverse localabstract:scrcpy_<scid> tcp:<port>` 并启动服务端。可参考[测试服务器分配端口的写法](../Tests/MetalCastCoreTests/MockADBTCPServer.swift)，保留显式端口入口供 CLI 和测试使用。每条连接独立按顺序接收视频、可选音频和可选控制通道。
3. **进入投屏中**需要进程存活、首帧解码成功，可控模式下还需要控制通道就绪。把现有 15 秒通道超时与 12 秒首帧超时的起点对齐到启动服务端阶段，避免建隧道消耗握手时间。音频不可用只影响本窗。较慢的窗口就绪时，若用户已在操作其他窗口，仅显示，不抢焦点。
4. **取消、失败和关闭**统一进入「停止中」，拒绝新输入，停止本窗录制和回放，尽力释放触点及鼠标锁，按 ID 注销剪贴板。取消启动、超时与统计任务，关闭本窗和连接，释放音视频资源，终止本次服务进程。只移除该绑定和 socket 对应的 reverse。重复停止无副作用。若取消后才拿到进程或成功建隧道，由该启动任务补清理。
5. **单台设备离线、授权失效或 transport 变化**时，只结束其旧会话。整个跟踪通道丢失或代次变化时，所有失去有效绑定的会话都要停止，重连后由用户重新启动，宏不自动恢复。退出时先禁止新启动，再并发收尾，包括连接中和已在清理的任务。沿用投屏整体 2 秒清理预算，另保留文件服务退出流程。

[ADBManager.swift](../Sources/MetalCastCore/ADB/ADBManager.swift) 目前用 `-s serial` 执行投屏相关命令。建议增加统一目标参数，有有效 transport ID 时优先使用内置 adb 支持的 `-t ID`，覆盖推送、reverse、启动、旋转、安装和移除隧道。执行前校验跟踪代次及设备匹配，绑定失效后不回退到新连接。缺少 ID 时仅在序列号唯一且在线时兼容原投屏路径，文件上传仍遵守既有 transport ID 要求。无法安全定位清理目标时记录未清理的 socket，禁止对新设备重试。

## 3. 各窗口如何互不干扰

| 功能 | 建议规则 |
| --- | --- |
| 设置 | 现有偏好作为默认值。控制中心明确区分「默认设置」与「本设备」。分辨率、帧率、码率等在下一次启动时读取。修改运行中设备的只读或剪贴板开关时，确认框写明设备名及将停止的任务，确认后仅停该台。取消则保持原状。 |
| 键鼠与键位映射 | 保留 `window.isKeyWindow` 判断，预设库共享，是否启用和所选预设按窗口保存。失焦、最小化及关闭时释放该窗游戏输入和未抬起的普通触点，清理未提交的输入法状态。仅前台投屏窗可锁定鼠标。 |
| 连点与宏 | 沿用每窗的 `AutoClickModel` 和每连接的 `PlaybackControl`。后台回放继续，旋转只暂停对应设备。共享脚本库，同一脚本被另一窗口更新时提示另存副本，避免覆盖。 |
| 剪贴板 | 单窗保留原有行为。多窗时仅有焦点、已就绪、允许控制且开启同步的投屏窗可自动同步。没有合格窗口时暂停。交接时重置 `changeCount` 和去重状态，丢弃旧回调，不补发上一台的内容。后台手机若已开启服务端自动上送，在 Mac 端丢弃其消息。建议提供显式「粘贴到此设备」方便跨应用复制。 |
| 音频 | 每窗独立静音和音量。建议额外窗口在启用音频时默认本地静音，可手动解除，切换焦点不改变静音状态。需要节约带宽时在连接前关闭该路音频，本地静音仍会接收音频流。 |
| 文件与 APK | 拖放时捕获窗口绑定。每次安装、切换到文件管理页及提交上传前复核会话 ID、设备绑定和只读状态。文件管理页已接管的传输在投屏关闭后继续执行。 |
| 窗口与截图 | 按设备保存窗口位置、尺寸和工具栏设置，首次回退到旧偏好。无布局或与其他窗口重叠时错开放置。截图取本窗最新帧，沿用现有防覆盖写入。截图目录可共享。 |

## 4. 实施顺序与验收

| 阶段 | 交付与通过条件 |
| --- | --- |
| 1 · 提取单路会话 | 抽出启动配置、`MirrorSession` 和独立清理逻辑，暂时保留单窗入口。原单机只读、音频、宏、拖放、启动取消和退出行为通过回归。 |
| 2 · 隔离连接与控制 | 完成按设备绑定、动态端口、会话表、窗口回调、剪贴板和设置隔离。用两套模拟连接交错发送不同帧和按键，逐路核对。重复启动、取消和旧回调都不误伤另一台。 |
| 3 · 开放多窗口 | 更新设备行、详情、菜单栏、布局和退出逻辑，再移除全局启动限制。两台真机完成独立控制验收后交付，四路压力测试用于确定推荐配置。 |

### 自动化验证

- 在 `MetalCastAppTests` 注入可控的启动器、窗口和剪贴板替身，覆盖重复点击、乱序回调、A 退出时 B 持有剪贴板、设置确认期间切换设备。
- 扩展 [RegressionTests](../Tests/MetalCastCoreTests/RegressionTests.swift) 同时建立两组回环连接，验证端口不同、通道数不同、控制报文只到目标端。
- 扩展 [ADBManagerTests](../Tests/MetalCastCoreTests/ADBManagerTests.swift) 核对各命令的目标与清理范围，复用 [ADBDeviceTrackerTests](../Tests/MetalCastCoreTests/ADBDeviceTrackerTests.swift) 的重连场景。运行 `swift test`。当前 CLI 只测首台设备的视频流，不能替代多窗验收。

### 真机验收清单

- [ ] A、B 同时连接，分别验证双 USB 和 USB 加 Wi-Fi。连续切换焦点，检查点击、滑动、滚轮、输入法、返回键及静音均只作用于目标设备。
- [ ] A 后台运行宏，B 旋转、截图、拖放文件、单独停止再重开。检查 A 的任务计数、画面和运行时长连续。
- [ ] A 只读，B 可控。A 禁用输入、宏、自动同步与拖放，B 正常使用这些功能。
- [ ] 两台都可控并开启同步。A 复制文本后切到 B，旧文本不流向 B。关闭 A 后 B 的同步仍可用。
- [ ] 同型号设备可区分。模拟 A 卡在等待首帧、取消、拔线、换 transport 后重开，B 仍可操作。旧 A 的回调与待执行操作不会落到新 A。
- [ ] 同时退出运行中和启动中的窗口，检查进程、监听、reverse、定时器和鼠标锁已释放。断线导致无法清理的项目应有明确日志。
- [ ] 以相同动态画面和参数比较 1、2、4 路，建议每组运行 30 分钟，记录设备与 Mac 型号、连接方式、首帧耗时、每路 FPS、解码耗时、总码率、CPU、GPU、内存及关窗后的回落情况。若负载过高，先验证现有 720 分辨率限制和 8 Mbps 档位，对比 30 fps 与 60 fps 档位。以实测结果决定推荐配置。
