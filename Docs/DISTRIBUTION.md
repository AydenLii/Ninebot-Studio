# iOS 分发

仓库名：`Ninebot-Studio`。源码不收录固件。首发未签名 IPA 单独附带 [11 份固件](BUILT-IN-FIRMWARE.md)，不带仿真镜像、私人签名或登记设备信息。用户自行导入当地合法持有的兼容文件；第三方固件的再分发另按上游许可处理。可以连接、读取状态、检查文件和预览配色；可自行导入可识别的彩屏固件，阅读风险后手动确认刷写；支持手动选择 DIS / TFT 写入、主题写入、把手灯静态调色和电池标称电压和容量档位设置。仅按真实电池铭牌设置，跨电压档位未实车验证。车型、来源及版本仅作提示，保留主动确认和传输错误处理。

## 本项目的公开安装方式

项目没有对外分发证书。首发采用 GitHub 源码与未签名 IPA，自行签名安装；不会提交苹果审核或公开私人开发包。普通用户优先按 [安装指南](INSTALL-IPA.md) 用 Xcode 和自己的 Apple 账号运行。

## 各发行渠道的差别

- **App Store**：用户用 iPhone 搜索或打开应用链接安装。不需要登记用户设备、手动签名，也没有 TestFlight 单个测试构建的 90 天期限。维护者需具备 Apple Developer Program 分发资格，配置 App Store Connect、隐私信息和审核资料，并通过苹果审核。是否批准及上架地区由苹果流程决定。
- **公开 TestFlight**：用户安装 TestFlight，打开公共邀请链接安装预览。首个向外部测试人员开放的构建需要审核，每个构建可测试最多 90 天，过期要提交新构建。适合限时测试，不适合作为长期下载地址。
- **GitHub**：发布源码、文档或明确标记的未签名构建。现有私人开发签名只适用已登记设备，不能当通用安装包上传。未签名 IPA 仅供会自行签名的开发者，不能直接点开安装。

## 维护范围

不提供个别车型兼容承诺、代刷、救砖或持续更新承诺。普通用户安装渠道与实验固件资料分开；公开版保留彩屏固件手动刷写；识别文件不保证实车兼容。见[兼容性](COMPATIBILITY.md)和[免责声明与下架联系](LEGAL.md)。

Apple 官方说明：[开发者会员](https://developer.apple.com/help/account/membership/program-enrollment) · [TestFlight 的有效期](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/) · [邀请外部测试人员](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers)
