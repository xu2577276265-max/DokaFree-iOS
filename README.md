# Doka Free · iPhone 离线 AI 胶片相机

独立相机，支持 iOS 16 及以上。iOS 18 起提供 Apple Vision 美学评分。取景、构图、照片分析与调色都在手机本地完成，无需 API 密钥、订阅或内购，成片无水印。

## 先拍一张人像

打开相机，保留默认的 **Romy · Doka 人像** 和 **AR 构图**。点取景框右上角的「半身」可以切换景别。

| 你要拍的画面 | 取景时留意 |
| --- | --- |
| 特写 | 让双眼附近的亮点靠近圆圈。看不清双眼时会跟随脸框中心。 |
| 半身 | 根据画面提示调整距离和头顶留白，水平线帮助扶正手机。 |
| 全身 | 同时照顾头和脚。只识别到人物轮廓时，自己确认鞋尖和脚下留白。 |
| 多人合影 | 使用半身模式，观察所有主要人脸的外框，避免把边缘的人裁掉。 |

圆圈变绿时自行按快门。想抓拍也可以直接按，不必等绿圈。默认精修会按拍下的原片重新检查人脸明暗，在逆光时局部提亮，过亮时适度压低高光。相机允许写入后会把无水印成片保存到系统相册。选「原图直出」或关闭自动精修可跳过人脸补偿。

**自动变焦** 默认开启。让一个人站稳，给头顶和两侧留出空间，Romy 会在设备可用的 1× 至 2.5× 档位中调整倍率。手动点选倍率即可接管，点「手动」恢复自动。语音提示可在「拍照设置」单独开启。[查看分场景拍摄步骤](Docs/人像拍摄指南.md)

## 1.4 人像拍摄与后期

1. **选主角。** 路人进入画面时，长按想拍的脸。黄色边角标出目标，点「取消」恢复合影。点景别菜单可选自动、居中、人物靠左或靠右。只根据本次取景中人脸的位置和移动跟随，遮挡后可能要重选。
2. **选风格。** 快门左边选人像风格，右边控制支持的闪光灯。先试「奶油柔光」或「CCD 闪感」。风格强度可选 40%、60%、80% 或 100%。选择 CCD 闪感不会开启闪光灯。
3. **拍完再选。** 点工作台的「人像试色」，比较同一张原片的六个版本。点「AI 构图」试竖幅人像或方形构图。选择「原构图」恢复原始取景，选择「原图直出」恢复未调色版本。需要保留时点「保存到相册」。
4. **先试已有照片。** 用系统的照片选择器导入一张人像。只要已检测到明显人脸，就可先选胶片，其他评分、标签和文字识别继续在本机完成。

基于 [csy9707/1](https://github.com/csy9707/1) 的 `51294e5` 开发。原版来源保留在 Git 历史和 [原版验证分支](https://github.com/xu2577276265-max/DokaFree-iOS/tree/verify/original) 中。

## 在 Windows 和 iPhone 上使用

已有本地 1.4 试拍包时，直接用 `Doka-iPhone/1.4/DokaFree-1.4.ipa`，从第 3 步开始。要获取这次测试对应的 Xcode 工程，可在 [1.4 构建记录](https://github.com/xu2577276265-max/DokaFree-iOS/actions/runs/53090085679) 选择 `DokaFree-Xcode`。Actions 文件有保留期限，过期后可用本仓库重新生成。

1. 打开 [构建记录](https://github.com/xu2577276265-max/DokaFree-iOS/actions)，原版对照选 **Verify original Doka Free**，AI 版选 **Build Doka Free iOS IPA**。
2. 下载对应的 `DokaFree-original` 或 `DokaFree-iOS-IPA` 文件，解压后得到 `DokaFree-unsigned.ipa`。
3. 在 iTunes 能看到 iPhone 后，按住 **Shift** 单击 Windows 托盘的 AltServer 图标，选择 **Sideload .ipa…** 和自己的设备，再选人像版 IPA。[直接安装](https://faq.altstore.io/release-notes/altserver)的免费签名每 7 天需手动重装。也可用 AltStore Classic 管理续签。[完整操作步骤](Docs/Windows安装.md)
4. 先检查相机取景、九档胶片、四位摄影师和 AR 绿圈，再用 AI 版验证新功能。两版沿用同一 Bundle ID，先保存需要保留的照片。

## 拍照与分析

- 在取景画面轻点聚焦。人像之外也可以选择 Nick 风景、Mina 美食或 Koji 街拍。
- 点击左下角的 **AI 分析** 查看刚才的照片。也可点右上角的导入图标分析系统相机拍过的照片。无需授权整个照片库。
- 工作台显示原片的场景、美学评分、物体标签和可选取的 OCR 文字。点击推荐胶片预览，按住画面对比原片，点 **保存到相册** 另存。
- 如果本机模型对不同图像返回相同结果且未通过自检，工作台会标注「画面参考分」和「画面特征」，改用曝光、对比度及轮廓估算。此时不要用参考分与 Vision 美学评分比较。
- 工作台临时保留最近照片，重启后清空。导入和分析不会自动保存副本。开启飞行模式时请使用已在手机上的照片。

[功能与实现说明](Docs/功能与验证.md) · [iPhone 真机验收单](Docs/真机验收.md)

## 在 Mac 上开发

使用带有 iOS 18 或更新 SDK 的 Xcode 16 以上版本。推荐从成功构建的 `DokaFree-Xcode` 下载带工程的源代码，也可用 XcodeGen 从仓库生成。

```sh
brew install xcodegen
xcodegen generate --spec project.yml
open DokaFree.xcodeproj
```

选择 DokaFree scheme。模拟器可用 ⌘U 运行测试。真机调试需在 Signing & Capabilities 设置自己的 Team 和唯一 Bundle Identifier，再选中连接的 iPhone 按 ⌘R。iOS 16/17 保留标签、OCR、场景与推荐，评分区域提示系统版本。

```sh
mkdir -p build
swiftc DokaFree/Sources/Models.swift Tests/CompositionCoreTest.swift -o build/composition
build/composition
bash Scripts/test-native-vision.sh
bash Scripts/test-simulator.sh
bash Scripts/package-iphone.sh
```

构建产物分别放在 `build/verification` 和 `build/iphone`。模拟器可测试工作台、图像处理与受支持的 Vision 模型。真实镜头、陀螺仪和震动请用 iPhone 验证。应用依赖均为苹果系统框架，XcodeGen 仅用于生成工程。

独立的 Vision 验证脚本需要 macOS 15 或以上，使用与 App 相同的分析代码。默认连续三次检查实际模型输出，验证人脸与姿势、四类场景、推荐、评分、物体标签与双语文字识别。iOS 模拟器测试需安装 iOS 18 或以上的模拟器运行时。
