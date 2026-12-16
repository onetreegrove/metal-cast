# MetalCast Helper

Mac 版使用仓库中已签名的 `Resources/MetalCastHelper.apk`。普通 macOS 构建无需 Android SDK。首次选择「创建分身」或「分身管理」时，确认后才会安装该 APK。

## 权限和边界

- 辅助程序通过 [Android 工作资料开通流程](https://developer.android.com/work/dpc/build-dpc)请求创建一个由它管理的工作资料。用户需在手机上完成授权。仅接受工作资料模式，未声明联网权限和额外设备管理策略。
- 安装、删除、重启和投屏由 Mac 端通过已授权的 ADB 连接执行。创建时使用现有包和系统工作资料的用户编号，无需修改目标 APK。工作资料与个人空间共享包版本，分别保存本地数据。
- Mac 读取工作资料前会核对父用户、管理员组件及解锁状态。若管理员不匹配、系统不提供对应命令或资料处于暂停状态，分身管理会受限。只有系统标明为克隆资料并能核对所属用户的原生分身才进入列表。
- 请保留已有的单位工作资料。移除整个工作资料会删除其中的应用和数据。删除单个分身请用应用管理中的「删除分身」。

## ReDroid 提示不支持加密

Helper 1.2 起，仅当品牌、产品和型号均匹配 ReDroid，当前用户是系统用户，只有个人空间且 Android 明确报告不支持存储加密时，才显示「查看未加密设置」。了解风险并选择「接受风险并继续」后，Helper 才会为本次工作资料设置请求 [EXTRA_PROVISIONING_SKIP_ENCRYPTION](https://developer.android.com/reference/android/app/admin/DevicePolicyManager#EXTRA_PROVISIONING_SKIP_ENCRYPTION)。仍须完成 Android 的系统确认。取消或重新进入时需要再次确认。

此选项不会给数据卷加密。能读取宿主机数据卷的人可能看到分身数据，请仅在可信的测试环境中使用。普通手机和已有工作资料不使用该选项。

## 构建与签名

使用 JDK 21、Android SDK Platform 35 和 Build Tools 35.0.0。在仓库根目录运行：

```sh
export ANDROID_SDK_ROOT="$HOME/Library/Android/sdk"
bash AndroidHelper/build.sh
```

可用 `ANDROID_JAR` 和 `BUILD_TOOLS` 分别指定平台库和工具目录。脚本会验证 APK 签名，并从打包结果生成 `Resources/MetalCastHelper.version`。发布时请同时包含 APK 和版本文件。首次构建会在本机 `~/Library/Application Support/MetalCast/HelperSigning` 创建 PKCS#12 密钥库和随机口令文件。可通过 `METALCAST_SIGNING_DIR` 指向安全存放的同一套签名文件。

请在仓库外备份签名文件并限制访问。更新辅助程序时应提高清单中的版本号，使用相同的密钥签名。换用新密钥构建的 APK 无法覆盖已安装版本。不要为解决签名冲突直接删除工作资料。

## 隔离测试

常规 `swift test` 使用模拟 ADB。另有一项端到端测试只允许名为 `MetalCastProbe` 的临时 Android 模拟器，测试会创建和移除离线测试应用的工作资料副本，向两个测试窗口输入固定文字，覆盖模拟器剪贴板。若已有较旧的同签名 Helper，测试还会更新它。请使用支持工作资料的空白 Android 14 ARM64 模拟器，确认下方序列号与实际相符。

```sh
bash AndroidHelper/build.sh --fixture
adb -s emulator-5578 install -r --user 0 Resources/MetalCastHelper.apk
adb -s emulator-5578 install -r --user 0 .build/CloneProbe.apk
adb -s emulator-5578 shell am start --user 0 -n com.justonetree.metalcast.helper/.MainActivity
```

在模拟器里走完系统工作资料设置，再运行

```sh
METALCAST_CLONE_EMULATOR=emulator-5578 swift test --filter liveAppClone
```

测试会让系统权限窗口停留 7 秒后按返回键，验证两块虚拟屏的画面解码、别名更新、点击计数、离线登录页跳转及中文输入的目标、重启分身后数据保留，以及删除分身后原窗口仍可操作。测试包使用单独的临时签名，不会随 Mac 版分发。
