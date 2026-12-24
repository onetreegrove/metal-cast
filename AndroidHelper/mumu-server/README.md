# MuMu 视频服务

Mac 在启动时核对 MuMu 系统分身工具的安装路径，只有确认匹配的设备使用 `Resources/mumu-server.jar`。无线真机可使用[无线服务](../wireless-server/README.md)。USB 投屏、应用清单和编码器查询继续使用原版 scrcpy 服务。三个包的协议不同，不能互换。

## 编码和传输

- 先将待采集画面送到 SurfaceTexture，获得发送额度后才取最新纹理送给编码器。按帧率上限为约 150 ms 的回执时间预留 3～5 帧，30 fps 时最多 5 帧。采集时钟最多补偿 4 ms 的调度误差。采集时标记微秒时间戳，按编码器实际输出顺序等待回执。未输出的输入在 500 ms 后或重置编码器时释放。已发送帧等待对应回执，通道阻塞时停止追加探测帧。
- 视频 socket 的反向字节 1 表示客户端已消费一个媒体包，2 暂停视频，3 恢复视频。配置和尺寸包不占额度。回执覆盖采集、编码、传输和客户端包处理，不等于纯网络 RTT。只读模式不创建控制通道。
- 按每组 6～12 个回执中延迟达到 150 ms 的比例调节码率。一组内有 3 个回执延迟达到 250 ms 或单次达到 1 秒时立即降载。短暂抖动优先调整码率，持续拥堵才降低采集帧率。编码器拒绝在线调整时保留采样限制。可用内存低于 192 MiB 时限制到最多 8 fps 和正常码率的 20%，码率下限取 256 kbps 和用户上限中的较小值。超过 320 MiB 后允许逐步恢复。
- 单个音视频包连同包头不超过 64 KiB 时，服务端合并写入，不等待下一包。更大的关键帧直接分开写入，避免复制整个包。
- Mac 收到突发画面时立即提交第一帧，最多保留两帧，每隔 25 ms 向渲染器提交一帧。正常间隔到达的帧直接提交。发送控制消息后 350 ms 内优先提交最新帧。连续手动拖动按 60 Hz 合并，抬手前补发最新坐标。切屏、格式变化和关闭时清空等待帧。录屏仍使用原始编码包。
- 应用屏连接前暂停桌面采集，释放桌面编码资源。桌面会话保留音频、供电和剪贴板职责。纯静音 PCM 不发送，恢复声音时继续发送原始采样。

## 重建与测试

使用 JDK 21、Android SDK 和官方 [scrcpy 4.1 源码包](https://github.com/Genymobile/scrcpy/archive/refs/tags/v4.1.tar.gz)。脚本在展开前校验存档，应用补丁，运行 Java 测试并生成附带 LICENSE 和 NOTICE 的 JAR。可通过 `ANDROID_JAR` 和 `BUILD_TOOLS` 指定本机 SDK 路径。

```sh
bash AndroidHelper/mumu-server/build.sh /path/to/scrcpy-4.1.tar.gz
METALCAST_MOCK_RENDERER=1 bash scripts/test-offline.sh
```

Java 测试覆盖定时抖动、拥堵恢复、内存保护、丢帧后回执对齐、断流限流和包头边界。Swift 离线回归覆盖突发帧调度、输入时的直接提交、确认字节、只读模式、切换时的输入绑定和服务文件复用。单独运行模拟器测试前确认目标是空闲的 MuMu 桌面。此项会打开「应用分身」页面、检查空白区域的触控分发并按 HOME 返回桌面。

```sh
METALCAST_MUMU_DISPLAY_TRANSPORT="$MUMU_TRANSPORT_ID" swift test --filter MuMuDisplayTests.launcherRoundTrip
```

对照内存时按会话的 scid 确认服务 PID，统计 `/proc/<pid>/fd` 中的 DMA-BUF。相同 inode 只计一次，不能把句柄数量直接换算成系统物理内存。并行运行旧版会干扰总内存和延迟读数。
