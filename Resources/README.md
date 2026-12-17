# 可选的本地资源

公开源码不含 BIN、NTM、APK、IPA 或仿真磁盘。用模拟器可以编译和查看 App，不需要固件文件；使用文件库时，可从 iOS「文件」选择自己持有且知道来源的文件。

需要给自己的开发版内置文件时，放到 `Resources/` 后运行 `python3 project.py` 再构建。目录资源按程序中固定的大小和 SHA-256 核对；未能匹配的文件不要冒充内置文件。新加的资源与本机工程引用不应提交到公共仓库。

- MIOS 发布文件：https://github.com/ampm801031-ux/ninebot-tft-miui-firmware/releases
- 原厂恢复参考来源和固定哈希见 `App/FirmwareCatalog.swift`。其中仅可检查的条目不可当成可恢复包。
- 小哈 QEMU 试验固件不在此仓库，也不是可刷实车的发布文件。
