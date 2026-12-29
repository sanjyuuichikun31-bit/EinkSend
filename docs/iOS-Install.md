# 在 iPhone 或 iPad 上自签安装墨驿 · EinkSend 1.0

桌面和系统分享菜单显示「墨驿」，Xcode 中的工程和方案仍叫 EinkSend。

这份指南供本人设备测试使用。需要 Mac、支持 Icon Composer 且兼容设备系统的 Xcode、Apple 账户，以及 iOS / iPadOS 16 或更新系统的设备。首次配对请准备数据线。没有 Mac 的用户暂时无法按本指南安装。请勿向他人提供密码、验证码、证书或私钥。

## 1. 下载并打开工程

1. 在 Mac 上[下载仓库源码](https://github.com/sanjyuuichikun31-bit/EinkSend/archive/refs/heads/main.zip)并解压。要复现特定版本，请从对应发布页下载 Source code (zip)。
2. 打开 Xcode，在 Settings → Accounts 或 Apple Accounts 登录自己的 Apple 账户。免费账户选择自己的 Personal Team。
3. 在解压后的 iOS 目录新建纯文本文件 `Local.xcconfig`，确保文件名没有多余的 .txt 后缀。填入下面一行，将后缀换成自己独有的随机字母和数字。请保留这个标识，后续续签继续使用。

```xcconfig
EINKSEND_ID = com.example.einksend.a7f29replace
```

4. 打开同目录下的 `EinkSend.xcodeproj`，点击左侧蓝色工程图标。在 TARGETS 下依次选中 **EinkSend、Share、Files**。在 Signing & Capabilities 中启用 Automatically manage signing，三个目标都选同一个 Team。主应用用上述标识，两个扩展自动追加 `.share` 和 `.files`。若已知 Team ID，可按[构建说明](Build.md)直接写入本地配置。
5. 不要把个人配置或带有团队信息的工程文件提交到公开仓库。

## 2. 安装到设备

1. 用数据线连接并解锁设备，按系统提示信任这台 Mac。Xcode 顶部选择 **EinkSend** 方案和自己的真机，等待配对完成。
2. 如系统要求，在设备「设置 → 隐私与安全性 → 开发者模式」开启并按提示重启、确认。选项未出现时先完成 Xcode 配对。
3. 在 Xcode 按 ⌘R。若设备提示开发者未受信任，进入「设置 → 通用 → VPN 与设备管理」，核对后仅信任自己的开发者身份。
4. 打开应用，允许本地网络访问。让阅读器和手机连接同一 Wi-Fi，在安卓接收端点「添加设备」，用手机扫码配对。选一本小 EPUB 测试。再从系统「文件」里分享一本书，确认分享扩展可用。详见[使用手册](Guide.md)。

## 3. 到期与常见问题

- **免费签名到期**　Personal Team 的描述文件签发后 7 天到期。保留原工程、Team 和标识，再次连接后按 ⌘R 重新签名安装。先不要删除旧应用，以免丢失本机设置。
- **标识被占用**　首次安装时更换 EINKSEND_ID 的随机后缀，检查三个目标是否同步更新。更换标识可能需要重新配对。
- **签名或钥匙串报错**　先检查三个目标是否使用同一团队和同一主标识。若 Xcode 明确提示当前团队不支持所需能力，请以实际提示为准，不能保证所有免费账户都可完成签名。
- **图标编译失败**　按[构建说明](Build.md)检查图标工具链。重建工程会覆盖手动修改，之后需重新检查三个目标的 Team。

Apple 参考资料：[会员类型与免费签名限制](https://developer.apple.com/support/compare-memberships/) · [开发者模式](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
