# SenLearn · 森学

![森学品牌与图标](docs/brand/brand-preview.png)

面向儿童学习与家长陪伴的本地 iOS / iPadOS 点读应用。把手中的 PDF、照片和教材变成可以点词、听句子、校对和重复练习的阅读材料。原页始终是阅读主体。

**开发状态：0.3.0（构建 3）开发候选，尚未发布正式安装包。** 当前通过 Xcode 从源码运行；正式分发与设备兼容性仍待验收。以下功能以当前公开开发版本的实现为准。趣味学习为开发中的功能，仍需儿童实际试玩验证。

[运行](#运行) · [当前可用](#当前可用) · [数据与隐私](#数据与隐私) · [当前边界](#当前边界) · [设计与实现依据](#设计与实现依据)

## 运行

准备安装 Xcode、Python 3（用于准备模型）和 Git 的 Mac。P0 已在 Apple Silicon CI 的 iPad Pro 13-inch (M5) 和 iPhone 17 Pro Max（iOS 26.2 模拟器）完成真实单元及 UI 验收，0.3.0 P1 候选需独立复验。最低部署版本仍为 iOS / iPadOS 17；当前性能与设备验收关注近两代普通 iPhone/iPad，模拟器结果不等同物理性能。

首次获取仓库后，在项目根目录运行：

```sh
git clone https://github.com/rememberber/SenLearn.git
cd SenLearn
python3 scripts/prepare_kokoro.py
open SenLearn.xcodeproj
```

准备脚本需要构建机联网，下载并校验固定版本的 iOS 运行库与模型；约 196 MB 压缩下载，模型展开约 206 MB、运行库约 194 MB，另需 Xcode 构建空间。大文件由 `.gitignore` 排除，版本、来源和 SHA-256 保存在 `Models/kokoro.lock.json`。模型随应用安装，运行时不需要另行下载。

1. 使用上述已验证的 Xcode 环境打开 `SenLearn.xcodeproj`；其他 Xcode 版本的兼容性以实际构建为准。
2. 选择 `SenLearn` scheme 和 iPad / iPhone 模拟器，运行。最低部署版本为 iOS / iPadOS 17。
3. 空书架选择「试读示例」，应用会生成两页原创示例 PDF，经过与用户材料相同的导入、识别流程，再点击文字试听。
4. 真机运行时，在 Signing & Capabilities 中选择自己的 Team，必要时改为唯一的 Bundle Identifier。使用自己的签名配置；模拟器构建可以禁用签名。

项目使用 Apple 系统框架、SQLite，以及仓库内的 `Packages/KokoroRuntime` Swift 包；无需 npm 或 CocoaPods。Swift 包链接固定版本的 sherpa-onnx / ONNX Runtime iOS 二进制。项目已包含 Xcode 工程，新增 Swift 文件会由同步目录自动纳入工程。如需重建工程配置，可运行 `python3 scripts/generate_project.py`。

```sh
(
set -e
senlearn_tmp=$(mktemp -d "${TMPDIR:-/tmp}/SenLearn-check.XXXXXX")
trap 'rm -rf "$senlearn_tmp"' EXIT

xcodebuild -project SenLearn.xcodeproj -scheme SenLearn \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$senlearn_tmp/DerivedData" CODE_SIGNING_ALLOWED=NO build

# 先用 xcrun simctl list devices available 查找本机模拟器名称
xcodebuild -project SenLearn.xcodeproj -scheme SenLearn \
  -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' \
  -derivedDataPath "$senlearn_tmp/DerivedData" -parallel-testing-enabled NO \
  CODE_SIGNING_ALLOWED=NO test
)
```

上述命令在子 shell 中复用同一个临时构建目录，退出时自动清理。一次性日志、截图和调试音频也应放入临时目录，用完即删；项目文件管理约定见 [AGENTS.md](AGENTS.md)。

## 当前可用

- 书架：导入、继续阅读、重命名、确认移除；SQLite 保存书本、识别结果、校对文字、页码和书签；家长页目录支持排序、单页删除确认和书签筛选。
- 导入：PDF、本地图片、按选择顺序导入多张照片；支持通过家长辅助菜单向已有书追加页面。真机可调用系统多页文档扫描器。导入时显示照片读取及书页处理进度，支持取消；取消不会保存半本材料。
- OCR：优先采用几何与可见内容校验通过的 PDF 文字层，扫描、混合或不可靠版面保守回退至 Vision 本地中英文识别；进入页面时按需识别，保留真实词框，失败可以重试。清晰双栏按列阅读，复杂版面不强行猜测阅读顺序。
- 点读：默认使用随应用安装的 Kokoro 1.1 中英文声音，文字只在本机处理；原页缩放、点词发音、跨行句子朗读、按识别行高亮听整页、跨页连续朗读、重听、暂停、停止与语速。相邻词命中存在歧义时显示候选词。
- 校对：对照原图修改识别行，支持恢复原始识别。低置信度行可筛选；区域复核预览真实局部 OCR 并明确采用，只有真实结果与手动校对相符时才重建该行词框。不相符保留原校对，旧文字与几何可撤销恢复。
- 书页整理：在「家长辅助 → 旋转书页」预览左右旋转，取消不改变书页；保存后重新识别，清除旧词框和本页校对文字，保留页码和原 PDF。保存失败时保留原书页。
- 声音：默认童趣女声，设置可选自然女声、清亮女声并分别试听中文和英文，语速独立控制；可查看合成等待时间，并显式切换系统声音作对比。重听缓存有 12 MB 上限，长文字分段合成，停止、换声音、翻页、后台和音频中断会取消旧请求。
- 外观：森间书桌、清透原生、探索乐园、月光共读；主题持久化，切换不重置页码、选词或语速。家长页目录、减少动态效果独立保存。
- 趣味学习（开发中的功能）：阅读页可选「玩一小关」，从当前页真实词框中选择最多三个英文词玩听音寻宝；支持重听、提示、小树回应和本机完成贴纸。停止或发音失败不解锁作答，翻页会取消旧题；词框不足时缩短或关闭本页玩法。[设计与试玩](docs/ui-ux/forest-play/README.md)。

## 数据与隐私

- 导入的 PDF、处理后的图片、书架数据库、OCR 结果、校对和阅读位置存放在设备应用沙盒的 Application Support 目录；阅读设置与探索贴纸保存在本机。没有服务器账户或跨设备自动同步；家长设置支持本地书架备份、校验预览及恢复为独立副本，不覆盖已有教材。
- OCR 使用 Apple Vision，默认 Kokoro 在端侧合成中英文音频；该处理流程不上传教材文字或原页。系统语音为用户主动选择的对比选项，行为和可用声音取决于设备。
- 删除书籍会移除应用管理的书籍副本，不改写外部原始文件；卸载应用可能丢失本地资料，请另外保留原教材。系统级设备备份由 iOS 设置决定，不等同于应用提供的同步或恢复。
- 首次试用建议使用内置原创示例，真机相机扫描、儿童教材和真实声音质量应分别验收。

## 当前边界

- 默认 Kokoro 使用打包的 int8 中英文模型，缺少资源时明确提示，不自动切回系统声音或云端。发音质量仍需实际听读验收；Qwen3-TTS 和声音复刻未集成。选择系统声音时，可用声音仍由设备系统配置决定。
- 连续拍摄需要支持系统文档扫描的真机；模拟器关闭这一入口。相机权限、发音质量、音频中断和真实教材表现仍需设备测试。
- 一次导入最多 100 页 PDF、30 张照片、合计 100 MiB。工作图像长边最多 2000 像素；PDF 原文件另存于本机，外部原文件不会修改。大 PDF 的导入目前需等全部页面生成工作图像后进入阅读，OCR 则逐页按需执行。
- 不支持加密 PDF。目前区域复核以已识别行的真实矩形为初始选区，可调整后再次识别；不自动补入未识别的多行区域，不以旧词框冒充新位置。照片整体手动裁切及后台 OCR 队列仍待后续。
- 清晰双栏按列读；含图片/Form 外部资源或模糊多栏的 PDF 回退图像 OCR。不能保证任意隐藏文字层或复杂栏目完美对应实际字形；复杂多栏、竖排、手写教材仍需实际校对和后续改进。
- 标注、词典释义、总结、动画生成、声音复刻等后续能力未提供入口。

## 设计与实现依据

**项目 UI 图优先于网页原型。** 以 `docs/ui-ux/01-forest.png` 的纸色、森林绿和原页主体为主，结合 `03-play.png` 的大触控操作。原型只参考交互行为，不照搬其布局。教材原色在所有主题下保持不变。

- [产品概念](docs/DesignConcept.md)
- [UI / UE 规则](docs/ui-ux/设计说明.md)
- [图标与品牌 logo（SVG / PNG）](docs/brand/README.md)
- [工程决策与后续验收](docs/Development.md)
- [Kokoro 接入与验证](docs/Kokoro.md)

已记录的测试及验收日期见 [工程决策与后续验收](docs/Development.md) 和 [Kokoro 接入与验证](docs/Kokoro.md)；这些历史结果不代表所有真实教材、最低系统或首次离线安装均已验收。

`SenLearnTests` 覆盖 SQLite 重启恢复、追加顺序、事务失败回滚、损坏数据保护、真实 Vision OCR、图像方向、PDF 渲染和句子分割；`SenLearnUITests` 覆盖示例导入、点词、翻页、主题切换与重启恢复，并新增区域复核、书签筛选与连续朗读中导航的真实可访问性操作。测试生成的数据库和截图独立于用户资料。

`.gitignore` 已排除 `.idea/`、Xcode 用户状态、构建与测试产物、环境配置和签名文件；保留共享工程、源码和设计资料。

## 开源组件与分发

模型与运行库的来源、固定版本及完整许可见 [Kokoro 接入与验证 · 来源与许可](docs/Kokoro.md#来源与许可)。当前候选使用 sherpa-onnx 2.0.4、ONNX Runtime 1.28.2、Kokoro 与词典前端。旧版静态链接的 eSpeak NG 已由上游移除；安装时不复制旧数据。仍需核对全部间接依赖，不能把整套依赖概括为 Apache 2.0。项目自身许可证及包含这些组件的正式分发方案尚未确定；公开安装包发布前需确认，不在 README 中代替许可证或授权声明。
