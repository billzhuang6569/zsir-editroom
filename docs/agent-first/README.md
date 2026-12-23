# zsir-editroom 开发总计划 · 本机 Agent 优先

2026-12-21 · 产品与工程评审稿，基于 Mac Dev v45 工作区。仅规划，未改应用。覆盖之前版本排序，沿用「项目是一套素材池、事件负责分类、顶部标签为多条时间线」。版本号 v46 代表下一次交付目标，之后按验收推进。

## CPO 一页

**下一版只押一个可验证结果**：选一段有转写的长采访，让本机 CLI 找原话，剪出可试听短版，用第二句话只换其中一段，确认后新增时间线，能撤销，原版不变。第一轮不需要交出原始文件给模型。首选探测 Codex，Claude Code 作为用户可选的替代验证路径。外接 Agent 可读同一上下文。没有真实 CLI 参与的演示不算过关。

- **[zsir-edit-master](04-zsir-edit-master.md)**：先把采访剪辑做深。Agent 按原话选留、保护前提与数字、解释改口和停顿。软件算准音画边界，用户对比听剪点，追改只影响指定内容。
- **文稿剪辑**：每句原话背后挂着音画位置。划两段、换顺序，播放就能听见组合效果。改错字只影响文字，点击剪除才动音画。
- **素材库**：让 TanCool 的标签、时间备注和精选片段思路服务于找镜头。搜到「一句话发生在哪几秒」，直接听、看、选。先用本项目，跨库连接另做只读验证。
- **多机位**：共享一张对轨表，每张成片保留自己的切镜记录。双击进母版对齐，每条 V 轨一角。Agent 能按限定区间切换并保持独立主声。
- **三家交接**：六个 XML 方向逐一用真机验收。原生多机位是目标；无法保留时，辅助还原、分轨或仅当前成片单列，不能自动降级。

## 开发顺序与取舍

| 里程碑 | 直接交付 | 依赖与停止条件 |
|---|---|---|
| v46 试用 A0–A3 | CLI 连接和 Skill 加载自检、原话决策表、语义气口与接缝试听、局部追改 | A0 先验证隔离配置下的指令通道并固定追改反例。只做 B 的引用与区间最小子集。无真实工具调用证据不能跳到演示 |
| v46 发布 A4–A5 | 新建短版、按项回读与质量报告、撤回和中断恢复 | 一套真实 CLI 通过全会话、故障验收和 Skill 的 S1–S6。未过只标试用 |
| 下一批 X0 + B | 三宿主原生样片探针先行；文字精选、精剪删除、字幕连续校对 | 先看 XML 保留了什么，再冻结母版模型。B 不依赖宿主 |
| D1 → D2 | 多机位素材、内层对轨、独立主声、手切、Agent 切角 | X0 证据进入模型评审。手工切镜验收后才让 AI 调用同一路径 |
| C1 → C2 | 本地证据索引和人选片段，随后 TanCool 桥接与跨角度检索 | 可在 A 稳定后与 D 分开开发，跨角去重依赖 D1 |
| X1 → X3 | FCP 双向先行，其余按探针结果逐家推进 | 每家两方向分别签收。失败方向保留缺口和真实损失样本 |
| 后续加固 | 第二运行器、外部 Agent 写入、通用版本恢复、飞书高亮、跨项目风格示例、Resolve 适配 | 共用已验收的上下文、提案、证据和回执，禁止平行剪辑逻辑 |

[04 专业剪辑 Skill 设计](04-zsir-edit-master.md) · [01 本机 Agent 工作包与验收](01-agent.md) · [02 MD 与 AI 素材库](02-text-library.md) · [03 嵌套多机位与 XML 矩阵](03-multicam-xml.md)

### v46 边界

当前开发只排 01、04 和 02 中 A 所需的引用投影。02 的完整索引与 TanCool、03 的多机位和 XML、Resolve 执行适配及风格学习留给后续。保留项目级撤回和 ⌘Z 的最小一致性检查，不在首版引入通用撤销树。开发可直接取用[选择表协议](selection-v1.schema.json)与[局部追改测试数据](revision-cases.json)。

## 复用清单与证据

源码路径相对于各仓库；以下为检查结果，不代表完整实机验收。zsir-editroom 本地 f7315d0 加未提交 v45 变更。TanCool 采用本地 origin/main d994c03 的 git 对象，区别于在用的 Windows 分支。zsir-cut 采用本地 c6dafd0。未向评审模型提供原始仓库或客户媒体。

| 来源 | 已有实现 | 迁移决定 |
|---|---|---|
| davinci-edit-master | 原话检索、v3 决策表、接缝试听、源映射、分批回读 | 提炼成一个共享 Skill，首版只做 Editroom 原生执行。借鉴算法和反例，保留 Resolve 专项边界 |
| zsir-editroom | MagicAgent、MCPDraft、ContentSession、LibraryBook、多机位波形规划、字幕校正和交接入口 | 增量改造，保持 Swift 原生界面、播放引擎和项目保存。复用现有开源 ProseMirror，首批不新增运行时依赖 |
| zsir-cut / packages/app-host/src | agent-management.ts、agents.ts、agent-context.ts、agent-events.ts、permissions.ts 及 test/agent-launch、agent-context、agents 等测试 | 移植能力探测、非交互调用、结构化上下文、按轮事件与权限测试。不要照搬取 timelines[0] 的做法，应按当前项目和 slot |
| zsir-cut / packages/core/src | project/store.ts 的 findIdempotentWrite 和日志，session.ts 的审阅摘要、batch.ts，rational.ts、project/time-map.ts、projection.ts 的字幕投影 | 用作 Swift 行为参考和跨实现测试向量。先借去重与时间投影，通用批次和复杂历史后置 |
| zsir-cut / packages/exporters/src | index.ts、otio.ts、xmeml.ts 和损失报告制度 | 借普通片段导出、预检和确定性样例。ADR-0013 将多机位排到二期，docs/rebuild/progress.md 仍将 R3/R5 列为未开始，不能宣称已有三家多机位往返 |
| TanCool / core/library.py、agent/harness.py、agent/local_mcp.py | 时间备注、标签观察版本、片段引用、受限本机 CLI 和大范围查询 | 复用产品协议、错误用例、分层查询思路。先查版本及证据再应用，避免把整个素材清单塞给模型 |

## 交付纪律

每个工作包先加失败用例，提供最小 fixture、实现、回读证据、界面前后截图和回退方法。纯逻辑离线测试与真实模型、NLE 分开记录。真实片和原始会话日志不进仓库。数据升级先在副本验证，旧工程只读打开不自动改写；新增字段显式版本化，旧客户端无法保留时提示另存。UI 与 Agent 走同一编辑路径，原始媒体只读。评审结论与取舍见[互审记录](REVIEW.md)。
