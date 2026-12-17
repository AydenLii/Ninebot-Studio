# iOS 下载与安装

GitHub 提供源码和 **未签名 IPA**。未签名 IPA 是给已有签名流程的人准备的，不能直接在 iPhone 上点开安装。有 Mac 可以用 Xcode 从源码安装；没有 Mac 但有 Windows，推荐用 AltStore Classic 自行签名。两种方式都可用自己的免费 Apple 账号。

## 推荐：用自己的 Apple 账号安装

1. 下载或克隆源代码，解压后用 Xcode 打开 `Ninebot.xcodeproj`。
2. 在 **Xcode → Settings → Accounts** 添加自己的 Apple 账号。
3. 选择 **Ninebot** 目标的 **Signing & Capabilities**，勾选 **Automatically manage signing**，在 **Team** 选择自己的 **Personal Team**。若提示 Bundle ID 不可用，改成自己的唯一标识，例如 `com.yourname.ninebotstudio`。
4. 将 iPhone 连到 Mac，解锁并按提示信任电脑。设备要求时，启用「设置 → 隐私与安全性 → 开发者模式」，重启后确认。
5. 在 Xcode 选中实际的 iPhone，按 **⌘R** 安装和启动。日后继续用同一个 Bundle ID，可保留该 App 的本地数据。免费 Personal Team 的描述文件通常在签发 7 天后到期，届时回到 Xcode 再运行一次。

[Apple 关于个人账号和签名有效期的说明](https://developer.apple.com/help/account/basics/about-your-developer-account/)

## 没有 Mac：Windows 用 AltStore Classic

1. 从 [GitHub Releases](https://github.com/AydenLii/Ninebot-Studio/releases/latest) 下载 `Ninebot-Studio-iOS-…-unsigned.ipa`（不要选 Source code ZIP）。把 IPA 保存到 iPhone 的「文件」。
2. 在 Windows 按 [AltStore 官方安装指南](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows) 安装 AltServer 和所需的 Apple 组件。用数据线连接并解锁 iPhone，点「信任」，从 AltServer 菜单选择 **Install AltStore → 你的 iPhone**，使用你自己的 Apple 账号。
3. 按 AltStore 和 iPhone 的提示完成信任；如需开启[开发者模式](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)，在「设置 → 隐私与安全性」开启，重启后确认。打开 iPhone 上的 **AltStore → My Apps → ＋**，选择刚保存的 IPA。若安装找不到 AltServer，保持电脑运行 AltServer 并先用数据线连接。
4. 使用免费 Apple 账号签出的 App 通常 **7 天到期**。到期前让 iPhone 连到运行 AltServer 的电脑，在 **My Apps → Refresh All** 续签；不必先卸载。具体参见 [AltStore 的刷新说明](https://faq.altstore.io/altstore-classic/your-altstore)。

如果已经在用 [Sideloadly](https://sideloadly.io/)，也可以在 Windows 导入同一个未签名 IPA，用自己的 Apple 账号签名后安装。两者都是第三方工具，请从官方站点下载，不使用别人提供的共享证书或来路不明的签名服务。本项目没有逐个验证所有 Windows／iOS 组合，不保证各工具在每台设备上都能安装。

**只有 iPhone、没有可用电脑**：目前没有 App Store、TestFlight 或网页一键安装。直接点 Releases 的未签名 IPA 不会安装；建议借用一台自己的账号可登录的 Windows 或 Mac。

## 使用 Mac 安装已签名的 IPA

1. 用数据线将 iPhone 接到 Mac。解锁 iPhone，按提示信任这台电脑。
2. 开发签名包需要在 iPhone 开启「设置 → 隐私与安全性 → 开发者模式」。按提示重启并确认。如果还没看到这个开关，先在 Xcode 配对 iPhone，再回设置查看。
3. 在新版 Xcode 里打开 **Xcode → Open Developer Tool → Device Hub**，选中实际的 iPhone，通过安装 App 的按钮选择 `.ipa`。旧版 Xcode 的入口通常是 **Window → Devices and Simulators → Devices → Installed Apps → ＋**。也可使用 Mac 上的 [Apple Configurator](https://support.apple.com/guide/apple-configurator-mac/welcome/mac)。
4. 在 iPhone 主屏幕打开 Ninebot Studio。首次使用建议在停车状态下，只检查连接和读取车辆信息。

## 常见问题

| 情况 | 怎么处理 |
| --- | --- |
| iPhone 点开 IPA 没有安装按钮 | 未签名包要先签名：Windows 看 AltStore Classic，Mac 看 Xcode。 |
| Mac 看不到 iPhone | 解锁手机、换一根支持数据的线，确认已信任电脑。 |
| 安装失败或突然不能启动 | 检查设备是否列入测试包的描述文件，以及签名是否仍有效。设备未登记或签名过期时，需要换一份适用于该设备的签名包。 |
| 不属于原测试设备 | 在 Xcode 打开 `Ninebot.xcodeproj`，在 **Signing & Capabilities** 下选自己的开发团队和 Bundle ID，选中 iPhone 后运行。使用不同 Bundle ID 会作为另一份 App 安装，不会自动接续旧 App 的本地数据和配对信息。 |

更新时可先尝试覆盖安装签名兼容的版本，不必为排错先卸载旧版。卸载可能丢掉保存在 App 内的文件和设置。模拟器请直接从 Xcode 构建，不能安装为实体 iPhone 签出的 IPA。

Apple 官方文档：[在设备上安装 App](https://developer.apple.com/documentation/xcode/managing-apps-on-devices) · [开启开发者模式](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) · [分发到已登记的开发设备](https://developer.apple.com/documentation/xcode/distributing-apps-to-your-development-devices)
