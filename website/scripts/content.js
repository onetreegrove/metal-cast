// Each entry pairs equivalent Chinese and English pages. First two fields are title and summary.
export const pages = {
  '': [
    ['MetalCast – Mac 安卓投屏与控制工具，支持无线投屏与多设备群控', 'MetalCast 是免费开源的 macOS 原生安卓投屏工具。通过 USB 或 Wi-Fi 连接 Android 手机，用 Mac 键鼠控制多台设备、输入中文、传输文件和录制 MP4。支持 Apple Silicon 和 Intel Mac。'],
    ['MetalCast – Free Android Screen Mirroring and Control for Mac', 'Mirror Android over USB or Wi-Fi, control multiple phones with your Mac keyboard and mouse, transfer files and record MP4 video. Free and open source for macOS 13 and later.']
  ],
  'download': [
    ['下载与安装 MetalCast', '下载适用于 Apple Silicon 和 Intel Mac 的通用安装包。需要 macOS 13 或更高版本。MetalCast 采用本地签名，尚未通过 Apple 公证。',
      ['核对下载文件', '从同一版本下载 SHA256SUMS.txt。在终端输入 shasum -a 256 和一个空格，把安装包拖入终端后回车。对照清单中同名文件的摘要，不一致时停止安装。'],
      ['首次打开', '打开 DMG，把 MetalCast 拖到「应用程序」。使用 ZIP 时先解压。若系统无法验证应用，请在核对来源和摘要后，到「系统设置 → 隐私与安全性」找到 MetalCast，选择「仍要打开」并验证身份。'],
      ['升级前', '先结束录屏与文件传输，备份配置并退出旧版本，再替换应用。更新检查不会自动覆盖已安装版本。']],
    ['Download MetalCast for Mac', 'Get the universal build for Apple silicon and Intel Macs running macOS 13 or later. MetalCast is signed locally and has not been notarized by Apple.',
      ['Verify the package', 'Download SHA256SUMS.txt from the same release. Type shasum -a 256 followed by a space in Terminal, drag the package into the window and press Return. Stop if the digest differs from the entry for that filename.'],
      ['Open the app for the first time', 'Mount the DMG or unzip the archive. Drag MetalCast to Applications and open it. If macOS cannot verify the app, check its source and digest first. Then find MetalCast in System Settings → Privacy & Security, choose Open Anyway and authenticate.'],
      ['Upgrading', 'Finish recordings and file transfers, back up your settings and quit the old app before replacing it. Update checks do not install software automatically.']]
  ],
  'guides/android-to-mac': [
    ['如何用 USB 把安卓手机投屏到 Mac？', '先通过数据线连接并授权这台 Mac，再从 MetalCast 控制中心打开设备窗口。首次连接需要在手机上确认。',
      ['准备手机', '在设置中找到「关于手机」，连续轻点版本号直到开发者选项启用。不同厂商的入口可能不同。进入开发者选项，打开 USB 调试。'],
      ['确认连接', '使用支持数据传输的 USB 线连接 Mac，解锁手机。只在信任这台电脑时接受调试请求。打开菜单栏中的 MetalCast，选中该设备开始投屏。'],
      ['找不到设备？', '保持手机解锁，换用数据线或直连另一个 USB 端口，检查是否出现授权提示。看到画面却不能操作时，检查设备只读保护及当前投屏方案。']],
    ['Mirror Android to a Mac over USB', 'Authorize the Mac on your phone, then select the device in the MetalCast control center. Keep the phone unlocked during setup.',
      ['Prepare your phone', 'Find the build number under About phone and tap it repeatedly until developer options are enabled. Menu names vary by manufacturer. Enable USB debugging in developer options.'],
      ['Approve the connection', 'Connect a USB data cable. Accept the debugging request only on a Mac you trust. Open MetalCast from the Mac menu bar and select the device to start mirroring.'],
      ['Device missing?', 'Keep the phone unlocked, try a known data cable or another USB port and check for the authorization prompt. If video works but input does not, check the device and profile for read-only settings.']]
  ],
  'guides/wireless-debugging': [
    ['Android 无线投屏到 Mac：配对与重连', 'Android 11 及以上可以用六位配对码连接 MetalCast。已有 USB 连接时，也可在控制中心切换到无线。',
      ['使用六位配对码', '让 Mac 和手机连接同一可信局域网。在手机「开发者选项 → 无线调试」选择使用配对码配对。保持配对页打开，在 MetalCast 无线配对入口选择设备并输入六位码。'],
      ['从 USB 切换', '打开控制中心的设备列表，选择「USB 切换到无线」。确认无线窗口正常显示后再拔线。原 USB 会话处于只读状态时，无线地址也会启用只读保护。'],
      ['配对成功却连不上？', '手动连接时使用无线调试主页的 IP 和连接端口。配对弹窗中的端口用于配对，可能不同。检查路由器是否隔离了局域网设备。']],
    ['Mirror Android to Mac over Wi-Fi', 'Pair Android 11 or later with a six-digit code, or switch an authorized USB connection to Wi-Fi in MetalCast.',
      ['Pair without a cable', 'Join the same trusted local network. On Android open Developer options → Wireless debugging → Pair device with pairing code. Keep the dialog open, select the device in MetalCast wireless pairing and enter the six digits.'],
      ['Switch from USB', 'Use the USB-to-wireless action in the control center device list. Wait for the wireless mirror before unplugging. A read-only USB session also enables protection on the wireless address.'],
      ['Paired but disconnected?', 'For manual connections use the IP address and connection port on the main Wireless debugging screen. The pairing dialog may show a different port. Check whether the network isolates connected devices.']]
  ],
  'features/multi-device': [
    ['在 Mac 上同时控制多台安卓设备', '每台 Android 设备都有独立窗口。默认各自操作，需要执行相同动作时再开启 MetalCast 群控。',
      ['选定主控窗口', '先逐台确认设备和目标页面，再从控制中心打开群控。列表中第一个可控窗口成为主控，也可以在其他窗口的工作台切换主控。'],
      ['同步哪些操作？', '按需打开触控、滚轮和导航键同步。位置按画面比例映射，软件不会核对按钮内容。先在相同界面测试一次滚动，避免在支付或删除页面使用。'],
      ['恢复独立操作', '关闭群控即可停止广播。切换主控或关闭群控会重置同步开关。文本、剪贴板、键位映射和脚本不会通过这个开关广播。']],
    ['Control multiple Android devices on a Mac', 'Each Android device has its own window. Control them independently or enable group control for repeated actions.',
      ['Choose a primary window', 'Check the target screens first. Enabling group control in the control center selects the first controllable window. Switch the primary device in another window’s workspace.'],
      ['Choose what to sync', 'Enable touch, scrolling or navigation keys as needed. Coordinates scale to each screen without checking the button underneath. Test a scroll on matching screens and avoid payment or deletion dialogs.'],
      ['Return to independent control', 'Turning off group control stops broadcasts. Switching the primary device or stopping group control resets the sync options. This switch does not broadcast text, clipboard contents, key mappings or scripts.']]
  ],
  'features/screen-recording': [
    ['在 Mac 上录制安卓屏幕', 'MetalCast 将投屏视频流直接封装为无声 MP4，录制时无需重新编码。截图只保留手机画面。',
      ['开始与停止', '点选目标设备窗口，按 ⌘⇧E 开始，再按一次结束。等待录制结束再断开连接。要截取单帧，请按 ⌘⇧S。'],
      ['查找文件', '录屏默认使用截图目录。打开「偏好设置 → 截图保存」确认位置。音频回传只供播放，录制的 MP4 不包含声音。'],
      ['查找更多快捷键', '下方实录演示如何搜索「录屏」和「窗口」。按 ⌘, 打开偏好设置，选择「快捷键」，可按操作名称搜索。']],
    ['Record an Android screen on Mac', 'MetalCast saves the mirrored video stream as a silent MP4 without re-encoding. Screenshots capture only the device display.',
      ['Start and stop', 'Focus the target device window. Press ⌘⇧E to record and press it again to finish before disconnecting. Use ⌘⇧S for a still image.'],
      ['Find your recording', 'Check the screenshot folder in Preferences for the default recording location. Audio playback on your Mac does not add sound to the saved MP4.'],
      ['Look up a shortcut', 'Press ⌘, to open Preferences and choose Shortcuts. The Chinese interface recording below shows searches for recording (录屏) and window (窗口).']]
  ],
  'compare/scrcpy': [
    ['MetalCast 和 scrcpy 怎么选？', '两者都支持通过 USB 或网络投屏，并用电脑键鼠控制 Android。选择时可以先看使用平台和操作方式。',
      ['需要跨平台或命令行？', 'scrcpy 支持 Linux、Windows 和 macOS。如果想在多个系统上复用启动参数，或通过脚本选择设备，可以从 scrcpy 的命令行开始。'],
      ['主要在 Mac 上管理设备？', 'MetalCast 面向 macOS 13 及以上，在菜单栏提供设备列表、投屏方案和多窗口群控。它使用 scrcpy 协议，并通过 VideoToolbox 和 Metal 解码、显示画面。'],
      ['有特定录制需求？', 'MetalCast 当前录制无声 MP4。如果需要带音频的文件，请先核对 scrcpy 的音频采集和录制要求，再用目标设备试录。']],
    ['MetalCast vs. scrcpy on Mac', 'Both mirror Android over USB or a network and support keyboard and mouse control. Your platform and preferred workflow are useful starting points.',
      ['Cross-platform or command line', 'scrcpy runs on Linux, Windows and macOS. Start with its command line if you want to reuse launch options across systems or select devices in a script.'],
      ['Managing devices from macOS', 'MetalCast targets macOS 13 and later with a menu bar device list, saved profiles and multi-window group control. It uses the scrcpy protocol with VideoToolbox decoding and Metal rendering.'],
      ['Recording requirements', 'MetalCast currently saves silent MP4 files. If you need an audio track, check the scrcpy audio capture and recording requirements and test your device first.']]
  ],
  'faq': [
    ['MetalCast 常见问题', '了解 Mac 安卓投屏的系统要求、设备支持和常见操作限制。',
      ['需要付费吗？', 'MetalCast 免费开源，项目使用 MIT 许可证。通用安装包支持 macOS 13 及以上的 Intel 和 Apple Silicon Mac。'],
      ['支持 MuMu 模拟器吗？', '支持。使用模拟器提供的 ADB 端口连接。多开时请核对实例与端口的对应关系，避免误操作。'],
      ['能息屏投屏吗？', '在可控窗口中按 ⌘⇧P 切换手机物理屏幕状态。只读窗口不能发送息屏操作。'],
      ['为什么无法粘贴？', '先选中目标设备的可控窗口，再按 ⌘V。只读窗口不接受键鼠输入，也不参与剪贴板同步。']],
    ['MetalCast frequently asked questions', 'Check Mac compatibility, emulator support and common limitations when controlling an Android device.',
      ['Is MetalCast free?', 'Yes. The project uses the MIT license. The universal package supports Intel and Apple silicon Macs running macOS 13 or later.'],
      ['Does MuMu work?', 'Yes. Connect to the ADB port provided by the emulator. When using multiple instances, check which port belongs to each instance before sending input.'],
      ['Can I turn off the physical display?', 'Press ⌘⇧P in a controllable window to toggle the phone display. This action is disabled in read-only windows.'],
      ['Why can’t I paste?', 'Focus the intended controllable device window and press ⌘V. Read-only windows disable keyboard and mouse input and clipboard sync.']]
  ],
  'privacy': [
    ['MetalCast 隐私与设备权限', '投屏通过 USB 或网络 ADB 连接设备。请只授权可信电脑，并在共享屏幕前检查通知和剪贴板内容。',
      ['检查更新', '默认自动检查正式版。应用向 GitHub 请求公开发布信息，不附带设备标识、配置、投屏画面或剪贴板内容。可在「关于与更新」关闭自动检查。'],
      ['剪贴板提示', '自动同步限于获焦的可控窗口。Android 12 及以上在可控投屏时可能暂时关闭当前用户所有应用的剪贴板访问提示。异常断开后如未恢复，请检查手机隐私设置。'],
      ['只读模式的范围', '只读保护限制输入、剪贴板和应用安装等操作。文件管理保持独立权限，仍可能上传、重命名或删除文件。']],
    ['MetalCast privacy and device access', 'Mirroring connects to the device over USB or network ADB. Authorize only trusted computers and review notifications and clipboard contents before sharing a screen.',
      ['Update checks', 'Automatic stable release checks request public GitHub release information without attaching device identifiers, settings, mirrored frames or clipboard contents. Disable checks in About & Updates.'],
      ['Clipboard notifications', 'Automatic sync is limited to a focused controllable window. On Android 12 or later, control sessions may temporarily suppress clipboard access notifications for all apps of the current user. Check Android privacy settings after an unexpected disconnect.'],
      ['Read-only limits', 'Read-only protection restricts input, clipboard sync and app installation. File management retains separate permissions, which may still allow uploads, renames or deletion.']]
  ],
  'features/keyboard-mouse': [
    ['用 Mac 键鼠控制安卓手机', '投屏窗口支持 Mac 键盘快捷键、中文输入和自定义键鼠映射。点击目标窗口后再发送按键。',
      ['日常操作', '用 ⌘K 快速启动应用，⌘S 查看多任务，Esc 返回。要把 Mac 文字粘贴到手机上，先点选输入框，再按 ⌘V。'],
      ['加载映射', '在控制中心打开「投屏工具 → 键鼠映射」，从这里打开自定义 JSON 目录。选择适合当前应用的映射后，先确认横竖屏和按钮位置。'],
      ['切换视角', '在键鼠映射模式下，按 ~ 锁定或释放鼠标视角。映射支持 WASD 摇杆和 Alt 自由视角。退出前释放鼠标，避免后续点击落到错误位置。']],
    ['Use a Mac keyboard and mouse with Android', 'Focus a mirrored window to send shortcuts, type text or use custom key mappings.',
      ['Everyday controls', 'Press ⌘K to launch an app, ⌘S for recent tasks or Esc to go back. Select a text field before using ⌘V to paste from the Mac.'],
      ['Load a mapping', 'Open the key mapping tool in the control center to find the custom JSON folder. Choose a layout for the app and check the screen orientation and button positions.'],
      ['Change the camera view', 'In mapping mode, press ~ to lock or release the mouse. Mappings support a WASD joystick and Alt for free look. Release the mouse before switching tasks.']]
  ],
  'features/mumu': [
    ['MuMu 模拟器投屏与多开设置', 'MetalCast 提供两套 H.264 预设。单窗口优先保留画面细节，多开时可以降低每个实例的资源占用。',
      ['MuMu 日常', '未单独选择方案时，识别为 MuMu 的设备默认使用日常方案。默认不限编码长边，最高 30 fps，目标 4 Mbps，开启音频。'],
      ['MuMu 多开', '多实例同时显示时，可选多开方案。默认编码长边 1280 像素，最高 15 fps，目标 2 Mbps，关闭音频。以上是预设参数，实际帧率取决于设备和负载。'],
      ['切换方案', '在投屏窗口进入「设置」，点击顶部方案名，选择方案并保存重连。选择「自动 · MuMu 日常」恢复自动选择。']],
    ['Mirror MuMu emulator instances on Mac', 'Choose between two built-in H.264 profiles for a detailed single window or a lighter multi-instance setup.',
      ['Daily profile', 'Recognized MuMu devices without an explicit profile default to MuMu 日常. It leaves the long edge uncapped, allows up to 30 fps, targets 4 Mbps and enables audio.'],
      ['Multiple instances', 'MuMu 多开 limits the long edge to 1280 pixels, caps video at 15 fps, targets 2 Mbps and disables audio. These are preset limits. Actual throughput depends on the host and workload.'],
      ['Change a profile', 'Open Settings in the device window, choose the profile name at the top and save to reconnect. Select the automatic daily option to restore automatic selection.']]
  ],
  'guides/troubleshooting': [
    ['安卓投屏故障排查', '按现象检查连接、输入权限和音频。建议先在一台设备上确认问题，再调整其他窗口。',
      ['有画面但不能操作', '检查设备只读保护和所选方案。方案丢失时，应用可能自动进入只读状态。在投屏设置中选择有效方案后保存，单独开启的设备保护仍会生效。'],
      ['听不到声音', '先区分本地静音和音频采集。查看窗口音量、方案中的音频开关和「控制 → 完整诊断」显示的音频格式。录屏文件本身没有音轨。'],
      ['无线画面卡顿', '在「完整诊断」查看实收码率和帧率趋势。尝试靠近路由器，降低方案帧率或关闭音频采集，再通过 USB 对照测试。']],
    ['Troubleshoot Android mirroring on Mac', 'Check one device first to isolate input, audio and network problems before changing other windows.',
      ['Video works but input fails', 'Check both device protection and the selected profile. A missing profile can trigger read-only mode. Save a valid profile in projection settings. Independent device protection remains in effect.'],
      ['No sound', 'Check local mute, window volume, the profile audio capture switch and the audio format in full diagnostics. Saved MP4 recordings are silent.'],
      ['Wireless stutter', 'Check received bitrate and frame rate trends in full diagnostics. Move closer to the router, lower the frame rate or disable audio capture, then compare with USB.']]
  ],
  'changelog': [
    ['MetalCast 更新日志','按版本查看主要变动。安装或回退前，请从对应的发布页获取安装包和校验文件。'],
    ['MetalCast release notes','Browse changes by version. Download the package and checksums from the same release when upgrading or rolling back.']
  ],
  'about': [
    ['关于 MetalCast','MetalCast 是在 GitHub 上公开开发的 macOS 原生 Android 投屏工具，使用 MIT 许可证。',
      ['工作原理','Mac 端使用 Swift、SwiftUI 和 AppKit 构建。设备通过 ADB 接入，视频使用 VideoToolbox 解码，由 Metal 显示。'],
      ['报告问题','请在 GitHub Issues 说明应用版本、macOS 与 Android 版本、连接方式和复现步骤。公开前请移除序列号、网络地址、配对码和私人画面。']],
    ['About MetalCast','MetalCast is an open-source Android mirroring utility for macOS. Development takes place on GitHub under the MIT license.',
      ['How it works','The Mac app uses Swift, SwiftUI and AppKit. Devices connect through ADB. VideoToolbox decodes the video stream and Metal displays the frames.'],
      ['Report a problem','Include the app, macOS and Android versions, connection type and steps to reproduce in a GitHub issue. Remove serial numbers, network addresses, pairing codes and personal screen content first.']]
  ]
};
