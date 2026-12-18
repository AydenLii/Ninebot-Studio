<img src="Assets.xcassets/AppIcon.appiconset/Ninebot.png" width="112" alt="Ninebot Studio">

# Ninebot Studio

面向部分九号电动两轮车 TFT 彩屏仪表的非官方 iOS 工具。连接车辆后可读取仪表与电池数据、管理仪表主题；固件和主题文件也可以在不连车时先检查。

**v0.4.0 · iOS 16+ · SwiftUI · [兼容性](Docs/COMPATIBILITY.md) · [MIT](LICENSE)**

**下载和安装**：到 [Releases](https://github.com/AydenLii/Ninebot-Studio/releases) 下载未签名 IPA，按 [iOS 安装指南](Docs/INSTALL-IPA.md) 自行签名安装（Mac 用 Xcode；没有 Mac 可在 Windows 用 AltStore Classic）。也可以用 Xcode 从源码运行。Release 的未签名 IPA 内置 [11 份固件](Docs/BUILT-IN-FIRMWARE.md)。自行签名安装后，在「固件」页直接选用，也可以从 iPhone「文件」导入。源码构建版不内置固件。

<p>
  <img src="Docs/media/firmware-library.png" width="240" alt="固件文件库，区分 MIOS 发布版、旧版和小哈仿真包">
  <img src="Docs/media/themes.png" width="240" alt="仪表主题页，可先选择主题，再连接仪表">
</p>

<sub>iPhone 模拟器截图。刷写前请核对仪表型号和原固件，并阅读风险提示。请停车后操作。</sub>

## 功能

| 模块 | 功能 |
| --- | --- |
| 车辆 | 扫描、配对及重连；查看原车计量器电量、仪表信息和历史读数 |
| 主题 | 导入、上传、切换、删除主题 |
| 文件库 | 按来源和用途区分固件、主题及仿真包；检查文件类型与 SHA-256，保存本地副本 |
| 固件与诊断 | 检查彩屏固件文件、手动选择 DIS / TFT 写入路径、导出脱敏日志 |

车辆页还支持把手灯静态调色和电池标称电压（48 / 60 / 72 V）与容量档位设置。设置写入电量计档位，并非改变电池实际输出电压；跨电压档位尚未验证实车。写入需主动确认；车型、来源与版本仅作提示。通信、文件格式、连接会话及设备回包仍须有效。

## 仪表兼容性

主要参考部分 **5 英寸九号 TFT 彩屏**，例如配备同平台仪表的 Mz MAX 2025。屏幕尺寸只用于初筛；刷写前须核对仪表硬件料号、平台和原固件版本。同一车型的不同批次不一定使用相同仪表。详见[兼容性说明](Docs/COMPATIBILITY.md)。

能看到刷写入口不代表适配你的仪表。App 不会自动为仪表增加小哈电量显示。

## 开始使用

1. 停车并保持仪表通电，打开 App，扫描和连接自己的车辆；首次配对按 App 和仪表提示操作。
2. 先验证能读取车辆信息。再到「固件」选择内置包或本地文件；可识别的彩屏 OTA 走彩屏页，其他可传输文件须手动选择模块。
3. 认不出硬件、文件来历不明或没有可靠恢复办法就不要刷。决定刷写后保持供电和连接，不要切出 App；失败先看日志，不要盲目重刷。

没有公共 TestFlight 或 App Store 安装链接。[签名与安装说明](Docs/INSTALL-IPA.md) · [兼容性与目前未验证的项目](Docs/COMPATIBILITY.md)

## 构建与测试

在 macOS 上用 Xcode 打开 `Ninebot.xcodeproj`，选择 **Ninebot** 方案和 iPhone 模拟器运行。真机开发请使用自己的 Bundle ID 和开发签名。

```sh
swift test     # Swift 协议层测试，无需车辆或固件
bash test.sh   # macOS 离线回归；没有第三方样本时跳过对应文件测试
```

应用和协议实现位于 `App/`，协议测试位于 `Tests/`，本机回归位于 `Checks/`。

公开源码不包含固件、主题包、IPA、签名资料或仿真磁盘。可通过 iOS 的「文件」选择自己持有的文件，或参阅[本地资源说明](Resources/README.md)。

## 免责声明与下架

本项目为非官方实验工具，按现状提供。只操作有权管理的车辆；硬件或恢复方式未确认时不要刷写。收到经核验的九号官方或权利人下架通知后，维护者将立即停止分发并移除相关内容。详见[项目声明与下架联系](Docs/LEGAL.md)。

## 致谢

- [JiuJiuyu77 / NinebotDebug-iOS](https://github.com/JiuJiuyu77/NinebotDebug-iOS) 提供了 iOS 版蓝牙连接、配对与车辆识别的代码基础。
- [EVWD1337 / NinebotDebug](https://github.com/EVWD1337/NinebotDebug) 的 Android 实现和参考资料用于核对蓝牙通信、TFT Wi-Fi 传输及原厂参考包。
- [ampm801031-ux / ninebot-tft-miui-firmware](https://github.com/ampm801031-ux/ninebot-tft-miui-firmware) 提供 MIOS 固件发布、主题资源及相关资料。

感谢上述项目的作者与贡献者。保留上游版权与许可声明；本仓库的 MIT 许可不覆盖第三方固件、主题或商标。详见[第三方说明](THIRD_PARTY_NOTICES.md)。
