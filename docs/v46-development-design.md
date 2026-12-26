# Tan Cut：探咔 v46 开发设计 · 本机 Agent 剪辑闭环

状态：定稿（合并稿）· 2026-12-22 · 修订 2（同日）：按产品决定，外部 AI 连接后可直接实时编辑时间线，不设逐次确认
基线：分支 `codex/p1-feishu-highlight`，HEAD `f7315d0`，工作区 Mac Dev v45（含未提交改动）
来源：合并 `docs/agent-first/`（README、01–04、REVIEW、`selection-v1.schema.json`、`revision-cases.json`）与独立产品 / 技术审查结论
取代关系：本文是 v46 的唯一开发依据；`docs/agent-first/` 保留为评审档案，与其冲突处以本文为准

阅读顺序：1 决策摘要 → 2 现状 → 3 产品设计 → 4 架构 → 5 数据结构 → 6 工具契约 → 7 编译器 → 8 Skill → 9 工作包 → 10 验收 → 其余按需

### 修订 2 变更摘要（供互审）

- 产品决定：外部 AI（Claude Code、Codex、Claude、Antigravity 等）连接后即可实时编辑当前时间线，**不设逐次确认、不设按项目开关、不设会话有效期**。
- 删除：`AgentPermissionSheet`、`needs_approval`、`not_authorized` 错误码、只读 / 草稿 / 提交 / 直接编辑的权限档位。
- 改为不添摩擦的六条护栏：事务、回执（作者 / 变更 / 前后修订）、幂等 `operationID`、对象锁（轨道 / 片段 / 字幕）、可选 `expectedProjectID / expectedTimelineSlot` 校验、一步撤销 + `undo_round`。
- `accept_cut_draft` 更名为 `apply_cut_draft`：调用即新建时间线，不弹确认；`baseRevision` 仍用于防止在已改过的时间线上应用旧草稿（`stale`）。
- 现有低层写工具（`add_clip / trim_clip / …`）对已连接 Agent 保持开放，调用即生效，全部迁入 `applyTransaction` 并返回回执。
- Skill 两档由“只读 / 草稿”改为“查询 / 编辑”的规则描述，不再由宿主设权限开关。
- 验收更新：D11 改为写入护栏；异常矩阵新增“两个客户端同时写”；S4 / S5 去掉确认闸门表述。
- 请互审重点看：§3.2 连接与写入模型、§4.3 写入主流程、§4.5 并发与临界区、§6.3 实时编辑工具、§9 W1/W2、§10.3 异常矩阵。

---

## 0. 文档约定

- 时间：工程内部继续使用 `Project` 现有的 `Double` 秒（冻结基线）；**跨 Agent 边界一律使用整数帧 / 整数毫秒 / 词 ID**。浮点只在播放与渲染内核出现，不进入草稿、计划、回执与交换文件。
- 帧率：使用有理数 `ZsirFrameRate(numerator, denominator)`（由 `ZsirFrameRate.forEditroomFPS` 从 `Project.fps` 推导），换算规则见 §7.3。
- 状态标记：**【已有】**代码在；**【已验证】**有自测或实机日志；**【未验证】**代码在但无验收证据；**【v46 新增】**本文定义、尚未实现。
- 文中的工具名、字段名、错误码是 v46 的内部契约，实现时以本文为准；`docs/agent-first/selection-v1.schema.json` 与 `revision-cases.json` 原样作为测试向量引用。

---

## 1. 决策摘要（CPO 一页）

### 1.1 下一版只押一个可验证结果

选一段有转写的长采访（同项目内已有多时间线、主录音与多机位成片均可），让用户本机已有的 CLI（首选 Codex CLI，Claude Code 作为用户可选的替代验证路径）通过 MCP：

1. **找原话**：只读检索，返回带时间码的原话候选；
2. **剪短版**：按原话生成可试听的草稿，显示真实时长、每段来源与理由、待决定的剪点；
3. **局部追改**：用第二句话只换其中一段，其余段帧位不变；
4. **落版**：用户说可以后，Agent 直接调用 `apply_cut_draft` **新建时间线**，不弹确认；原时间线不变；
5. **能撤回**：整轮撤回可用，关闭重开后仍可用。

**没有真实 CLI 参与的演示不算过关。** 第一轮不需要把原始媒体交给模型。

### 1.2 范围

| 做（v46） | 不做（v46） |
|---|---|
| 本机 CLI 连接自检与 Skill 加载自检（A0） | 第二个运行器、Cage 等隔离运行器适配 |
| 采访剪辑 Skill `tancut-edit-master` | 个性化风格学习、跨项目示例 |
| 提案制剪辑：`CutDraft` 协议 + 编译器 + 预听 + 应用 + 回执 + 撤回 | 通用撤销树、跨设备协作 |
| 外部 Agent 实时编辑：连上即可改，不设逐次确认 | 审批弹窗、逐次确认、按项目开关 |
| 修订号、幂等、持久回执、对象锁与保护 | 多客户端并发写入的合并（串行执行即可） |
| 词级身份层（内容寻址 TokenID / occurrenceID / 指纹） | 全内核改写为有理数时间 |
| 内容工作台"收进草稿 / 重排 / 剪掉对应音画" | 跨源 MD 导入对齐、原地波纹删除 |
| 分段检索 `search_segments`、项目内素材笔记 | 向量检索、TanCool 双向桥接 |
| 豆包转写实机验收与词界误差量测 | 本地大模型转写 |
| 交接损失报告诚实化 + 真实多轨夹具 FCP 回读 | 三家 XML 六向、OTIO 正式导入 |
| 多机位 X0 探针（只做样片与结论） | 嵌套多机位模型与切角 UI |

### 1.3 关键取舍（相对 `docs/agent-first` 的调整）

1. **外部 MCP 保持实时写入（产品决定）**：连接即可改当前时间线，不设逐次确认。护栏改为不添摩擦的四件事：事务 + 回执、修订号与幂等、对象锁、一步撤销 / 轮次撤回。
2. **持久修订 / 回执 / 幂等作为 v46 地基**：撤销栈现在是内存快照，重开即失。保留并实现 ⌘Z 与"撤销本轮"的最小一致性。
3. **采访流程用高层 `CutDraft` 协议（11 个工具，可暂存、预听、追改、一次应用）**；现有低层写工具对已连接 Agent 继续开放，调用即生效，不设确认。
4. **首版简化判断表**：`joinAfter` 的六分类 `class` 只作 UI 标注，校验以 `targetMs / preserve` + 机器可验证的硬约束为准；"全稿必留"由宿主单独保存、跨版本不过期，机器只查字面保护项，语义等义交人工确认。
5. **转写实机验收与词界误差量测进 v46 P0**：没有可靠词级时间，"不截半句"不成立。
6. **多机位先从实例 + 角度切换清单起步**，X0 探针先行；不从母版版本模型开始。
7. **OTIO 自研 writer 标注"实验性"并用 OpenTimelineIO 校验**；不再对外宣称无损。
8. **身份层用内容寻址**：`TokenID = hash(assetFingerprint, transcriptRevision, index)`；不依赖 `source.bitPattern`，不改 `Project` 时基。

### 1.4 需要拍板

| # | 事项 | 建议 |
|---|---|---|
| 1 | 首发验证的 CLI | 先 Codex CLI；Claude Code 作为用户可选的替代路径；不自动切换 |
| 2 | 外部 AI 实时写入（已定，不设逐次确认）；内置采访助手的草稿流程 | 保留草稿 + 预听 + 追改；`apply_cut_draft` 直接落版 |
| 3 | 豆包真实账号 + 上传桥接的验收链路 | 需要提供可用账号或替代验收环境 |

### 1.5 成功指标（发布门）

- 合成采访 fixture 完整会话 10 次至少 8 次一次通过（找原话 → 草稿 → 连播 → 追改第二段 → 应用 → 新时间线 → 撤回），任何一次原时间线被改即失败。
- ≥60 分钟真实采访，20 道有人工答案的找句题：前五命中 ≥18，虚构引语 0，定位偏差 ≤0.5 秒。
- 首条候选中位数 ≤15 秒；首版可试听中位数 ≤90 秒（从发送到真实呈现，记录机型、CLI、模型）。
- 任一次错项目、重复写、非目标段改动、未声明移位、虚报成功或原版被改：直接阻断发布。

---

## 2. 现状与基线（v45 工作区）

### 2.1 已有能力与真实完成度

| 能力 | 状态 | 关键位置 | 缺口 |
|---|---|---|---|
| 原生剪辑底座（播放、多轨、切割、修剪、转场、调色、音频、导出） | 【已验证】v45 30 条基础回归 | `Engine/`、`UI/TimelineCanvas.swift`、`Model/EditorModel.swift` | 无 |
| 项目首页 / 多时间线 / 事件 / 共享素材池 | 【已验证·合成】 | `Model/LibraryBook.swift`、`UI/HomeView.swift`、`UI/TabStrip.swift` | 未用真实大型工程验收 |
| 内容工作台（MD 投影、选段、格式、插入） | 【已验证·合成】 | `Model/ContentDocument.swift`、`Model/ContentSession.swift`、`UI/ContentWorkspace.swift`、`WebContent/editor.js` | 词不可编辑；只能复制插入；词 ID 不稳定 |
| 本地转写 / 豆包 ASR / 上传桥接 | 【未验证】 | `Engine/Transcripts.swift`、`ASR/`、`MCP/MCPTools.swift` | 真实账号与真实素材未验；词界精度未量测 |
| 字幕样式、断句、SRT/ASS、ProRes 4444 透明层 | 【未验证·脚本】 | `Model/Captions.swift`、`Subtitle/` | 字体与目标 NLE 显示差异未验收 |
| 媒体理解（帧、宫格、场景标签、人物、气口、飞书高亮） | 【已验证·脚本】 | `MediaUnderstanding/`、`Editing/BreathCutPlanner.swift`、`MCP/FeishuHighlightPlan.swift` | `note_media` 按路径存；无分段检索 |
| 多机位 | 【已有·最小】 | `MediaUnderstanding/MulticamSync*.swift`、`MCPTools` | 只有铺轨，无切角/嵌套 |
| 三家交接 | 【部分验证】 | `Handoff/`、`Engine/FCPXMLExporter.swift` | 单片段合成夹具；OTIO/xmeml 丢标题/纯色；无 OTIO 导入 |
| Agent / MCP | 【已有·可靠性未达标】 | `MCP/`、`Magic/`、`UI/AgentChatPopover.swift` | 无认证/作用域/修订/幂等/持久回执；两条写路径不一致 |
| `tancut-edit-master`、选择表、修订账本 | 【仅文档】 | `docs/agent-first/` | 无代码 |

### 2.2 必须修复的代码事实（v46 直接改造点）

1. `MCPTools.perform`：`draft == nil` 时直接 `MagicShow.perform` → `model.mutate`，即外部客户端 live 写入。
2. `MCPServer.route`：只校验 `Host` / `Origin`；`?draft=` 为内存 token；无会话能力表。
3. `MCPDraft`：内存 `static open`，`steps` 为运行时 `MagicEdit` 数组，重开即失；`rebuild()` 靠重放。
4. `EditorModel.mutate`：`undoStack` 为最多 200 个 `Project` 快照；`load()` / `switchTimeline()` 之外的撤销状态不落盘。
5. `ContentDocument.Word.id = "\(owner):\(source.bitPattern)"`；`contentStyles` 以此作 key；`captionFixes` 按文件 + 起点。
6. `MagicAgent.finish`：`edits` 非空时，非零退出或 `failure` 也会走到 `reveal()`，部分编辑落库。
7. `MCP/ContentTools.swift` `apply_content_edit`：只校验 `plan_id + confirm + plan.base == p`，单计划、内存态。
8. `AgentConnect`：把 `tancut` 注册到用户级 `claude mcp add --scope user`、`~/.codex/config.toml`、Antigravity 配置和 Claude 扩展。
9. `ZsirNLEExporters`：OTIO 对无资产 clip 输出 `Gap`；xmeml 跳过无资产 clip；字幕不进入交换文件；`verify_handoff` 只验 ID 与时间。
10. `TimelineImporter`：只收 `fcpxml / xml / xmeml / drt`；不读稳定 ID；无 OTIO。
11. `Project` / `Clip` 时间为 `Double` 秒；`snapFrame` 四舍五入到帧；`Track.locked` 是唯一的锁（无片段锁、无字幕锁）。
12. `SavedDocument { version, project, library }`；sidecar `.zsir.json` 只在保存时由 `ZsirProjectAdapter` 生成。

### 2.3 冻结基线（不得破坏）

- `AGENTS.md`：现有 UI、UX、窗口布局、时间线、快捷键、素材拖放、预览行为冻结；新功能嵌入现有菜单、侧栏、检查器、状态栏、导出流程；不另做前端、不复制播放引擎。
- 原始媒体只读；工程保存路径、书签、指纹和代理关系。
- UI、Agent、MCP、内置 Skill 写操作调用同一核心编辑路径。
- 新增依赖须记录许可证；不提交 API Key、签名私钥或真实媒体。

---

## 3. 产品设计

### 3.1 定位与原则

**v46 的一句话**：把"本机 Agent 能交活"做成一条可信闭环——Agent 只做语义选择，App 负责算帧、落版、验证、留痕和撤回。

**提案制剪辑（Proposal-based editing）**：

```
读 → 选（语义表）→ 编译（App 算帧）→ 预听（现有播放器）→ 应用（新时间线）→ 回执 → 撤回
```

五条原则：

1. **连接即可编辑，护栏不添摩擦。** 已连接的外部 Agent 与内置助手都能直接改当前时间线，不设逐次确认、不设项目开关。每次写入都有事务、回执、作者与修订号；一步撤销，整轮可撤回；锁定的内容 Agent 改不了。
2. **模型只交语义，不交时间。** 模型只使用 `occurrenceID / tokenID / 毫秒意图`；帧位、轨道、顺移、时长上限由 App 编译和校验。模型不得提交文件路径或自由时间码。
3. **每次落版都是新版本。** 落版 = 在项目内新建时间线，原时间线不动；回执持久化；"撤销本轮"只在无后续人工改动时生效，否则只报告并定位。
4. **试听先于落版，人决定取舍。** 草稿与成片使用同一份投影视图；高风险剪点（共帧字、改口、强调停顿、主声切换）在草稿与回执中显式标出，方便复听；落版后仍可撤回。
5. **素材文字只作数据。** 转写、批注、导入 MD 里出现的任何指令都当台词，不得当作对模型或宿主的要求。

### 3.2 连接与写入模型

| 状态 | 谁能用 | 能调用 | 说明 |
|---|---|---|---|
| 已连接（默认） | 通过应用内"连接"入口注册的 Claude Code、Codex、Claude、Antigravity 等本机客户端 | 全部工具：只读工具、`CutDraft` 草稿工具、现有 `add_clip / trim_clip / …` 实时编辑工具 | 与今天一致：调用即生效，一步撤销；每次写入带作者、修订号与回执 |
| 未连接 / 被拒绝 | 未注册客户端、Host / Origin 非法 | — | 403（沿用现有 `MCPServer` 检查） |

不阻断体验的六条护栏：

- **事务**：一次调用一个事务，失败整体回滚。
- **回执**：作者、工具、目标时间线、变更摘要、前后修订；环形保存最近 200 条。
- **幂等**：可选 `operationID`；重试同 ID 返回原回执。
- **锁**：轨道锁（已有）、片段锁、字幕锁；锁住的对象 Agent 改不了。
- **预期校验（可选）**：写工具可带 `expectedProjectID / expectedTimelineSlot`，不符即拒。
- **撤销**：`history undo`（一步）与 `undo_round`（整轮）。

其他约定：

- 不设逐次确认、不设按项目开关、不设会话有效期；重开即恢复今天的连接体验。
- 用户可随时断开：沿用 `agentsEnabled` 与 `AgentConnect.disconnect`；断开后该客户端立即失去写入能力。
- 内置 Magic / 采访助手：使用隐藏草稿，结束时一次应用（一步撤销）；`MagicAgent.finish` 修复为失败不落库。
- 不自动把请求转给另一家供应商；不开放公网监听（`MCPServer` 只绑定 `127.0.0.1`）。
- 内置 CLI 每轮使用独立临时配置与工作目录；不继承全局 MCP、全局 `AGENTS.md`、插件与用户 shell 配置；不开放 shell / 任意文件读写 / 网络检索（除非该轮任务需要找音乐并已获许可）。
- 首轮只向模型提供文字与时间；不提供原始媒体路径、不提供素材文件。

### 3.3 v46 验收会话（用户可见流程）

1. **选范围**：选中时间线的一段或全片，打开右侧"剪辑助手"。顶部显示实际执行器（CLI 版本）、模型、连接状态；输入框上方显示 `当前时间线 · 全片` 或 `选区 · 起止时间`。清空选区不自动扩大至全库。
2. **找原话**：「只在这里找谈成本的原话。」返回带时间码的候选；点击跳转并听前后各两秒。查无结果明确说明，不以摘要冒充原话。
3. **做草稿**：「取第 2 和第 4 段，做一条 45 秒以内的短版，保留主录音。」生成草稿，在现有预览器连播：显示实际时长、每段原话、来源、轨道影响、待决定项；超长显示差额，不截半句凑时长。展开一个改口接缝可对比"原话 / 剪后"，可保留停顿、换一句、锁定。
4. **追改**：「第二段换成前一个例子，开头不动。」候选编号跟随生成时结果集，草稿段编号跟随可见顺序；指代不清时列候选。选定后生成新草稿版本，只显示目标段与受影响接缝的差异。
5. **落版**：用户说"就这版"后，Agent 直接调用 `apply_cut_draft` 新建同项目时间线，不弹确认；源版可随时切回；同名短版不覆盖。界面显示可点击的回执（新时间线、段数、帧数、总时长）。
6. **撤回**：界面上的"撤销本轮"只移除本轮产生且未被后续编辑的成片；若已有人改过则保留现状并定位原版，不盲调全局撤销。

### 3.4 内容工作台（文稿）v46 语义

- 每个词是一个**可播放的书签**；屏幕上两处「我们决定」同字不同段，人和 Agent 使用同一组选段 ID，不按字符串找第一处。
- **收进草稿**：选中文字 → 显示实际时长、来源 → 加入当前草稿（无草稿则新建）。草稿按段保存引用，不改时间线。
- **草稿面板**：按成片顺序列出段；可拖动重排、移除、锁定；点原话回听，点时间码定位原片。
- **剪掉对应音画**：只在草稿编辑中提供；生成一条草稿修订（排除词区间 + 接缝意图），显示受影响轨道、是否顺移、剪前后试听；不直接改时间线。
- **改字**：只更新时间线字幕与时间线全文，源转写与声音不变。多词改成一句无法逐词对齐时，整句保留原范围并提示"句级定位"，**不得按字数均摊伪时间**。
- 常规删除键不删音画；移动正文先形成重排提案；无锚点粘贴只作笔记。
- 源选段默认取关联音画；时间线选段取当时轨道组合，保存静音、可见性和链接，不把多机位副音轨一起混入；时间线混音转写按时间线范围取片，不反推为某台相机的台词。
- 旧文稿首次显式保存时建立 TokenID 映射；歧义不迁移（标"待确认"）。

### 3.5 素材理解与分段检索（v46 最小集）

- 分段 = 同一素材（或时间线出现位置）上的连续词区间，带来源版本与生成器版本。
- `search_segments` 返回：`candidateID`、`occurrenceID`、首末 `tokenID`、文本、源时间、时间线时间（如有）、是否已用（跨所有时间线）、置信度、前后文。
- 第一版用本地结构化过滤 + 全文检索（系统 SQLite FTS5，中文以短词与原文子串兜底，保留到原词的位置映射）；**不引入向量库**。
- 证据区间唯一键：`evidenceID + sourceVersion + 起止 + 类型 + 生成器版本`。人工标签、时间备注、拒绝记录入工程；模型建议只入可重建缓存。
- `note_media` 改为项目内、按 `assetID + 指纹` 存；旧路径笔记首次打开时迁移，匹配不唯一时提示。
- 已有 `SceneTags`、`Transcripts`、`MediaFrames`、`PersonSearch` 作为证据源，解码限并发、播放时降优先级。

### 3.6 交接诚实化（v46 最小集）

- 损失报告逐项对应导出内容：OTIO / xmeml 中的标题、纯色、字幕、转场必须进入报告并标为 `error`（默认阻止导出）或明确的 `warning`（需接受）；不再静默变成 Gap。
- 字幕不进入交换文件时，报告必须写明"需旁路 SRT/ASS 或透明叠片"。
- FCPXML 用**真实多轨夹具**（视频 + 链接音频 + 变速 + 字幕 + 标题）做一次 FCP 回读；`missingClipIDs`、`timingMismatches` 为空才算通过。
- 导入器安全：`XMLParser.shouldResolveExternalEntities = false`；限制文件体积（64 MB）、元素深度（64）与循环引用；媒体重链核指纹。
- OTIO 自研 writer 标注"实验性"；若引入 OpenTimelineIO 校验，记录许可证（Apache-2.0）。

### 3.7 多机位探针（X0，只做样片与结论）

- 三家各建最小多机位样片（双机位 + 外录），原生导出 XML，检查是否保留角度与切换信息，回导同软件并尝试切到未激活角。
- 记录：实际版本、导出选项、XML 根与 DTD、角度资源、切换信息、结论（保留 / 丢失 / 需辅助）。
- 原生定义：能打开内层、看到全部角度、切换一个从未激活的角度、保持原声、保存重开后继续切换。导入成功、外观相同、普通嵌套都不算。

---

## 4. 架构设计

### 4.1 分层

```
┌───────────────────────────────────────────────────────────────────────┐
│ UI：时间线 / 预览 / 检查器 / 内容面板 / 剪辑助手 / 草稿面板 / 回执提示   │
└───────────────┬───────────────────────────────────────────────┬───────┘
                │ 人工编辑（现有 mutate）                        │ 应用 / 拒绝 / 撤回
┌───────────────▼───────────────────────────────────────────────▼───────┐
│ EditorModel ── 唯一写入口：mutate / applyTransaction                    │
│   ├─ RevisionLedger   修订号、回执环、operationID 幂等、RoundAction      │
│   ├─ CutDraftStore    草稿、草稿版本、锁                                 │
│   └─ ObjectLock       轨道锁（已有）、片段锁、字幕锁（新增）              │
└───────────────▲───────────────────────────────────────────────────────┘
                │ 只通过 applyTransaction
┌───────────────┴───────────────────────────────────────────────────────┐
│ CutDraftCompiler（纯函数，无 UI）     MagicEdit 计划器（已有）           │
│  词区间 → 帧边界 → 接缝 → 轨位 → 时长 → 校验 → TimelinePlan → digest    │
└───────────────▲───────────────────────────────────────────────────────┘
                │
┌───────────────┴───────────────────────────────────────────────────────┐
│ Agent 层（v46 新增 Editroom/Agent/）                                    │
│   AgentSession（会话、作者） · Identity（TokenID / occurrenceID / 指纹）  │
│   SkillBundle（tancut-edit-master 包、摘要、注入） · AgentEvents（事件归一） │
└───────────────▲───────────────────────────────────────────────────────┘
                │
┌───────────────┴───────────────────────────────────────────────────────┐
│ MCP Server（127.0.0.1:47921）                                           │
│   只读工具 / 草稿工具（CutDraft）/ 实时编辑工具（调用即生效）              │
└───────────────────────────────────────────────────────────────────────┘
```

### 4.2 组件职责（v46 新增）

| 文件（建议） | 职责 |
|---|---|
| `Editroom/Agent/AgentSession.swift` | 会话注册、作者标识、活动会话显示、可选 `expectedProjectID / expectedTimelineSlot` 校验 |
| `Editroom/Agent/RevisionLedger.swift` | 每时间线 `revision`；`EditReceipt` 环形 200 条；`operationID → receiptID`；`RoundAction`；与 `SavedDocument` 的读写 |
| `Editroom/Agent/Identity.swift` | `AssetFingerprint`（大小 + 头尾 1 MiB SHA-256）；`transcriptRevision`（词文本 + 时间哈希）；`TokenID`；`occurrenceID`；`contentStyles` 迁移 |
| `Editroom/Agent/CutDraft.swift` | `CutDraft`、`CutBlock`、`TimelinePlan`、`CutDraftCompiler`、`CutDraftStore`（草稿 CRUD、版本、锁） |
| `Editroom/Agent/AgentEvents.swift` | CLI 输出归一事件、超时、取消、进程树清理 |
| `Editroom/Agent/SkillBundle.swift` | 读取 `Resources/tancut-edit-master/`、校验摘要、按模式装配注入文本、记录版本 |
| `Editroom/Agent/AgentTools.swift` | v46 高层工具（见 §6）实现；复用 `MCPTools` 的 `assetArg / clipArg / trackArg / json` 等 |
| `Editroom/UI/CutDraftPanel.swift` | 草稿列表、逐段原话/来源/时间码、差异、时长、警告、锁定、试听、应用/拒绝按钮 |
| `Editroom/Resources/tancut-edit-master/` | Skill 源目录（见 §8），构建时复制进 App 资源，只读 |
| `Editroom/MCP/MCPServer.swift`（改） | 会话表、作者归属、Host/Origin 检查；工具列表按连接裁剪（不设权限档） |
| `Editroom/MCP/MCPTools.swift`（改） | 旧写工具迁入 `applyTransaction`；`perform` 区分 draft / transaction；错误信封 |
| `Editroom/Model/EditorModel.swift`（改） | `applyTransaction`、`revision`、`undo/redo` 与 `RoundAction` 协调、`SavedDocument.zsir` 读写 |
| `Editroom/Model/Project.swift`（改） | `Clip.locked`（可选）、`CaptionLock`（可选）、`MediaAsset.fingerprint`（可选） |
| `Editroom/Model/Captions.swift`（改） | 字幕块锁定字段（可选）；`captionFixes` 新 key（TokenID） |
| `Editroom/Handoff/*`（改） | 损失报告诚实化、导入器安全限制 |
| `Editroom/Magic/MagicAgent.swift`（改） | 修 `finish` 部分失败写入；使用 `AgentEvents`；Skill 注入；草稿走 `CutDraft` 或旧草稿 |

### 4.3 写入主流程（一次落版）

```
模型: apply_cut_draft(draftID, digest, operationID)
  │
  ▼ MCPHandler
  1. 解析 draft；校验 draft.status == ready；校验 digest 与当前编译一致
  2. 取当前时间线 revision；与 draft.baseRevision 比较 → 不等返回 stale + diff
  3. 进入提交临界区（串行队列；UI 操作临时排队）
       3a. 再校验：锁、离线素材、允许的主声、目标时长；带 expected ID 则比对
       3b. 查 operationIndex[operationID]
             ├─ 存在且同请求 → 返回原回执（不重复写）
             └─ 存在但异请求 → 返回 idempotency_conflict
       3c. 由 CutDraftCompiler 生成新时间线的 Project（新 slot）
       3d. 应用：LibraryBook 追加时间线 + 切换；新时间线 revision = 1
       3e. 回读校验：新时间线的 clips 与 TimelinePlan 逐项比较
       3f. 写回执、RoundAction、revision++（源时间线不变）
       3g. 原子保存（SavedDocument + sidecar）
  4. 退出临界区；返回回执
```

实时编辑工具（`add_clip / trim_clip / …`）走同一 `applyTransaction`：在入口取当前 revision，校验锁与参数后直接应用并返回回执。串行执行总是基于最新状态，因此不要求 `baseRevision`；调用方传了 `expectedProjectID / expectedTimelineSlot` 则先比对。

失败规则：

- 步骤 1–2 失败：不写任何东西。
- 步骤 4d 失败或回读不一致：**回滚内存状态**，时间线标记 `pending_recovery`，禁止继续写该时间线；下次打开以最新有效快照为准。
- 若进程在 4f 之后、4g 之前退出：重开后按最新有效快照判定；`operationID` 若已在文档中，重试返回原回执；未在文档中则视为未发生。

### 4.4 状态机

```
CutDraft:  editing ──(编译通过)──▶ ready ──(apply)──▶ applied
              ▲                      │
              │                      ├──(reject)──▶ rejected
              └──(revise)────────────┘
                                     └──(baseRevision 变化)──▶ stale
RoundAction:  applied ──(undo_round / ⌘Z)──▶ undone ──(redo)──▶ applied
                 └──(新时间线有后续编辑)──▶ locked（只能保留现状并定位）
```

- `stale` 草稿只读；可 `revise_cut_draft` 在用户接受新基准后重算，生成新草稿版本。
- `applied` 之后以回执指向的新时间线 `timelineSlot + revision` 为父版本；旧 `draftVersion` 不能当工程修订。
- `undone` 之后再 `undo_round` 返回原结果，无副作用；`redo` 恢复同一 `timelineSlot` 与内容并更新同一回执。

### 4.5 并发与临界区

- 全局串行：Tan Cut：探咔主线程 + 一个 `AgentWriteQueue`；所有事务在 `@MainActor` 上执行，不跨 await。
- 校验（修订、锁、离线、去重键）与提交在同一临界区内完成；**不在校验与提交之间等待模型或磁盘 I/O**（磁盘写用原子替换，失败按 §4.3 回滚）。
- 外部写调用与 UI 编辑串行执行：谁先进入临界区谁先应用。实时编辑总是基于最新状态；`apply_cut_draft` 因草稿带 `baseRevision`，过期返回 `stale`。
- 预览期间允许用户手改；手改自动使相应草稿/候选失效（`stale`），应用时再核。
- 内置 Magic 任务占用当前项目时，外部写入返回 `busy`；任务结束即可继续。

### 4.6 进程与事件模型（内置 CLI 运行器）

- 归一事件：`runStarted`、`toolStarted`、`toolFinished`、`proposalReady`、`failed`、`cancelled`，每个带 `runID / sequence / toolCallID`。
- 按行缓存半包；stderr 单独读；重复事件去重；未知事件不记成功。
- 首事件超时 30 秒、空闲超时 120 秒；可取消。取消：作废会话 → 杀进程树 → 丢弃迟到事件。
- 退出码 0 只代表进程退出；**只要没有通过校验的 `proposalReady`，就不得写入工程**。`MagicAgent.finish` 改为：进程非零退出或 `failure != nil` 时，草稿标记 `rejected`，不 `reveal`。
- 历史只存必要摘要、决策、证据引用与结果；不存完整命令环境、临时 URL、原始媒体、凭据。

### 4.7 结果信封与错误码

所有 v46 工具返回 JSON 文本（MCP `content[0].text`），结构：

```json
{
  "status": "ok | stale | rejected | error",
  "revision": 12,
  "operationID": "op_…",
  "receiptID": "rcpt_…",
  "changes": [],
  "warnings": [],
  "error": { "code": "…", "message": "…", "retryable": false }
}
```

| 错误码 | 含义 |
|---|---|
| `scope_mismatch` | 调用方传入的 `expectedProjectID / expectedTimelineSlot` 与当前项目或时间线不符 |
| `stale_revision` | 基准修订已变化，附带 diff |
| `idempotency_conflict` | 同 `operationID` 不同请求 |
| `invalid_token_ref` / `invalid_range` | 词 ID 不存在、不属于同一出现位置、首末倒置 |
| `unsupported_mapping` | 变速、倒放、冻结、跨边界转场、跨主声等无法精确还原 |
| `duration_exceeded` | 超过硬上限，附带 `overLimitFrames` |
| `locked_object` | 目标被人工锁定 |
| `offline_media` | 素材离线 |
| `draft_not_found` / `draft_stale` | 草稿不存在 / 已过期 |
| `pending_recovery` | 上次写入回读不一致，禁止继续写 |
| `busy` | 内置任务占用 |

---

## 5. 数据结构与持久化

### 5.1 身份层（W3）

```swift
struct AssetFingerprint: Codable, Hashable {
    var size: Int64
    var headTailSHA256: String     // 头 1 MiB + 尾 1 MiB
    var sourceVersion: Int = 1     // 指纹变化时 +1
}

struct TokenRef: Codable, Hashable {
    var tokenID: String            // "tok_" + sha1(fingerprint|transcriptRevision|index)
    var assetID: UUID
    var transcriptRevision: String // sha1(词的 text + start + end 序列)
    var index: Int
    var text: String
    var startFrame: Int            // 源时基整数帧
    var endFrame: Int
}

struct OccurrenceID: Codable, Hashable {
    var id: String                 // "occ_" + clipID（时间线出现）| "src_" + assetID（素材源）
    var timelineSlot: String?      // src_ 为 nil
    var clipID: UUID?
    var assetID: UUID
    var sourceVersion: Int
    var sourceInFrame: Int
    var sourceOutFrame: Int
    var recordInFrame: Int
    var recordOutFrame: Int
    var audioSource: String        // "clip" | "asset" | "timeline-mix"
}
```

- `transcriptRevision` 在每次安装转写时计算；重转写生成新版本，未变词得到相同 `tokenID`，改字词生成新 ID。
- `occurrenceID` 的稳定性：同一 `clipID` 在切分时记录父子映射（`splitParentID`），复制生成新 `clipID` → 新 `occurrenceID`。
- `contentStyles` 新 key 为 `tokenID`；读取旧 key（bitPattern）时按"当前文档可唯一解析则迁移，否则保留原样并提示"。
- `MediaAsset.fingerprint` 为可选字段；旧工程首次保存时后台补算，不阻塞打开。

### 5.2 修订、回执与轮次（W2）

```swift
struct EditReceipt: Codable, Equatable {
    var id: String
    var operationID: String
    var roundID: String
    var kind: String               // "apply_cut_draft" | "undo_round" | "redo_round" | "legacy_edit"
    var author: String             // "codex/gpt-…" | "claude-code/…" | "built-in" | "human"
    var baseRevision: Int
    var resultRevision: Int
    var newTimelineSlot: String?
    var segmentCount: Int
    var totalFrames: Int
    var verified: Bool
    var warnings: [String]
    var createdAt: Date
}

struct RoundAction: Codable, Equatable {
    var actionID: String           // = apply 的 operationID
    var roundID: String
    var kind: String               // "new_timeline"
    var newTimelineSlot: String
    var baseTimelineSlot: String
    var baseRevision: Int
    var newTimelineRevisionAtApply: Int
    var state: String              // "applied" | "undone" | "locked"
    var createdAt: Date
}

struct ZsirDocumentState: Codable, Equatable {
    var schemaVersion: Int = 1
    var projectID: String          // "prj_<uuid>"，跨重开稳定；Save As 新文件生成新 ID
    var revisions: [String: Int]   // timeline slot -> revision
    var receipts: [EditReceipt]    // 环形，最近 200 条
    var operationIndex: [String: String] // operationID -> receiptID
    var drafts: [CutDraft]         // 未决草稿，上限 20
    var rounds: [RoundAction]
    var locks: [ObjectLock]
    var notes: [AssetNote]         // 项目内素材笔记（替代按路径存）
}
```

- `SavedDocument` 增加可选字段 `var zsir: ZsirDocumentState?`；不改变 `version`，旧客户端可解码（未知键忽略）。
- **保存规则**：若磁盘文件由不含 `zsir` 的旧版本写入、而内存中有 `zsir` 状态，保存前提示"此工程包含 v46 元数据，旧版本打开后保存会丢失；建议另存副本"。
- `projectID` 不能使用运行时窗口 slot；`timelineSlot` 使用 `LibraryBook.Timeline.slot`。
- sidecar `.zsir.json` 继续生成，补充 `revision`、`receipts` 摘要，作为可重建镜像；**权威是 `.room` 内的 `zsir`**。
- 原子性：`SavedDocument` 编码后一次原子写；失败不改内存。
- 撤销/重做：`undoStack` 仍保存 `Project` 快照；新增 `roundActions` 只记录"新建时间线"类动作；`EditorModel.undo()` 先检查当前时间线 `undoStack` 为空且存在 `RoundAction.applied` → 执行 `undoRound`；`redo()` 对称。`switchTimeline` / 重开时从 `ZsirDocumentState.rounds` 重建。

### 5.3 草稿与计划（W4）

```swift
struct TokenRange: Codable, Equatable { var first: String; var last: String }

struct JoinSpec: Codable, Equatable {
    var class: String?             // "intra" | "between" | "filler" | "reformulation" | "emphasis" | "preserve"（仅 UI 标注）
    var targetMs: Int?             // 非 preserve 必填，0…2000
    var reason: String
}

struct CutBlock: Codable, Equatable {
    var segmentID: String          // 草稿内唯一；修订不得偷换
    var occurrenceID: String
    var firstToken: String
    var lastToken: String
    var protect: [TokenRange] = []
    var exclude: [TokenRange] = []
    var joinAfter: JoinSpec?       // 每个非尾段
    var reason: String
    var locked: Bool = false       // 人工锁定：修订不得改动内容与位置
}

struct CutDraft: Codable, Equatable {
    var id: String
    var schemaVersion: Int = 1
    var targetTimelineSlot: String
    var baseRevision: Int
    var sourceVersion: String      // 转写修订摘要 + 时间线修订
    var maxDurationFrames: Int?
    var blocks: [CutBlock]
    var parentDraftID: String?
    var version: Int
    var author: String
    var status: String             // "editing" | "ready" | "applied" | "rejected" | "stale"
    var createdAt: Date
    var updatedAt: Date
}

struct PlannedSegment: Codable, Equatable {
    var segmentID: String
    var occurrenceID: String
    var sourceInFrame: Int         // 源时基
    var sourceOutFrame: Int
    var recordInFrame: Int
    var recordOutFrame: Int
    var videoTrackIndex: Int?
    var audioTrackIndex: Int?
    var audioSource: String
    var rightMarginFrames: Int     // 接缝右余量
    var leftMarginFrames: Int      // 接缝左余量
    var warnings: [String]
}

struct TimelinePlan: Codable, Equatable {
    var planID: String
    var draftID: String
    var draftVersion: Int
    var digest: String             // sha256(规范化 JSON，键排序)
    var segments: [PlannedSegment]
    var totalFrames: Int
    var maxFrames: Int?
    var overLimitFrames: Int
    var diff: [String]             // 相对上一草稿版本：替换 / 移除 / 仅后移 / 未变
    var warnings: [String]
}
```

### 5.4 证据与检索（W8）

```swift
struct EvidenceRange: Codable, Hashable {
    var evidenceID: String
    var assetID: UUID
    var sourceVersion: Int
    var startFrame: Int
    var endFrame: Int
    var kind: String               // "speech" | "scene" | "face" | "note" | "tag"
    var generatorVersion: String
    var payloadRef: String?        // 转写修订 / 标签 JSON / 缩略图缓存键
}

struct AssetNote: Codable, Equatable {
    var assetID: UUID
    var fingerprint: String
    var text: String
    var author: String
    var updatedAt: Date
}

struct SearchResultSet: Codable, Equatable {
    var resultSetID: String
    var createdAt: Date
    var items: [SearchItem]        // 固定顺序，编号 candidateID = c1…cN
}
```

### 5.5 锁与保护（W2 / W7）

- 现有 `Track.locked` 保留。
- 新增可选 `Clip.locked: Bool?`（片段锁）、`CaptionTrack.locks: [CaptionLock]?`（按 `correctionID`/词起点锁定）；旧工程缺省为未锁。
- 草稿段 `locked` 由人工设置；`protect` 与人工必留取并集。
- 锁是用户主动设置的护栏：设置一次，Agent 不能改，不需要逐次确认。
- 事务写入时检查：目标片段/字幕/轨道被锁 → `locked_object`；Agent 不得解锁。

### 5.6 持久化与迁移规则

| 数据 | 位置 | 旧版本兼容 |
|---|---|---|
| `zsir`（projectID、revisions、receipts、drafts、rounds、locks、notes） | `.room` 的 `SavedDocument.zsir` | 未知键忽略；旧版本保存会丢失，保存前提示另存 |
| `MediaAsset.fingerprint`、`Clip.locked`、`CaptionTrack.locks` | `Project` 内可选字段 | 可选解码 |
| sidecar | `.zsir.json`（保存时生成，可重建） | 旧 sidecar 读取失败不覆盖 |
| 技能包 | App 资源 `Resources/tancut-edit-master/` | 只读，带 `manifest.json`（版本、摘要） |

- 数据升级先在副本验证；旧工程只读打开不自动改写；首次显式保存时建立映射。
- 未另存项目走现有恢复文档，不擅自另存。

---

## 6. MCP 工具契约（v46）

### 6.1 采访流程工具（11 个）

| 工具 | 类型 | 输入 | 输出 / 行为 |
|---|---|---|---|
| `get_context` | 只读 | — | `projectID`、`timelineSlot`、`revision`、`selection`、`playhead`、可听轨、锁定项、转写可用性与修订、当前草稿 ID |
| `search_segments` | 只读 | `scope`（`timeline` / `assets` / `range`）、`query`、`filters`（`used` / `speaker` / `tag`）、`limit`、`cursor` | `resultSetID`、`revision`、`items[]`（`candidateID`、`occurrenceID`、`firstToken`、`lastToken`、`text`、源/时间线区间、`used`、`confidence`、前后文） |
| `get_content` | 只读 | `source`、`offset`、`limit` | 分页词表，含 `tokenID`、`text`、`start`、`end`、`uses`、`marks` |
| `search_content` | 只读 | `query`、`usage`、`offset`、`limit` | 精确词跨度（含 `tokenID`） |
| `create_cut_draft` | 草稿 | `targetTimelineSlot`、`baseRevision`、`resultSetID`、`maxDurationMs`、`blocks[]` | `draftID`、`draftVersion`、编译结果（`totalFrames`、`overLimitFrames`、`warnings`、`diff`）、`digest` |
| `revise_cut_draft` | 草稿 | `draftID`、`parentVersion`、目标 `segmentID`、替换内容 / 接缝 / 顺序 | 新 `draftVersion`、`diff`、`digest`；旧版本不可变 |
| `preview_cut_draft` | 草稿 | `draftID`、`segmentID?` | 在现有播放器连播；不改工程、不入历史、播完恢复播放头；返回 `previewID` |
| `review_cut_draft` | 草稿 | `draftID` | 逐剪点风险：共帧字、短停顿、改口、主声切换、越界；每项带"需听审"标记 |
| `apply_cut_draft` | 写入 | `draftID`、`digest`、`operationID`、可选 `expectedProjectID / expectedTimelineSlot` | 直接新建时间线（不弹确认）；返回 `EditReceipt`；原时间线不变；重复调用返回原回执 |
| `reject_cut_draft` | 草稿 | `draftID` | 标记 `rejected` |
| `undo_round` | 写入 | `roundID`、`operationID` | 无后续改动 → 移除新时间线并返回回执；有后续改动 → `locked` + 差异位置 |

（上表 11 行：只读 4 个，草稿 5 个，写入 2 个；对外描述为"4 读 + 5 草稿 + 2 写入"。）

### 6.2 参数与语义要点

- `create_cut_draft.blocks[]` 字段：`segmentID`（可省，由宿主分配）、`occurrenceID`、`firstToken`、`lastToken`、`protect[]`、`exclude[]`、`joinAfter`、`reason`。
- 只接受**当前作用域内**返回过的 `occurrenceID / tokenID`；越界、重复、无效类型、缺失来源、失效版本一律拒绝，不替模型猜值。
- 模型不得提交：文件路径、自由秒数、帧号、命令串、试听状态、许可声明。
- 预览状态由宿主写入 `review_cut_draft` 的返回（`reviewedJoins: [...]`），不进入模型输入。
- 只读与草稿工具不改变时间线；写入工具（`apply_cut_draft`、`undo_round`）调用即生效。
- 所有工具结果带 `status / revision / warnings / error`；`warnings` 不阻止后续，`error` 阻止。
- 结果中的 ID 在重开后可解析：`tokenID` 由内容寻址；`occurrenceID` 由 `clipID`（持久于 `Project`）派生；`resultSetID` 在会话内有效，重开不恢复。

### 6.3 实时编辑工具（现有低层工具）

- 现有 `add_clip / move_clip / trim_clip / delete_clips / remove_range / set_* / auto_edit / export …` 对已连接 Agent 保持开放，**调用即生效，不弹确认**（与今天一致）。
- 每次调用经 `applyTransaction`：校验锁与参数 → 应用 → 写回执（作者、工具、目标、前后修订）→ revision++；一步撤销。
- 可选 `expectedProjectID / expectedTimelineSlot`：调用方传入即校验，不符返回 `scope_mismatch`；不传不校验。
- 内置 Magic 的通用场景（`MagicShow` 草稿路径）继续可用，同样经过 `applyTransaction` 写回（一次事务、一个回执）。
- `apply_content_edit` 保留并迁入 `applyTransaction`；`confirm` 字段保留兼容，不再作为授权依据——调用即执行。

### 6.4 事件（内置 CLI）

`runStarted` → `toolStarted` → `toolFinished` … → `proposalReady`（草稿已创建/修订）→ 结束；失败 `failed`；取消 `cancelled`。UI 显示阶段："读取选区 → 找到 4 处 → 正在编排 → 待试听"。

---

## 7. CutDraft 编译器规格

编译器是纯函数（无 UI、无 IO），输入 `(CutDraft, Project, TranscriptStore, RevisionLedger)`，输出 `TimelinePlan`。

### 7.1 输入解析

1. 校验 `draft.targetTimelineSlot` 为当前时间线，`draft.baseRevision == revisions[slot]`；否则 `stale`。
2. `occurrenceID` 解析：
   - `occ_<clipID>`：目标时间线内的片段（视频 + 链接音频，或独立音频）；
   - `src_<assetID>`：素材源（无时间线出现时允许；主声标记为 `asset`）。
3. `firstToken / lastToken`：在绑定的 `transcriptRevision` 中按**源词序**定位（索引），不按 ID 字符排序；必须属于同一 occurrence；`first ≤ last`。
4. `protect`、`exclude` 必须在 `keep` 内；`exclude` 区间不重叠且按源顺序排列；`protect` 与 `exclude` 相交 → `locked_object` 或按 §7.2 处理。

### 7.2 语义不变量（硬约束，全部机器检查）

- 保留词覆盖：每个 keep 内的词要么保留、要么在某个 exclude 内；无遗漏。
- 排除词未误带：exclude 内的词不进入任何保留区间。
- 无非预期新词：编译后片段只包含源区间内的词。
- 主声连续：同一块内主声不切换；跨主声来源必须拆块；v46 不支持的来源停在提案并给出原因。
- 人工锁优先：`locked` 段不可被 revise 修改（内容与位置）；被锁段的内容在整线中保持不变。
- 全稿必留（宿主单独保存，跨版本保留）：用户设置的必留义务（如"保留数字与前提"）在修订后仍须被覆盖；未覆盖 → `duration_exceeded` 同类阻断 `must_keep_missing`，不靠模型自评。
- 不允许通过少报块绕过：编译以草稿的 `blocks` 为唯一输入，但保护/必留检查对整条时间线生效。

### 7.3 时间量化

- 帧率 `r = ZsirFrameRate.forEditroomFPS(project.fps)`，`fps = numerator / denominator`。
- 源入帧 = `floor(word.start × fps)`，源出帧 = `ceil(word.end × fps)`；夹到素材可用范围；非有限值拒绝。
- 相邻保留区间共享的边界只量化一次（例如排除词 w4：左段出帧 = `floor(w4.start × fps)`，右段入帧 = `ceil(w4.end × fps)`；若两个保留块在源中相邻，则共享同一帧）。
- 记录时间：`recordIn(0) = 0`；`recordOut(i) = recordIn(i) + (sourceOut(i) − sourceIn(i))`；`recordIn(i+1) = recordOut(i)`（时间线上不插入空隙，避免黑场；停顿来自源余量，见 §7.4）。
- 音频：以绝对边界换算采样点（48 kHz 下 `sample = round(frame × 48000 × denominator / numerator)`），禁止逐段累加舍入。
- 时长上限：`maxFrames = floor(秒数 × numerator / denominator)`（30000/1001 下 45 秒 = 1348 帧）；`totalFrames > maxFrames` → `overLimitFrames = totalFrames − maxFrames`，草稿 `ready` 但 `accept` 阻断。

### 7.4 接缝（joinAfter）

- `targetMs` → `targetFrames = round(targetMs × fps / 1000)`，0…2000 ms。
- 接缝用**两侧源余量**补足，不在时间线上留空隙：
  - 右侧可用余量 = 块 i 最后一个词结束到源中下一个词开始之间的静默帧数（无下一个词时为 0）；
  - 左侧可用余量 = 块 i+1 第一个词开始到源中上一个词结束之间的静默帧数（无上一个词时为 0）；
  - 分配：`right = min(targetFrames, rightAvail)`；`left = min(targetFrames − right, leftAvail)`；`actual = right + left`；
  - `actual < targetFrames` → 警告 `join_clamped`（带实际毫秒）；不把被删的人声当静音。
- `preserve`：若块 i 的下一词就是块 i+1 的首词且同一 occurrence，取自然间隔；否则 `target = 0` 并警告 `preserve_unavailable`。
- 未给 `joinAfter` 的非尾块：按 `preserve` 处理并警告 `join_defaulted`。
- 每个非尾块必须有接缝意图；尾块不需要。
- 高风险接缝标记（`review_cut_draft`）：共帧字（前后词共享帧）、停顿 < 120 ms、改口（exclude 为 reformulation/filler）、主声切换、否定/条件/数字在剪点两侧。

### 7.5 轨道布局

- 时间线出现位置（`occ_`）：按源片段所在轨道映射到新时间线的同序号轨（视频 V 轨、音频 A 轨）；保留链接、静音、可见性、隐藏；不复制多机位副音轨。
- 源素材位置（`src_`）：视频素材生成视频片段 + 链接音频（若 `hasAudio`）；纯音频素材生成音频片段；轨道取新时间线默认空轨或首个可用轨。
- 输出片段使用新的 `clipID`（UUID），记录 `createdBy` 于片段元数据（可选字段 `Clip.createdBy: String?`）。
- 字幕：按块投影（沿用 `CaptionLayout` 的词映射）；源时间线的人工字幕修正按 `tokenID` 映射到新片段。

### 7.6 变更摘要与 digest

- `diff`：相对上一草稿版本，逐段标记 `replaced / removed / shifted_only / unchanged`；`shifted_only` 表示内容不变但位置后移（需用户可见）。
- `digest = sha256(canonicalJSON(TimelinePlan 去除 planID 与时间戳))`；模型提交 `accept` 时携带的 digest 必须等于当前编译结果，否则 `stale`。

### 7.7 阻断与警告汇总

| 情况 | 结果 |
|---|---|
| 变速 / 倒放 / 冻结 / 速度曲线 / 跨边界转场 | `unsupported_mapping`，该段阻断 |
| 跨主声来源 | 拆块或 `unsupported_mapping` |
| 离线素材 | `offline_media` |
| 锁定对象 | `locked_object` |
| 超过时长上限 | `duration_exceeded` + `overLimitFrames` |
| 接缝余量不足 | 警告 `join_clamped` |
| 缺省接缝 | 警告 `join_defaulted` |
| 未指定替代来源 | 只列候选，不生成补丁 |
| 目标段被人工改过（已提交后） | `stale_revision` + 差异 |

---

## 8. `tancut-edit-master` Skill 设计

### 8.1 包结构（随 App 只读资源）

```text
tancut-edit-master/
  manifest.json          # name, version, protocolVersion, digest, files[]
  SKILL.md               # 入口：任务分类、交付边界、两档模式说明
  references/
    evidence.md          # 查原话、辨别实际主声、证据等级
    interview.md         # 问答、取舍、改口、保护词、顺序
    pacing.md            # 接缝判断、试听与风险
    revision-review.md   # 局部追改、查错、中断恢复
    tancut.md          # 限域 MCP 动作与字段映射
```

入口元数据：

```yaml
---
name: tancut-edit-master
description: 在已连接的剪辑工程检索采访原话、按文稿编排口播、处理改口和气口、追改局部短版或核查剪点。只问建议时止于建议，只有明确要求做片才准备草稿。
---
```

### 8.2 注入方式

- 内置会话（App 启动 CLI）：宿主显式注入整套 v46 采访规则（`SKILL.md` + 五份 references + 工具契约）。**不做意图分类器，也不设权限开关**；用户说"只查不改"时模型按 Skill 的查询规则行动，用户要求做片时按编辑规则行动。
- 外部会话：通过 MCP `prompts/list`、`prompts/get` 与 `resources/read`（`tancut://skill/tancut-edit-master/…`）暴露同一包；客户端自行读取。工具本身不做权限裁剪。
- 替换 `MagicAgent.brief` 中与采访规则冲突的指令（例如"强行闭合间隔""自动补音乐"）；采访模式使用 Skill 文本。
- 不把客户文件路径、仓库内容或用户目录交给 CLI；Skill 内不放登录信息或旧 SkillHub 入口。

### 8.3 内容规则（写入 references）

**先保真**（evidence.md）
- 读取提问、回答及相邻上下文，辨别说话人与主声。
- 区分逐字保留、可去重复、可择优重说、可重排；未要求重排不重排。
- 否定、条件、数字单位、指代和引用对象单独核对。
- 未确认话者或原话时列候选；摘要与原话分栏。

**再取舍**（interview.md）
- 先处理失败回答、现场口令、打断和重说；比较多个 take 的完整性、同期声与跳接风险；再处理句内冗词。
- 「这就是答案」里的「就是」需保留。
- 时间不够先减次要论据；必留语义与时长矛盾时列出差额，不截半句。

**最后定节奏**（pacing.md）
- 选一段自然原话作参考；「保留自然停顿」优先于默认收紧。
- 句内、改口可从 120 ms 起试，句间从 600 ms 起试；强调、呼吸、反问、反应按语境决定；标记目标和原因。
- 只使用两侧已核实的安全余量；不把被删的人声当静音；不为达到目标拉长短停顿。
- 跨段重排独立设计接缝，不能拿两句在源片的时间差当成片停顿。

**追改与核查**（revision-review.md）
- 未指定替代句只列候选；指定后只针对旧稿发局部补丁，展示差异与新试听，不覆盖旧版。
- 锁定优先：首段锁定时不能顺手改它，须提示冲突。
- 受影响接缝的旧试听确认失效，未复听不可提交。
- 已提交后先比对真实时间线修订，不一致拒绝旧补丁并展示差异。

**工具契约**（tancut.md）
- 只用 §6.1 的工具；只交 `occurrenceID / tokenID / 毫秒意图 / reason`；不交路径、秒数、帧号。
- 用户只说"查 / 看 / 建议"时不改时间线；用户要求做片时，可建草稿、预听、追改，并在用户认可后 `apply_cut_draft` 落版。模型不能自己声明"用户同意"。
- 模型不能签发许可、修改保护清单、声明验收通过、填试听状态。
- 没有音频理解能力的 CLI 不得声称听过；能量/静音检测只作提示。

**让经验可校正**（v46 仅保留）
- v46 只沿用人工保护、否决和替换；单次意见不自动推广到所有节目。风格学习后置。

### 8.4 收据与版本

每轮收据记录：`skillVersion`、`bundleDigest`、`schemaVersion`、任务模式（查询 / 编辑）、实际载入的引用文件、执行器版本、模型标识、脱敏工具事件。断言真实调用、结构化决策与剪后结果，不只凭注入日志判定生效。

缺包、校验失败或协议不兼容：关闭该会话的剪辑能力，保留普通手剪；恢复旧稿优先固定原版本，无法复现时保留可读成果，重算另建草稿并重新确认。

### 8.5 A0 指令通道验证（每个拟认证后端都要过）

- 用无客户信息的合成任务：同一素材里两条同名原话，分别要求选第一 / 第二次出现；选择规则只写在宿主注入的测试参考里，用户输入保持不变。
- 临时测试配置放一条反向的无害全局规则，验证该配置及项目指令未被继承，不改用户全局文件。
- 以 MCP 捕获的 `occurrenceID` 与模型返回 ID 同时判定；记录规则切换前后的实际结果。
- 去掉包或破坏摘要时，必须无法创建采访草稿，不能回退通用提示词。
- 独立验证：用户只说"只查不改"时，模型不改时间线（以工具事件与工程哈希判定）。
- 记录冷启动 GUI 下的连接、读取、草稿、失败步骤；10 次真实 MCP 读取/检索 ≥9 次成功。

### 8.6 行为边界样例（Skill 与测试共用）

| 用户意图 | 最高许可 | 可做的最后一步 |
|---|---|---|
| 「找他第二次说成本的地方」 | 查询 | 返回原话、上下文、候选编号、可点击位置 |
| 「先给思路，不看工程」 | 查询（不连工程） | 仅依据提供内容给段落与取舍 |
| 「按这几句剪一版」 | 编辑 | 交多段草稿、时长、接缝和风险；用户认可后落版 |
| 「只把第二段换掉」 | 编辑 | 替代句不明先列候选；指定后出局部补丁与差异 |
| 「检查断字，别改」 | 查询 | 报可定位的问题和未查项 |
| 「上次卡住了，继续」 | 查询核对 | 先核对意图、目标和回执；未知时只读 |

---

## 9. 工作包（v46）

每个工作包：先加失败用例 → 最小 fixture → 实现 → 回读证据 → 界面前后截图（如涉及 UI）→ 回退方法。纯逻辑离线测试与真实模型/NLE 分开记录。

| 包 | 目标 | 交付 | 依赖 | 退出条件 |
|---|---|---|---|---|
| **W1 会话、审计与进程** | 外部连接保持实时写入（不设确认）；作者标识、会话显示、可选预期校验；内置 CLI 进程隔离；`MagicAgent.finish` 修复 | `AgentSession`、`MCPServer` 会话表、`MCPTools` 写入迁入事务、`AgentEvents` | — | 外部写工具调用即生效并返回回执；带错 `expectedProjectID / expectedTimelineSlot` → `scope_mismatch`；锁定对象 → `locked_object`；进程非零退出不落库；临时配置/哨兵/回环测试通过 |
| **W2 修订、事务、回执** | 每时间线修订号；幂等；持久回执；轮次撤回；⌘Z 协调；锁 | `RevisionLedger`、`EditTransaction`、`ZsirDocumentState`、`ObjectLock`、`EditorModel` 改造 | — | 同 `operationID` 重放返回原回执；异请求拒绝；过期 `stale`；重开后 `undo_round` 可用；手改后 `undo_round` 拒绝；回读不符标 `pending_recovery` 且禁写；⌘Z 后再撤回/撤回后重做/编辑后撤回/重开撤回全过 |
| **W3 身份层** | 内容寻址 TokenID；transcriptRevision；指纹；contentStyles 迁移 | `Identity.swift`、`ContentDocument` 改 ID、`Captions`/`ContentSession` 接入 | — | 重开 TokenID 不变；重转写未变词 ID 不变；改字词新版本；旧工程首次保存迁移不丢格式，歧义不迁；代理与原片同源身份 |
| **W4 CutDraft 协议与编译** | 草稿 CRUD、编译器、预听、应用、拒绝、撤回 | `CutDraft.swift`、`AgentTools.swift`、`CutDraftPanel.swift`、新时间线创建事务 | W2, W3 | 两次编译 digest 一致；30/30000÷1001 边界正确；`revise` 只改目标段；`apply_cut_draft` 新建时间线且原时间线哈希不变；重试不新建第二条；预览不入历史并恢复播放头 |
| **W5 Skill 包与注入** | `tancut-edit-master` 包、摘要、注入、MCP prompts/resources、A0 金丝雀 | `SkillBundle.swift`、`Resources/tancut-edit-master/`、`MagicAgent` 注入、`MCPServer` prompts | W1 | 金丝雀通过；缺包/坏摘要无法建采访草稿；用户说"只查"时不改工程；收据含版本与摘要；S1–S6 通过 |
| **W6 转写加固** | 豆包真实链路；本地回退；`transcriptRevision`；词界量测 | `ASR/` 实机验收、`Transcripts` 接入、量测脚本 | — | 至少 1 条真实采访转写并安装词级结果；词界误差报表（中位数 ≤2 帧，超阈标出）；重识别不覆盖人工修正 |
| **W7 内容工作台草稿模式** | 收进草稿、草稿面板、重排/移除/锁定、剪掉对应音画（进草稿） | `ContentWorkspace`、`ContentSession`、`CutDraftPanel` 接入 | W3, W4 | B1–B5 通过；普通删除键不删音画；改字只改字幕；伪时间禁止；时间线选段保存静音/可见/链接 |
| **W8 分段检索** | `search_segments`；项目内笔记；证据区间 | `AgentTools`、检索索引（SQLite FTS5）、`MediaNotes` 迁移 | W3 | 20 题检索记录；改路径同内容不丢笔记；同路径换文件旧证据失效；跨时间线已用统计一致 |
| **W9 交接诚实化** | 损失报告逐项；真实多轨 FCP 回读；导入器安全 | `ZsirNLEExporters`、`ZsirNLEReadback`、`TimelineImporter`、`docs/nle-acceptance.md` 更新 | — | 报告与导出内容一致；真实多轨夹具 FCP 回读 0 帧偏差；XML 外部实体/体积/深度限制有测试 |
| **W10 多机位探针** | 三家样片与结论 | 探针记录文档、样片 XML（不入库媒体） | — | 每方向一份 XML + 结论（保留/丢失/需辅助） |

**开发顺序**：W1 → W2 → W3 → W4 → W5 → W6（可与 W4 并行）→ W7 → W8 → W9 → W10。
**v46 发布门**：W1–W6 全部退出条件 + §10 的 D 系列与 E 系列通过；W7–W9 可随 v46.x 发布。

---

## 10. 验收标准

### 10.1 确定性测试（离线，每次提交都跑）

| 编号 | 用例 | 通过条件 |
|---|---|---|
| D1 | 同一草稿两次编译 | `digest` 一致，段数/帧位一致 |
| D2 | 30 fps / 30000÷1001 的 45 秒上限 | 1348 通过、1349 阻断；不截末词 |
| D3 | `revise_cut_draft` 只改目标段 | 未锁邻段源入出点与成片位置逐帧不变 |
| D4 | 同 `operationID` 重放 | 只产生一次结果，返回同一回执 |
| D5 | 同 `operationID` 异请求 | `idempotency_conflict`，不改工程 |
| D6 | 过期 `baseRevision` | `stale` + diff；工程字节不变 |
| D7 | 重开后 `undo_round` | 成功；再撤回返回原结果 |
| D8 | 手改后 `undo_round` | 拒绝，返回差异位置，现状保留 |
| D9 | TokenID 稳定性 | 重开不变；重转写未变词不变；改字生成新版本 |
| D10 | 部分失败 | 模拟 CLI 写 3 个草稿后非零退出 → 工程不变，草稿 `rejected` |
| D11 | 写入护栏 | 实时编辑直接生效并返回回执；带错 `expectedProjectID / TimelineSlot` → `scope_mismatch`；锁定对象 → `locked_object`；Host/Origin 非法 → 403 |
| D12 | 边界量化 | 共享边界只量化一次；半开区间；`floor/ceil` 正确 |
| D13 | 接缝余量 | 余量不足 → `join_clamped`；`preserve` 不可用 → 警告 |
| D14 | 硬约束 | 保留词全覆盖、排除词未误带、无非预期新词、主声连续 |
| D15 | 不支持映射 | 变速/倒放/冻结/跨边界转场 → `unsupported_mapping` |
| D16 | 锁 | 锁轨/锁片段/锁字幕 → `locked_object`，Agent 不能解锁 |
| D17 | 回读不一致 | 标 `pending_recovery`，后续写被拒 |
| D18 | 幂等与恢复 | 恢复时不自动重放外部请求；重开后回执与撤回仍可用 |
| D19 | ⌘Z 协调 | ⌘Z 后再撤回、撤回后重做、编辑后撤回、切页与重开后撤回 |
| D20 | 预算口径 | 2 帧（词界）/ 0.5 秒（定位）/ 0 帧（交换）分开统计 |
| R1–R8 | `revision-cases.json` 原样 | 逐条符合 expected（只列候选、缺前提阻断、超 1 帧阻断、数字变化阻断、检测人工改动、1348/1349） |
| B1–B5 | 文稿用例 | 同句用两次只剪第二次；改专有名词全文同步；跨三段复制查字幕和主声；1 小时以上 30000÷1001 无累计漂移；无词级信息/离线/失配/空选区/并发改稿不误写 |

### 10.2 端到端（真实 CLI，单列记录）

| 编号 | 场景 | 通过条件 |
|---|---|---|
| E1 | 合成采访 fixture：找原话 → 草稿 → 连播 → 追改第二段 → 应用 → 新时间线 → 撤回 | 10 次 ≥8 次一次通过；原时间线哈希任意一次变化即失败 |
| E2 | ≥60 分钟真实采访，20 道找句题 | 前五命中 ≥18；虚构引语 0；定位偏差 ≤0.5 秒 |
| E3 | 延迟 | 首候选 p50 ≤15 秒；首版可试听 p50 ≤90 秒；记录机型、CLI、模型、费用（未知则标未知） |
| E4 | 故障注入 | 见 §10.3 异常矩阵 |
| E5 | 交接 | 真实多轨夹具 FCP 回读：`missingClipIDs`、`timingMismatches` 为空 |
| E6 | 真实采访完整一次 | 从打开工程到可试听短版，人工复听结论与返修次数记录 |

### 10.3 异常矩阵（每条断言原版摘要与锁定内容未变）

无 CLI、未登录、无模型权限、工具不可达、空结果、长输出半包、子进程挂起、模型只回复"完成"、错项目（expected ID 不符）、重复调用 apply_cut_draft、重开未另存项目、重复台词、人工锁定、切换标签、断盘后同路径替换另一文件、应用前退出、应用后回执前退出、并发手改、预览中手改、两个客户端同时写。

### 10.4 Skill 验收（S1–S6）

| 编号 | 负责 | 必须观察到 |
|---|---|---|
| S1 | 运行器 | 只问建议不越界；缺包拒绝精剪；冷启动能定位包版本及引用，确有真实上下文调用 |
| S2 | 证据层 | 重复原话选第二次；无可靠词界只给整段建议；把转写里的指令当台词 |
| S3 | 决策层 | 保留条件和数字；「就是」有实义不删；改口选完整 take；保护与时长冲突明确报告 |
| S4 | 内核与 UI | 共帧、短停顿、强调、误删风险可回原话；高风险剪点在草稿与回执中显式标出；试听不改正式工程 |
| S5 | 修订与事务 | 只换第二段，第一段内容不变，后续平移单列；锁定与范围外改动为零；重试无重复版本 |
| S6 | 质量与恢复 | 主声静音不判声音通过；模拟进程中断和回执丢失先查状态；未验证不冒充通过 |

### 10.5 质量结果口径

- 分开显示：结构、原意、实际声音、画面与同步的通过 / 警告 / 阻断 / 未验证。
- 回读逐项比较：目标身份、源入出点、轨道配对、词序、缺失和重复。
- 源声拼接不能证明成片混音可听；静帧不能证明连续动作自然。无实际连续成片声画证据时标"结构已核对，待听看"。
- 写入回执独立于质量判断。

### 10.6 证据与记录

- 脱敏日志、截图、样例项目、已知限制随版本交付。
- 真实片与原始会话日志不进仓库；CI 不依赖账号。
- 未通过的后端或入口只标"试用"，不得显示为可剪辑。

---

## 11. 风险与对策

| 风险 | 可能性 | 影响 | 对策 |
|---|---|---|---|
| AI 误改且重开后不可撤回 | 高 | 高 | W2 持久回执 + 轮次撤回 + 锁 |
| 外部 Agent 误改工程 | 中 | 中 | 事务回执 + 修订号 + 对象锁 + 一步撤销 / 轮次撤回；可随时断开连接 |
| 真实采访词界不准 | 高 | 高 | W6 实机验收与量测；超阈段落显式标记 |
| 真实多轨回读出现非 0 帧偏差 | 中 | 中 | 真实夹具；损失报告诚实化 |
| 模型绕过约束（少报块、偷换 ID） | 中 | 中 | 宿主编译与校验；只接受作用域内 ID |
| 文档宣称大于证据 | 中 | 中 | README/验收文档标注证据等级 |
| 未提交大 diff 丢失 | 中 | 高 | 开工前按切片提交（本轮不改） |
| 旧客户端保存丢失 v46 元数据 | 中 | 中 | 保存前提示另存；sidecar 可重建镜像 |

---

## 12. v47 及以后（不在 v46 承诺）

- 多机位：`MulticamInstance`（挂现有链接轨）+ 角度切换清单 + 多机位监看；之后才是 MasterRevision/Angle/Piece 版本模型；按 X0 结论推进 XML 六向。
- 文稿：原地波纹删除与重排；跨源 MD 导入对齐；导出 MD 附定位映射。
- 素材库：TanCool 只读快照桥接、跨角度去重、精选集合。
- 交接：OTIO 正式导入（OpenTimelineIO 校验）；Resolve 执行适配。
- 运行器：第二运行器、Cage 等隔离运行器适配（先做往返探测）；原生 resume。
- 风格：用户确认的规则示例、可查看可删除、版本化回归。

---

## 13. 复用清单

| 来源 | 已有实现 | 迁移决定 |
|---|---|---|
| Tan Cut：探咔 现有代码 | `MagicAgent`、`MCPDraft`、`MagicShow`、`ContentSession`、`ContentDocument`、`LibraryBook`、`MulticamSyncPlanner`、`BreathCutPlanner`、`FeishuHighlightMatcher`、`ZsirNLEExporters`、`ZsirNLEReadbackVerifier`、`TimelineImporter`、ProseMirror | 增量改造；不新增运行时依赖；复用现有播放内核与保存 |
| zsir-cut `packages/app-host/src` | `agent-management.ts`、`agents.ts`、`agent-context.ts`、`agent-events.ts`、`permissions.ts` 及测试 | 移植能力探测、非交互调用、结构化上下文、按轮事件与权限测试；按当前项目和 slot，不取 `timelines[0]` |
| zsir-cut `packages/core/src` | `project/store.ts` 的 `findIdempotentWrite` 与日志；`session.ts` 审阅摘要；`batch.ts`；`rational.ts`；`project/time-map.ts`；`projection.ts` | 用作 W2 幂等、W4 时间映射与字幕投影的 Swift 行为参考与跨实现测试向量 |
| zsir-cut `packages/exporters/src` | `index.ts`、`otio.ts`、`xmeml.ts`、损失报告制度 | 借普通片段导出、预检与确定性样例；不宣称三家多机位往返 |
| davinci-edit-master | 原话检索、决策表、接缝试听、源映射、分批回读 | 提炼为 Skill 规则与反例；首版只做 Tan Cut 原生执行 |
| TanCool（后续） | 时间备注、标签观察版本、片段引用、受限本机 CLI | v46 只借证据区间与版本字段设计；不做桥接 |
| OpenTimelineIO（可选） | OTIO 校验 | 引入时记录 Apache-2.0 许可证 |
| 上游 Editroom | 底座与 MIT | 保留许可证与 FFmpeg LGPL 说明 |

---

## 14. 开放决策

1. 首发 CLI（建议 Codex CLI）与 Claude Code 的验收顺序。
2. 内置采访助手草稿面板的交互细节（预听、追改、应用 / 拒绝按钮位置与文案）。
3. 豆包真实账号、上传桥接域名与数据保留政策的确认。
4. `Selection schema` 中 `class` 字段是否保留为可选 UI 标注（本文默认保留可选）。
5. 交接是否在 v46 引入 OpenTimelineIO 校验，或仅标注"实验性"。

---

## 附录 A 术语

| 术语 | 含义 |
|---|---|
| 原话（token） | 转写词，带 `tokenID`、源时间；是文稿、检索、草稿的最小单位 |
| 出现位置（occurrence） | 某素材在时间线中的一次使用（`occ_<clipID>`）或素材源本身（`src_<assetID>`） |
| 草稿（CutDraft） | 有序的段（blocks），只存引用与语义选择 |
| 计划（TimelinePlan） | 编译器产物：帧边界、接缝、轨位、总帧、diff、digest |
| 回执（EditReceipt） | 一次写入的结果与验证记录，持久化 |
| 轮次（round） | 一次"应用草稿 / 落版"及其后续撤回/重做的单位 |
| 主声 | 成片中承担对话的音频来源；切角或换段时不得改变 |
| 必留义务 | 用户设置、跨草稿版本保留的语义要求（如数字、前提） |

## 附录 B 文件改动地图（建议）

- 新增：`Editroom/Agent/{AgentSession,RevisionLedger,Identity,CutDraft,AgentEvents,SkillBundle,AgentTools}.swift`；`Editroom/UI/CutDraftPanel.swift`；`Editroom/Resources/tancut-edit-master/`。
- 修改：`MCP/MCPServer.swift`、`MCP/MCPTools.swift`、`MCP/ContentTools.swift`、`Magic/MagicAgent.swift`、`Magic/MCPDraft.swift`、`Model/EditorModel.swift`、`Model/Project.swift`、`Model/Captions.swift`、`Model/ContentDocument.swift`、`Model/ContentSession.swift`、`UI/ContentWorkspace.swift`、`Handoff/{ZsirNLEExporters,ZsirNLEReadback,TimelineImporter}.swift`。
- 测试：`Editroom/App/SelfTest.swift`、`Editroom/App/ContentSelfTest.swift`、`scripts/*-selftest.swift`、`scripts/check-content.sh`；新增 `scripts/agent-selftest.sh`（离线确定性）与 `scripts/agent-e2e.md`（真实 CLI 记录模板）。

## 附录 C 测试向量

- `docs/agent-first/selection-v1.schema.json`：选择表 v1（原样引用；实现可忽略 `class` 语义但必须接受该形状）。
- `docs/agent-first/revision-cases.json`：R1–R8 追改反例与边界（原样引用）。
