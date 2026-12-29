# 从源码构建墨驿 · EinkSend

以下命令均从仓库根目录开始，在 macOS 终端运行。三个子项目可以独立构建。要实际传书，至少需要安卓接收端和一个苹果客户端。

## Android 接收端

准备 JDK 17、Android SDK Platform 34 和 Build Tools 34.0.0。脚本优先读取 ANDROID_HOME，默认使用 ~/Library/Android/sdk。测试还需要 Python 3。

```sh
bash Android/check.sh
bash Android/build.sh
```

在阅读器上安装 Android/local-build/EinkSend-debug.apk。首次运行脚本会生成仅供本地测试的密钥。不要公开 local-build，也不要使用该密钥签署正式版。不同签名不能直接覆盖安装，已有用户请保留原应用和数据。

## Mac

在 Apple 芯片 Mac 上安装 Xcode 并选用其开发工具。运行以下命令。

```sh
bash macOS/build-mac.sh
```

展开 macOS/EinkSend-Mac-1.0.zip，将「墨驿.app」放入「应用程序」并打开。此构建只做本机临时签名，未公证。Mac 应用使用目录中的 AppIcon.icns 和 Assets.car，分层图标源文件见 iOS/EinkSend.icon。

## iPhone 和 iPad

1. 使用支持 Icon Composer 的 Xcode（本次使用 27.3），在 Xcode 中登录自己的 Apple 账户。
2. 新建 iOS/Local.xcconfig，按下面示例填写。应用标识换成自己的唯一值，团队编号使用自己的 Team ID。此文件不提交。
3. 打开 iOS/EinkSend.xcodeproj，选择 EinkSend 和已配对的设备，检查三个目标的签名团队后运行。主应用、分享扩展和文件扩展共用同一个钥匙串组。更换标识后可能需要重新配对阅读器。

```xcconfig
EINKSEND_ID = com.example.yourname.EinkSend
DEVELOPMENT_TEAM = YOURTEAMID
```

工程默认使用分层图标。如果本机无法导出该图标，可在打开工程前执行以下命令。脚本会重建工程文件，先检测原生图标，再尝试兼容图标。请先保存手动修改，并把个人设置保留在 Local.xcconfig 中。

```sh
(cd iOS && python3 -B Project.py)
```

要恢复原生图标工程，执行 `(cd iOS && python3 -B Project.py --native)`。个人自动续签、设备登记与安装脚本不在本仓库内。
