# 无线投屏服务

使用与 [MuMu 服务](../mumu-server/README.md) 相同的 scrcpy 4.1 源码、JDK 21 和 Android SDK。构建时先应用共享的采集补丁，再应用无线传输补丁并选用本目录的 FramePacer。以下命令运行 Java 测试并只更新 Resources/wireless-server.jar。

```sh
bash AndroidHelper/mumu-server/build.sh /path/to/scrcpy-4.1.tar.gz wireless
METALCAST_MOCK_RENDERER=1 bash scripts/test-offline.sh
```

## 视频采集与反馈

无线服务和 Mac 客户端须配套更新。每次 GL 采样都生成单调递增的微秒时间戳，经 EGL 传给编码器。Mac 处理完视频媒体包后，向视频 socket 写入字节 1 和 8 字节大端序 PTS，去掉关键帧标记。音频媒体包回执为单字节 4。配置包和会话元数据无需确认。只读模式无需控制通道。MuMu 使用独立服务，继续使用原来的单字节视频回执。

采集窗口为 2 至 5 帧。编码器未输出的预留帧在 500 ms 后或编码器重置时释放。已发出的帧只在收到匹配回执时释放，长时间断流也不会反复追加探测帧。重复或过期回执不会释放其他帧。

服务端以采集到回执的间隔估算基础延迟。平滑延迟高出基础值至少 45 ms 时降低目标码率，差值回到 15 ms 以内后逐步提高码率和帧率。严重拥堵时减半目标码率。若降至 1 Mbps 或以下后延迟持续稳定约两秒，可重新估计基础值。参数上限受用户设置约束。编码器拒绝动态码率时仍限制采集，报告保留实际配置的目标值。

## 音频与控制

无线音频优先使用 Android Opus 编码器和 macOS 原生解码器，48 kHz 双声道，目标 128 kbps。Mac 无解码器时直接请求 PCM，Android 在发出音频头前初始化 Opus 失败时回退到 PCM。客户端按流头选择解码路径。Opus 最多等待 9 个音频回执，PCM 最多 6 个，PCM 静音包不发送。窗口满时继续读取采集数据并丢弃多余音频，避免声音越积越迟。若 PCM 多次满载且视频回执也出现排队，先降低视频码率，为音频保留带宽。

手动拖动时首个移动立即发送，随后按 60 Hz 合并相同触点和分辨率下的连续移动。最近一次报告的帧回执峰值达到 200 ms 时改为 30 Hz。定时发送最后一个位置，抬手、换触点、分辨率改变或收到其他事件时先发送待处理位置。按键、滚轮、游戏映射和自动化输入不合并。

## 诊断与测试

构建脚本覆盖回执乱序、重复、丢失编码输出、长时间无回执、带宽突降与恢复、延迟基线变化和内存压力。Swift 测试覆盖回执格式、音频分包、合成音解码、拖动顺序和定时发送。

有视频输出时，服务端每隔约一秒发送一条 12 字节大端序元数据。依次为标识 0x804d4301（4 字节）、本周期回执峰值毫秒数（2 字节）、待确认帧数（1 字节）、当前采集上限（1 字节）和编码器目标码率 bps（4 字节）。首条报告可能尚无已确认的画面。此数据不进入解码和录屏。

对空闲且屏幕已亮的真机可单独执行以下测试。按当前 adb devices -l 的 transport_id 选择设备。测试默认持续 35 秒，仅在内存中解码，禁用输入、音频和剪贴板，不唤醒手机。

```sh
METALCAST_WIRELESS_VIDEO_TRANSPORT="$PHONE_TRANSPORT_ID" swift test --filter WirelessVideoTests.liveWireless
```


双设备稳定性测试使用逗号分隔的 transport_id，发送空文本消息以持续占用控制通道。空消息不产生按键，静止画面也可能没有新增视频帧。默认保持屏幕状态，禁用声音与剪贴板。仅在设备空闲、已获授权时设置 `METALCAST_SOAK_SCREEN_OFF=1` 测试临时息屏，或设置 `METALCAST_SOAK_OUTPUT_AUDIO=1` 测试静音接收系统音频。两项都可能影响设备当前使用。

```sh
METALCAST_CONTROL_TRANSPORTS="$PHONE_TRANSPORT_ID,$MUMU_TRANSPORT_ID" METALCAST_WIRELESS_SECONDS=75 swift test --filter MirrorTransportTests.controlSoak
```
