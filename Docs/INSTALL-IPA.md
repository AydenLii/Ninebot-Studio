# iOS 测试版安装

GitHub 提供源码和 **未签名 IPA**。未签名 IPA 是给已有签名流程的人准备的，不能直接在 iPhone 上点开安装。没有付费开发者账号的用户，建议在 Mac 用 Xcode 和自己的 Apple 账号从源码安装。

## 推荐：用自己的 Apple 账号安装

1. 下载或克隆源代码，解压后用 Xcode 打开 `Ninebot.xcodeproj`。
2. 在 **Xcode → Settings → Accounts** 添加自己的 Apple 账号。
3. 选择 **Ninebot** 目标的 **Signing & Capabilities**，勾选 **Automatically manage signing**，在 **Team** 选择自己的 **Personal Team**。若提示 Bundle ID 不可用，改成自己的唯一标识，例如 `com.yourname.ninebotstudio`。
4. 将 iPhone 连到 Mac，解锁并按提示信任电脑。设备要求时，启用「设置 → 隐私与安全性 → 开发者模式」，重启后确认。
5. 在 Xcode 选中实际的 iPhone，按 **⌘R** 安装和启动。日后继续用同一个 Bundle ID，可保留该 App 的本地数据。免费 Personal Team 的描述文件通常在签发 7 天后到期，届时回到 Xcode 再运行一次。

[Apple 关于个人账号和签名有效期的说明](https://developer.apple.com/help/account/basics/about-your-developer-account/)

## 使用 Mac 安装已签名的 IPA

1. 用数据线将 iPhone 接到 Mac。解锁 iPhone，按提示信任这台电脑。
2. 开发签名包需要在 iPhone 开启「设置 → 隐私与安全性 → 开发者模式」。按提示重启并确认。如果还没看到这个开关，先在 Xcode 配对 iPhone，再回设置查看。
3. 在新版 Xcode 里打开 **Xcode → Open Developer Tool → Device Hub**，选中实际的 iPhone，通过安装 App 的按钮选择 `.ipa`。旧版 Xcode 的入口通常是 **Window → Devices and Simulators → Devices → Installed Apps → ＋**。也可使用 Mac 上的 [Apple Configurator](https://support.apple.com/guide/apple-configurator-mac/welcome/mac)。
4. 在 iPhone 主屏幕打开 Ninebot Studio。首次使用建议在停车状态下，只检查连接和读取车辆信息。

## 常见问题

| 情况 | 怎么处理 |
| --- | --- |
| iPhone 点开 IPA 没有安装按钮 | 把 IPA 放到 Mac，用上面的方式安装。 |
| Mac 看不到 iPhone | 解锁手机、换一根支持数据的线，确认已信任电脑。 |
| 安装失败或突然不能启动 | 检查设备是否列入测试包的描述文件，以及签名是否仍有效。设备未登记或签名过期时，需要换一份适用于该设备的签名包。 |
| 不属于原测试设备 | 在 Xcode 打开 `Ninebot.xcodeproj`，在 **Signing & Capabilities** 下选自己的开发团队和 Bundle ID，选中 iPhone 后运行。使用不同 Bundle ID 会作为另一份 App 安装，不会自动接续旧 App 的本地数据和配对信息。 |

更新时可先尝试覆盖安装签名兼容的版本，不必为排错先卸载旧版。卸载可能丢掉保存在 App 内的文件和设置。模拟器请直接从 Xcode 构建，不能安装为实体 iPhone 签出的 IPA。

Apple 官方文档：[在设备上安装 App](https://developer.apple.com/documentation/xcode/managing-apps-on-devices) · [开启开发者模式](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) · [分发到已登记的开发设备](https://developer.apple.com/documentation/xcode/distributing-apps-to-your-development-devices)
