# 三家 NLE 导入回读验收

这份清单用于验证 zsir-editroom 生成的交接文件能被 Final Cut Pro、DaVinci Resolve 和 Premiere Pro 导入，并且能通过稳定 ID 回读到原时间线。验收时使用一份包含视频、音频、链接片段、变速、字幕和至少一个标题的短工程。源媒体放在本机可读路径，交接文件和回读报告放在工程旁边的独立目录。

## 统一准备

1. 在 zsir-editroom 打开测试工程并保存。
2. 通过 MCP 调用 `get_project` 和 `plan_handoff`，保存返回的 JSON。
3. 分别调用 `export_handoff`。
   - Final Cut Pro 使用 `.fcpxml`
   - DaVinci Resolve 使用 `.otio`
   - Premiere Pro 使用 `.xml`
4. 目标软件导入后，不修改片段内容，先保存一份目标软件工程。
5. 从目标软件导出的文件调用 `verify_handoff`，保存回读报告。

## 通过标准

- 所有 `clip_id` 都能匹配，回读报告中的 `missingClipIDs` 和 `extraClipIDs` 为空。
- 每个片段的时间线起点和持续帧数与源工程一致，允许的误差为零帧。
- 链接音画保持同组移动。
- 原始媒体路径可解析，离线素材必须进入阻断状态。
- 任何字幕、标题、变速、转场、调色和效果差异都进入报告，不能静默丢失。
- 回读报告的 `status` 为 `ready` 或明确列出人工复核项。`blocked` 不能作为通过证据。

## Final Cut Pro

- 导入 `.fcpxml` 到新资料库和新事件。
- 检查工程尺寸、帧率、片段顺序、入点、出点和音画链接。
- 检查字幕和标题是否按报告要求交接。透明字幕片使用单独的 ProRes 4444 文件。
- 保存导入后的 FCPXML，再调用 `verify_handoff`，记录 FCP 版本和报告路径。

## DaVinci Resolve

- 使用 OTIO 导入到新项目或新时间线。
- 检查视频轨、音频轨、媒体重链接、源入点、出点和变速提示。
- 对字幕透明片检查 Alpha 通道，确认画面底层仍然可见。
- 从 Resolve 导出 OTIO 或 XML，再调用 `verify_handoff`，记录 Resolve 版本和报告路径。

## Premiere Pro

- 导入 FCP7 XML 到新项目。
- 检查序列尺寸、帧率、轨道顺序、源入点、出点和链接关系。
- 对标题、字幕、变速和效果按损失报告逐项复核。
- 从 Premiere 导出 XML，再调用 `verify_handoff`，记录 Premiere 版本和报告路径。

## timeline-master 对齐

本项目借鉴本机 `timeline-master` Skill 的验收边界和处理顺序。它要求先 `inspect` 媒体与时间结构，再按目标软件选择 FCPXML 版本，保留原媒体路径和有理数时间，最后分别记录静态合法、媒体在线、应用导入和回读证据。Skill 的结论也适用于 zsir-editroom，单个工程的导入成功不能扩展成三家软件通用无损保证。

## 当前验证证据

- FCPXML fixture 经过 `timeline-master inspect --probe`，媒体文件存在，10 fps、1 秒、64×64，单个 `asset-clip` 的时间范围为 0–1 秒。
- Final Cut Pro 已实机导入 `/tmp/zsir-fcp-acceptance.fcpxml`，事件 `zsir-editroom acceptance` 和项目 `zsir FCP acceptance` 在界面中出现，时间线显示 `Base.mp4`、1 秒、64×64、10 fps。最初 fixture 缺少 `media-rep` 时被 DTD 拒绝，补齐后导入成功。FCP 对自定义 64×64 format 给出一条 warning，项目仍成功打开。
- DaVinci Resolve Studio 21.1.0.14 已导入同一 FCPXML 到独立项目 `_mcp_zsir_editroom_acceptance`。MCP 回报媒体 `total=1, linked=1, offline=0`，时间线 0–10 帧、源帧率 10 fps。随后导出 FCPXML 到 `/tmp/zsir-resolve-readback.fcpxml/Info.fcpxml`，`timeline-master inspect --probe` 再次确认媒体和 0–1 秒事件。Resolve 导出的 XML 不保留 zsir note 稳定 ID，因此当前稳定 ID 回读器只能把这次结果记为结构通过、ID 回读未验证。
- Premiere Pro 当前开发机未安装或未被系统发现，Premiere 实机导入回读为 `NOT_TESTED`。

## 当前验证边界

仓库内的确定性自测覆盖 XML、OTIO 和稳定 ID 解析。完整 Xcode 仍需要用户在 Mac 上安装，当前环境只有 CommandLineTools，不能把 `xcodebuild` 结果称作已通过。FCP 和 Resolve 的上述结果是单条合成 fixture 的实机证据，不能替代真实工程中的多轨、链接音画、变速、字幕、转场和效果验收。
