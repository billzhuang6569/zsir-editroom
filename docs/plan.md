# zsir-editroom 开发计划

状态：P0 已完成代码基线，P1 媒体理解已开始 · 2026-12-20

## 总目标

在 Editroom 已有的 macOS 剪辑交互上，逐步加入 zsir 的素材理解、豆包转写、字幕、Agent、三家 NLE 交接和无损回套能力。

## 不变的基线

- Editroom 现有窗口、时间线、预览、素材库、检查器、快捷键和剪辑手感优先保持。
- 新功能通过现有面板、菜单、检查器、状态栏、导出流程和 MCP 接入口加入。
- 每个阶段先通过原有 Editroom 回归，再验证 zsir 新能力。
- 原始媒体只读，工程和交接文件可原子写入。

## P0 叉出和基线

状态：代码基线完成，Mac Dev 直接构建已可用，完整 Xcode 和真实 Mac 验收待做

- [x] 创建 `billzhuang6569/zsir-editroom` fork
- [x] 克隆 fork 并配置 `upstream` 远端
- [x] 建立 `codex/p0-foundation` 分支
- [x] 修改应用名、bundle ID、项目 UTI 和更新源
- [x] 保留上游 MIT 和 FFmpeg LGPL 说明
- [x] 添加产品合同和开发约定
- [x] 添加非侵入式 zsir MCP 状态卡
- [x] 添加 `.room` 旁路 `.zsir.json` sidecar 的版本化模型和自检
- [x] 为 zsir sidecar 建立稳定 ID、确定性 JSON、帧率校验和保存接入
- [x] 用 `scripts/build-mac-dev.sh` 生成可启动的 ad-hoc `build/mac-dev/zsir-editroom.app`，完成 Swift 5 全源码类型检查和 selftest
- [ ] 在完整 Xcode 上运行 Debug 构建和上游自检
- [ ] 在真实 Mac 上确认窗口、文件关联、MCP、打开保存和恢复

## P1 媒体理解和 MCP

目标是让 Agent 先看懂素材，再做剪辑。

- 媒体指纹、路径、代理和重链接状态写入 sidecar
- 每个素材生成转写、波形、关键帧宫格和轻量 JPEG 缓存
- MCP 增加素材清单、转写、宫格、指定帧和区间帧查询
- [x] 增加只读 `get_media_frames`，支持均匀采样和指定源时间，最多 12 帧
- [x] 增加只读 `plan_highlighted_transcript`，匹配飞书高亮稿和词级转写并返回可审时间范围
- [x] 增加 `apply_highlighted_transcript`，把已匹配高亮按顺序放成带链接音频的粗剪
- [x] 增加只读 `plan_multicam_sync`，基于源音频相关性返回机位偏移和置信度
- [x] 增加 `create_multicam_group` 和 `place_multicam_group`，保存对位结果并把机位放到独立链接轨道
- 读取飞书文档正文、高亮、批注和段落层级
- 将飞书高亮文本与词级 token 对齐，生成可审的粗剪计划
- [x] 增加只读 `find_person_media`，用本机 Vision 人脸特征相似度返回跨素材报告

## P2 豆包转写和字幕工作台

- [x] 建立豆包录音文件识别 2.0 的 Keychain、提交/轮询和词级响应解析合同
- [x] 增加只读 `transcribe_doubao` MCP 调用，返回句段和词级时间
- [x] 增加 `submit_doubao` / `poll_doubao`，长录音不再占用单次 MCP 调用数小时
- [x] `transcribe_doubao` / `poll_doubao` 传入 `asset_id` 时，将词级结果安装到 Editroom 字幕和搜索共用缓存
- [x] 为本地媒体补充临时 WAV 和用户自有 HTTPS 安全上传桥接，接入真实 API 的实机验收仍待目标 Mac 配置桥接后完成
- [x] 建立整数毫秒字幕 cue、SRT、ASS 和透明 ProRes 4444 manifest 的确定性导出合同
- [x] 增加本机 AVAssetWriter ProRes 4444 Alpha 渲染器和原子输出
- [x] 增加只读 `plan_subtitle_overlay`，从现有字幕轨生成可审的交接载荷
- Keychain 存储豆包 API Key
- 长音频分段、重试、缓存和原始响应留存
- 词级时间、句段、置信度、热词和名词库
- 字幕列表、批量替换、锁定、断句、阅读速度和样式
- 预览和透明字幕渲染共用同一排版模块
- ProRes 4444 透明字幕原子替换

## P3 粗剪和剪辑技巧

- Agent 读取飞书高亮稿生成粗剪
- 音画对位和四机位分组
- 多机位组继续使用 Editroom 原生切角度和修剪交互
- 气口检测、自然收紧、替代机位和 B-roll 建议
- [x] 增加只读 `plan_breath_cuts`，返回气口、填充词、保留间隔和重叠替代机位候选
- 方案卡、决定、对比、批准和整轮撤销

## P4 三家 NLE 交接

- [x] 建立统一 profile 和确定性损失报告合同，增加只读 `plan_handoff` 预检入口
- [x] 增加 `export_handoff`，生成 FCPXML、基础 OTIO 和 FCP7 XML 文件
- [x] 增加 FCPXML、OTIO、FCP7 XML 稳定 ID 回读报告
- [x] 用 `timeline-master` inspect/探测并完成 FCPXML fixture 的 FCP 实机导入、Resolve Studio 21.1 导入和 Resolve FCPXML 回读
- 规范化时间线到三种 profile 的完整导出和实机回读
- 稳定 ID、素材指纹、剪辑表、参考预览和损失报告
- 零帧偏差读回和不支持能力阻断
- [x] FCP、Resolve、Premiere 实机导入检查单，见 `docs/nle-acceptance.md`

## P5 无损回套和发布

- NLE 修改重新导入并生成差异预览
- 稳定 ID 匹配、冲突合并和修订图
- Resolve Studio、FCP 脚本、Premiere 扩展的可选联动
- macOS 签名、公证、Sparkle 更新和崩溃诊断
- 大项目、外置盘、断网、API 失败和缓存恢复验收

## 每个切片的验收合同

1. 改动只触及当前切片和必要的适配层。
2. Editroom 原有交互回归通过。
3. 新能力有自动测试、自检或真实 Mac 验收证据。
4. 失败、未验证和假设写入变更记录。
5. 不提交真实 API Key、签名材料或媒体。
