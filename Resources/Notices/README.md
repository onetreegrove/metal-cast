# MetalCast 随附资源

MetalCast 自有代码使用 MIT 许可证。应用内可在 Contents/Resources/Notices 找到许可正文和第三方声明。第三方组件沿用各自许可。SHA256SUMS.txt 中的路径以仓库根目录为准。

| 组件 | 来源 | 声明 |
| --- | --- | --- |
| adb 33.0.2-8557947 | [Google Android Platform Tools for Mac](https://dl.google.com/android/repository/platform-tools_r33.0.2-darwin.zip) 中的 platform-tools/adb | 同一存档的 adb-NOTICE.txt，原名 NOTICE.txt |
| scrcpy-server 4.1 | [Genymobile 发布文件](https://github.com/Genymobile/scrcpy/releases/tag/v4.1) | Apache 2.0，见 scrcpy-LICENSE.txt |
| mumu-server.jar 和 wireless-server.jar | [scrcpy 4.1 源码](https://github.com/Genymobile/scrcpy/archive/refs/tags/v4.1.tar.gz)，修改记录和构建脚本在仓库 AndroidHelper 下 | 各 JAR 内的 LICENSE 和 NOTICE，应用另附 mumu-NOTICE.txt 和 wireless-NOTICE.txt |
| keymap 中的五份 JSON | [QtScrcpy 对应版本](https://github.com/barry-ran/QtScrcpy/tree/f90e2259ea6745c30fc242f501a0210771288f8a/keymap) | Rankun，Apache 2.0，见 QtScrcpy-LICENSE.txt |
| MetalCastHelper.apk | 本仓库 AndroidHelper/src，版本见 MetalCastHelper.version 和 AndroidManifest.xml | MetalCast 自有代码 |

构建校验可运行 bash scripts/verify-android.sh。Android 辅助包有独立的 Android 签名，macOS 应用仅作 ad-hoc 签名。
