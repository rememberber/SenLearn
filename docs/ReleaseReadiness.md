# SenLearn 1.0.0 工程候选验收与正式分发前清单

P0–P2 通过实际 Apple Silicon iPhone 17 Pro Max 与 iPad Pro 13-inch M5（iOS 26.2/23C54 模拟器）。P2 [CI 52842319526](https://github.com/rememberber/SenLearn/actions/runs/52842319526) 精确 `49cf437`：每台 69/69 unit、8/8 UI、18 张截图，合计154/154；两份 compact proof 11,396B 逐字节 SHA-256 与官方元数据一致。模拟器真实功能不等同实际设备内存、儿童使用感受或 App Store 审批。近两代普通 iPhone/iPad 是本项目优化和验收范围，不新增小屏、旧机/Intel 或飞行模式专项。

## 自动工程门禁

- 现有双 ARM 实际测试继续运行，不以无签名通用编译代替真实模拟器；P3 源码要求 70 单测、9 UI、20 显式截图。
- 实际原创新双语扫描 12 页、混合 PDF 真实光栅 OCR、旧书页旋转与真实词框、校对、书签、Kokoro、学习收藏、损坏数据、备份/恢复及事务回滚检查。真实教材仍需经所有者提供可测试、无敏感信息版本，避免把教材上传 CI。
- 现有一次实际 test bundle 构建之后检查真实包体身份、版本、权限用途、隐私清单、21 个实际模型/许可资源 SHA-256 匹配固定准备资源，写入 compact evidence。不得将该检查当作签名、SDK 全面法律审计或审核结果。
- 工程本地 gate：实际 generic iOS Simulator test bundle，独立 unsigned ARM64 device Release；不生成正式安装包、不签名、不分发，实际测试由 CI 执行。

## 需真实物理设备及人工确认（未完成）

| 场景 | 验收方式 | 当前结论 |
| --- | --- | --- |
| 真实近两代普通 iPhone/iPad | 在设备上安装所有者批准的签名候选，记录设备/OS/版本/提交/运行时间 | 待设备与签名渠道 |
| 相机和照片 | 自行提供原创或允许用于测试的教材：相机拒绝/允许、倾斜扫描、多页、追加、取消，确认不接触非选择照片 | 待真机 |
| 真实教材和 OCR | 普通双语、中英混排、多栏、原始 PDF/照片，人工对照文字、位置、读序和人工纠错保留 | 待素材/人工 |
| 冷热性能 | 重复真实冷启动、12页与100页上限导入，记录首次点词到声音/热缓存、OCR时延、内存峰值与内存告警；快速翻页、后台/中断不误读 | 待真机实测；模拟器耗时不作硬件承诺 |
| VoiceOver/大字号 | 实际 VoiceOver 滑动、激活词框、选词后焦点稳定、旋转更换后旧元素不激活，标题及按钮有语义；普通横竖屏、大字号、iPad分屏/Stage Manager下检查实际窗口和控制可达性 | UIKit 实际对象和新增大字号 UI 自动门禁；物理 VoiceOver/分屏待验收 |
| 家长导出 | 确认创建本机备份不外发；取消或拒绝身份验证无法共享；家长在设备上成功认证并有意识选择测试用本机文件位置，复核导出内容、背景撤销授权；拒绝实际外部发送 | 自动门禁取消路径；真机认证成功/失败仍待验收 |
| 孩子实际试玩 | 自愿点读、词卡、听音找词，观察发音听感、易操作性和兴趣；不记录孩子身份/错误数，不强制 | 待家庭反馈 |
| 恢复与数据保护 | 两设备隔离测试、崩溃后恢复已提交书架、外部原稿不变、备份副本原数据未覆盖；不接触家庭真实资料 | 合成事务探针与自动门禁；物理锁屏/恢复待验收 |

## 分发手续（未授权、未执行）

- 所有者确定分发方式（开发者真机、TestFlight、App Store 等）和真实可用 Apple 签名/权限。不创建证书、团队、商店记录或正式发行，无签名构建不能直接作为正式安装包。
- 核对固定上游模型、权重、字典和所有链接组件的分发许可；实际通知文本及哈希入包，不等同授权法律审查。若选择 Kids Category，应按 Apple 官方要求评估家长门、隐私与年龄适应；设备密码不是亲子身份验证，需家长管控。
- 所有者确认公开具名联系渠道、隐私政策 URL、分发地区及适用法规、App Store 隐私标签/年龄分类/合规表；隐私说明草案见 [Privacy.md](Privacy.md)。不宣称已获 Apple 审核。
- Apple 依据：[App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)、[儿童适宜体验与家长门](https://developer.apple.com/kids/)、[Required Reason API](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype)。当前 app 容器、文件选择器真实元数据访问使用 `C617.1` / `3B52.1`，应用自身 UserDefaults 使用 `CA92.1`；不得用于追踪。
