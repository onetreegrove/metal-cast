# MetalCast 安装、升级与发布验证

当前源码版本见 [VERSION](../VERSION)。请从 [GitHub 发布页](https://github.com/onetreegrove/metal-cast/releases) 获取已发布的安装包。若暂无安装包，可以[从源码构建](../README.md#构建与运行)。Universal 包包含 arm64 和 x86_64 两个架构，保留本地 ad-hoc 签名，不使用 Developer ID，不提交 Apple 公证。最低系统版本为 macOS 13，兼容性实测范围见末尾。

## 首次安装与早期构建迁移

本次正式版从 1.0.0 起编号。早期构建可能使用相同或更高的版本号，应用内检查只提示更高版本。请手动从本次发布页下载安装包和校验文件。已安装旧包时先退出并备份，切勿同时运行新旧副本。首次安装可直接从第 3 步开始。

1. 结束录屏和自动操作。等文件任务完成，核对所有待确认的上传并保留本机原件。关掉所有设备窗口后从菜单栏退出 MetalCast，确认应用已经退出。
2. 单独保留旧应用和原下载包。如果已有配置，备份下述数据到仅本人可访问的目录。开发者签名材料单独保管，不要把整个应用支持目录交给他人。
3. 从同一可信来源取得安装包及校验文件。在包含两份包的目录运行 `shasum -a 256 -c SHA256SUMS.txt`。只有一份包时用 `shasum -a 256 文件名` 比对对应行。校验不符或来源不明时停止安装。
4. 将 DMG 中的 MetalCast.app 或 ZIP 解出的应用放到「应用程序」。macOS 可能阻止打开未公证的下载应用。请按[Apple 安全打开应用说明](https://support.apple.com/zh-cn/102445)评估提示。不建议修改系统全局安全设置。
5. 首次打开时核对菜单栏、投屏方案、设备只读和键位，再连接已授权设备。先用只读投屏检查首帧、窗口重开、旋转与静音。确认设备和当前 Android 用户无误后再开启控制。

| 备份内容 | 位置及注意事项 |
| --- | --- |
| 设备配置、只读、方案、窗口布局、快捷设置 | 应用退出后使用 `defaults export com.justonetree.MetalCast /绝对路径/MetalCast.plist`。全新安装可能没有该域。 |
| 自定义键位、连点及宏 | `~/Library/Application Support/MetalCast/` 下的 `keymap/` 和 `autoclick/`。脚本可能包含私人文本。 |
| 文件恢复记录 | 同一目录的 `file-transfer-ledger.json`、`.bak` 副本及相关恢复记录应一起留存。新旧版本不要共用正在变动的账本。 |
| 截图、录屏与下载 | 从设置和任务记录确认实际目录，另行备份。 |

**需要回退时**，先停用新版本并另外保存它产生的数据和未完成记录。旧应用仅使用升级前的副本，优先在独立 macOS 用户或测试环境还原。不要将旧账本覆盖到仍有待确认上传的目录，也不要用旧应用写入新版配置。恢复偏好设置前核对备份时间、设备只读状态和目标用户。Android 工作资料及其中的数据不随 Mac 应用回退。

## 使用提示

- 「偏好设置 → 关于与更新」支持查看当前版本、手动检查 GitHub 发布信息和管理更新提醒。默认仅检查正式版，可选择包含预发布版。安装需手动完成。
- 上传时记录实际发送的字节数和 SHA-256。回执丢失后，选择「文件管理 → 清理账本 → 核对结果」。同名文件缺失、内容不同、旧记录没有摘要或设备无法计算摘要时，保留任务并提示。核对大文件可能需要更久。请勿直接删除本机源文件。
- 本地写入失败会暂停上传。释放空间或修复权限后可点「重试账本写入」，再次核对。若文件被外部修改或原始数据损坏，请先保留原件，退出后从可信备份恢复。
- **同一 Mac 用户请只运行一个 MetalCast 实例。** 多个进程同时使用上传账本可能导致恢复记录丢失，或将仍在进行的任务标为待清理。请在退出应用后再替换账本或备份。
- 录屏支持编码器时间戳重置，保持正向时间间隔。写入中断、丢帧或录屏结束失败会给出提示。零重编码 MP4 仅含画面，不包含通话或设备音频。
- 群控的触控、滚轮和导航键同步单独开启，默认关闭。按不同画面的相对坐标映射，操作前核对每个跟随窗口。切换主控后需重新开启。工作台支持批量平铺、显示、最小化和停止录屏或自动操作。
- 无线真机可按本次投屏开启持续重连。身份、用户、投屏设置、授权或 ADB 服务代次有变化时需手动确认。更换传输 ID 后可能新开设备窗口，旧窗口保留原草稿。等待期间可在控制中心取消。
- 「完整诊断」显示最近一分钟帧率、码率及解码指标。MuMu 桌面启动较慢的应用时会补查焦点。静态画面有时没有新帧，不代表连接已中断。

## 构建、故障测试与验收

在装有 Swift Testing 的 Xcode、macOS 和 Metal 设备上运行。Android 校验工具见[辅助程序文档](../AndroidHelper/README.md)。升级回归直接读取 v1.1.0 对应的固定提交 `65cb312e12244a32439627fcbd9ae6788ca5ad5a` 中的键位和解码器，无需旧标签。浅克隆缺少该提交时，可运行 `git fetch --unshallow --no-tags origin` 补齐历史。

```bash
bash scripts/test-release.sh
bash scripts/test-upgrade-history.sh
bash scripts/test-full-disk.sh
bash scripts/test-offline.sh
METALCAST_MOCK_RENDERER=1 bash scripts/test-offline.sh --no-parallel
bash scripts/verify-android.sh /path/to/scrcpy-4.1.tar.gz
```

使用独立、干净的 Git 检出目录打包。先移走旧制品，脚本会拒绝覆盖同名 DMG、ZIP 或校验文件。检查脚本只读挂载镜像，并在退出时卸载。

```bash
version=$(cat VERSION)
bash build_app.sh --universal --package --version "$version"
bash scripts/verify-package.sh "$version" "$(git rev-parse HEAD)"
```

所有分支推送都运行 CI。先串行运行包括窗口和模拟投屏的全量离线回归，再并行复测 ADB 套接字、传输完整性及账本恢复。全量并行命令保留用于本地压力测试。无 Metal 的运行器上仅隐藏窗口的模拟设备可以只解码，不验证 GPU 渲染。

### 自动发布

更新 `VERSION` 和 `CHANGELOG.md` 后提交，推送与版本一致的 `vX.Y.Z` 或 `vX.Y.Z-rc.N` 标签即可触发 Release MetalCast。也可手动选择对应标签，填写相同版本号。仅推送分支不会发布。

CI 通过后，工作流构建并校验 Universal DMG 和 ZIP。运行器没有 Metal 设备时仅跳过 GPU 实测并记录警告。最后的发布任务单独获得写入权限，下载本次验证的制品，重新核对标签、版本和 SHA-256，再自动创建 GitHub Release，附带两个安装包和 `SHA256SUMS.txt`。正式版标记为 Latest，RC 标记为预发布版。查询失败、版本已存在、标签移动或校验失败时中止，不覆盖已有发布。

### 指定设备复测

先用 `Resources/adb devices -l` 核对目标。将下方变量替换为同一时刻的传输 ID 和序列号，按相同顺序填写，多个值用英文逗号分隔。长测使用独立偏好、隐藏窗口、空控制消息，默认不采集音频、不改变屏幕电源状态、不启用剪贴板。双路会切换本地群控状态。建议独立检出运行，以便并行文件测试。

```bash
METALCAST_CONTROL_TRANSPORTS="$IDS" METALCAST_CONTROL_SERIALS="$SERIALS" \
  METALCAST_WIRELESS_SECONDS=1800 swift test --filter MirrorTransportTests/controlSoak
```

另设 `METALCAST_SOAK_RECOVERY=1` 可在计时前让无线真机连续两次走断流恢复流程。此项会重新启动本次投屏并核对设备身份，不会切换系统网络。

文件测试必须另选允许写入的单台测试设备。仅操作 Download 下本次生成的随机名称，主动关闭一条上传提交连接，验证重新连接后的内容。若未能清理，按日志前缀手动核对，不批量删除其他暂存目录。

```bash
METALCAST_REAL_DEVICE_TEST=1 METALCAST_FILE_SERIAL="$TEST_SERIAL" METALCAST_FILE_TRANSPORT="$TEST_ID" \
  METALCAST_FILE_LARGE=1 METALCAST_FILE_INTERRUPT=1 \
  swift test -c release --filter ADBRealDeviceSmokeTests/endToEndRealDeviceSmoke
```

## 仍需外部验收

- 在干净 Mac 分别下载、安装 DMG 和 ZIP，记录实际系统警告、首次启动、菜单栏与 ADB 授权。用真实旧版配置原地升级并验证回退。补测 Intel 和 macOS 13。当前仅在 Apple Silicon 上运行，独立副本验证数据兼容性。
- 物理 USB 转无线、两台 Android 真机、较旧 Android 系统、弱网和系统睡眠唤醒。请记录首帧耗时、异常中断与退出后残留隧道。模拟器和模拟故障只能验证相应路径。
- 在空白测试环境验收同签名 Helper 升级、工作资料创建、跨用户隔离与删除。详见[隔离验收](../AndroidHelper/README.md)。仅使用已获授权的测试数据做触控和音频端到端验证。
- 报告问题时附版本号、提交、系统与设备型号、连接方式、复现步骤、出现时间、单窗诊断及错误提示。可在[项目问题页](https://github.com/onetreegrove/metal-cast/issues)反馈。先隐去序列号、IP、文件路径、账号等个人信息，不提交剪贴板内容、密钥、完整配置或个人录屏。

项目许可证及随包来源见 [MIT 许可](../LICENSE)和[第三方声明](../Resources/Notices/README.md)。
