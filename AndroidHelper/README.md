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

## 无设备校验与隔离验收

在仓库根目录运行 `bash scripts/verify-android.sh /path/to/scrcpy-4.1.tar.gz`。省略路径会下载并校验固定版本的源码。JDK 21 搭配 Android 平台 35、37.2 和 Build Tools 35.0.0、37.0.0。Helper 的独立路径可用 `HELPER_ANDROID_JAR`、`HELPER_BUILD_TOOLS` 指定，两套服务端使用 `ANDROID_JAR`、`BUILD_TOOLS`。校验会编译 Helper、运行 ReDroid 条件测试、核对 APK 签名证书与版本，并重建比对两个服务器 JAR。无需访问私钥，不会安装 APK 或更新 Resources。若更换证书，先评估旧安装的兼容性。

`bash scripts/test-offline.sh --filter 'ADBAppProfileTests|AppManagerTests'` 使用模拟 ADB。工作资料创建、升级、个人空间隔离和删除仍需人工验收。只在无个人数据、支持工作资料的独立测试模拟器快照上操作。

1. 记录系统版本、主用户以及已有资料，确认目标没有单位工作资料。安装同签名旧版 Helper，再通过 MetalCast 的提示升级，核对包名、版本与原有数据。
2. 运行 `bash AndroidHelper/build.sh --fixture` 生成临时签名的 `.build/CloneProbe.apk`。通过应用管理安装到个人空间，按系统提示创建工作资料和测试分身。
3. 分别在个人应用和分身输入不同内容，重启后核对数据归属、别名、暂停和锁定状态。开启只读，核对安装、卸载、新增及删除均不可用。
4. 解除测试设备的只读后，仅删除测试分身，确认个人应用数据保留。回退整个模拟器快照，保留测试结论。不要在日用设备移除工作资料。
