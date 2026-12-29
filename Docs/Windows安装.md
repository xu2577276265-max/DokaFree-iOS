# 用 Windows 把 Doka Free 装到 iPhone

准备一台能联网的 Windows 电脑、一根可传数据的 USB 线、运行 iOS 16 或更高版本的 iPhone 和自己的 Apple 账户。使用 **AltStore Classic** 可以免费自签，无需 Mac。安装和续签需要联网，照片分析在手机上完成。

## 1. 拿到安装包

从你自己的 GitHub 仓库进入 **Actions**，选中对应提交的成功构建，在 **Artifacts** 下载 `DokaFree-iOS-IPA`。解压下载的 ZIP，保留内部的 `DokaFree-unsigned.ipa`。如果已经拿到这个文件，直接进行下一步。

**不要再解压 IPA。** 它还没有个人签名，直接在 iPhone 上点开不会安装。源代码 ZIP 和模拟器版 App 也无法代替它。

## 2. 首次配置 AltStore Classic

1. 在电脑上打开 [AltStore 的 Windows 安装页](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)。按该页下载 Microsoft Store 版 iTunes 和 Windows 版 AltServer。当前安装说明已取消 iCloud 依赖。
2. 解压 AltInstaller，运行安装程序，再以管理员身份打开 AltServer。确认 Windows 任务栏托盘出现菱形图标。
3. 用 USB 连接自己的 iPhone，解锁并确认信任这台电脑。在 iTunes 登录，确认可以看到手机。若希望以后无线续签，可在设备摘要中启用 Wi-Fi 同步。
4. 点击 AltServer 托盘图标，选 **Install AltStore → 你的 iPhone**。在本机亲自完成 Apple 账户登录和双重认证。密码、验证码和签名证书都不要发给他人，也不要写入 GitHub 或构建脚本。
5. 在 iPhone 打开 **设置 → 通用 → VPN 与设备管理**，核对并信任自己账户对应的开发者。iOS 16 及以上还需要进入 **设置 → 隐私与安全性 → 开发者模式**，阅读风险提示后自行决定是否开启，按提示重启并再次确认。[Apple 对开发者模式的说明](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)

## 3. 签名并运行

1. 保持电脑上的 AltServer 运行和 USB 连接。把 IPA 放到 iPhone 的“文件”中。也可以直接在 iPhone 上登录 GitHub，在 Safari 下载构建产物，然后到“文件”轻点 ZIP 解压。
2. 在 iPhone 打开 AltStore Classic，进入 **My Apps → ＋**，选择 `DokaFree-unsigned.ipa`，按提示用同一 Apple 账户签名。等 Doka Free 出现在应用列表中。
3. 打开 Doka Free，允许使用相机，保存照片时允许添加到相册。开启飞行模式并关闭 Wi-Fi，再拍一张带字的物品，查看 AI 分析与文字识别。美学评分需要 [iOS 18 或以上](https://developer.apple.com/documentation/vision/vnimageaestheticsscoresobservation/overallscore)。

## 4. 在到期前续签

[Apple 免费个人签名](https://developer.apple.com/help/account/basics/about-your-developer-account/)有效期为 **7 天**，每台设备同时最多可安装 3 个此类 App，AltStore 本身占一个名额。建议每周第 5～6 天连接电脑，在 AltStore 的 **My Apps** 中点 **Refresh All**，确认剩余天数已更新。[查看 AltStore 续签说明](https://faq.altstore.io/altstore-classic/your-altstore)

如果找不到 AltServer，先检查电脑上的托盘图标，再用 USB 重新连接并解锁 iPhone。若 AltStore 本身也已过期，可从电脑用同一账户重新安装 AltStore，再刷新 Doka Free。遇到问题先保留原 App 和 IPA，避免误删本地数据。
