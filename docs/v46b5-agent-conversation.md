# 46B5 · Agent 连续剪辑与素材引用

Mac Dev 1.3.16-dev.46b5 · Build 59 · Apple 芯片 · macOS 14 或更新版本

[下载本机开发包](../build/mac-dev-v46b5-59/zsir-editroom-1.3.16-dev.46b5-59-arm64.zip) · [校验值](../build/mac-dev-v46b5-59/SHA256SUMS)

**直接看改动**　[悬停预览](../build/mac-dev-v46b5-59/实测/引用预览.jpg) · [事件素材](../build/mac-dev-v46b5-59/实测/事件素材.jpg) · [确认插入](../build/mac-dev-v46b5-59/实测/确认插入.jpg) · [片段卡片](../build/mac-dev-v46b5-59/实测/片段卡片.jpg) · [继续追问](../build/mac-dev-v46b5-59/实测/连续追问.jpg) · [英文窄版](../build/mac-dev-v46b5-59/实测/英文窄版.jpg)

前三张截自 35 秒的静音采访画面测试，后三张使用合成素材和虚构测试台词。图中「帮我省下好多时间」仅用于检验正例。

## 先试这三步

1. 打开一条有转写、长于一分钟的时间线，说「挑五句你觉得是金句的」。应该看到可试听、重排的五段，时间线保持原样。
2. 换一下顺序，再问「为什么选这几句？」。也可以直接说「把他们处理一下气口，从第 1 分钟开始插入，顺序你决定」。核对顺序后点「插入 01:00」。如果之前已经整组追加，按钮显示「移到 01:00」，原来的追加段随之移走。两种操作均可一次撤销。
3. 在输入框打 `@`。左侧挑时间线或事件，右侧悬停看素材。用方向键切换分类和条目，回车选中，Esc 收起。说「把 @素材 插到当前播放头」。即使发送后去看别处，确认按钮仍显示发送时的落点。

多条时间线分别保留对话。点击面板右上角的「… → 新对话」清空这一条的会话和列表。关闭侧栏不会清空。退出应用后不恢复聊天原文。普通对话复用同一进程。字幕翻译、断句复核等独立任务仍可另起专用进程。

## 这次修的两个误会

**为什么搜不到省时间**　旧版把未命中、回答不完整和找不到直接证据都说成没有原话。现在按语义读当前范围，查找时保留说话人与上下文线索。先核对直接评价，再区分间接变化、提问、转述和否定。没读完要说进度，不能凭一次关键词搜索宣布没有。读完仍无直接证据时，可以给出最多两条原话和时间位置作为线索，不会把它们直接选进片单。

在这次获授权的《访谈原版》转写中，能确认有降低使用门槛、自己获取资料等表述，未找到受访者直接称赞节省时间的原话。末尾提到了前后比较，现有转写没有对应的完整回答。这里的判断限于转写，未做听审。

**为什么说「他们」又去搜一次**　之前每条消息各启动一次 Codex，窗口的历史消息与模型实际能用的上下文不一致。现在一条活跃时间线保留一条模型会话。每次都重新读播放头、片单顺序、已加入位置和当前工程版本。明确的撤销、重做、整组追加、整段引用插入由剪辑室直接处理。模型可以挑原话、排顺序，不能凭一句文字回复替用户确认。

## `@` 与播放头

- 输入框旁显示时间线播放头。发送瞬间保存帧号、时间码、帧率和时间线身份，聊天气泡上方显示当次时间码。素材预览使用独立的源时间。
- 时间线按视频、音频分组，保留轨道和每一次使用的位置。素材池按全部、事件、未分类列出。同名文件和多次使用的同一素材靠 ID 及剪辑范围区分。引用变动后需重新指定。
- 停留在名称上轮看画面，横移缩略图定位到片内其他位置。音频显示波形。复用原有缩略图缓存，不启动播放器。减少动态效果开启时，画面只随手动定位变化。
- `@` 的范围可以跨时间线片段和事件素材。同一对声画的重复引用不重复检索。问「这段从哪里开始」指素材块起点。问选段理由时读用户刚排好的片单。点击引用范围旁的叉可恢复常规选材。
- 整段插入不依赖转写。复制时间线视频保留剪裁和关联音频，点名单独的音频只复制声音。引用素材池视频使用完整素材。只有明确引用并指定播放头时才出现整段插入确认，引用顺序即入线顺序。点击确认前校验时间线、文件和保护状态。
- 按语义挑句仍需要对应的转写。跨来源可筛选、重排、试听、拖入或整组加入。跨来源统一调整气口尚不支持。单来源气口按原声可用间隙处理，无法安全调整时保留原间隔。时间线上的多机位镜头只带入点名的镜头和对应发言，避免复制整个时间段的其他机位。

## 借鉴与取舍

| 调查对象 | 仓库中的做法 | 剪辑室采用的部分 |
| --- | --- | --- |
| [Open Design 的 Codex 会话](https://github.com/nexu-io/open-design/blob/7f5c0c0d96313388847a0a3aa66a87b7fb6b020d/apps/daemon/src/agent-protocol/codex-app-server/session.ts#L1-L17) | 该版本每轮新开子进程，按 thread ID 恢复。另有 [exec resume 路径](https://github.com/nexu-io/open-design/blob/7f5c0c0d96313388847a0a3aa66a87b7fb6b020d/apps/daemon/src/runtimes/defs/codex.ts#L340-L434)。 | 区分对话身份、进程和当前轮次。正常追问复用进程，省去逐轮拉起。 |
| [Open Design 的 Claude Code 适配](https://github.com/nexu-io/open-design/blob/7f5c0c0d96313388847a0a3aa66a87b7fb6b020d/apps/daemon/src/runtimes/defs/claude.ts#L109-L115) | 用 `--session-id` 建会话，后续 `--resume`。恢复前[核对会话、模型、工作目录和消息位置](https://github.com/nexu-io/open-design/blob/7f5c0c0d96313388847a0a3aa66a87b7fb6b020d/apps/daemon/src/agent-session-resume.ts#L214-L252)。 | 先明确属于哪个项目、哪条时间线，再重新核对编辑状态。不能继承上次的编辑授权。 |
| [T3 Code 的 Codex 适配](https://github.com/pingdotgg/t3code/blob/ece70dd84b03e47800c2b8fe3d9546849491fb86/apps/server/src/orchestration-v2/Adapters/CodexAdapter.ts#L9336-L9367) 与 [Claude 适配](https://github.com/pingdotgg/t3code/blob/ece70dd84b03e47800c2b8fe3d9546849491fb86/apps/server/src/orchestration-v2/Adapters/ClaudeAdapter.ts#L17356-L17379) | Codex 向已有客户端发起下一轮，Claude 可向已有查询流继续送消息。 | 正常一轮只发一次新消息。停止仅中断该轮，忽略旧回调。 |
| [Vibe Kanban 的 Claude 适配](https://github.com/BloopAI/vibe-kanban/blob/09576b3e6589abe3ee11d090fc1abd506bc39272/crates/executors/src/executors/claude.rs#L361-L381) | 会话恢复可指定消息边界。 | 历史文字只用于理解指代，当前剪辑状态以原生编辑器为准。 |

对照 [Codex App Server 官方协议](https://developers.openai.com/codex/app-server/) 和 [Claude 的持续输入说明](https://code.claude.com/docs/en/agent-sdk/streaming-vs-single-mode)。这版内置 Codex。Claude Code 单独用两轮虚构口令测试，一次进程、同一会话、零工具。没有向 Claude 发送采访，也没有将它接成第二个剪辑后端。

## 界面与实现

比较了 [assistant-ui](https://github.com/assistant-ui/assistant-ui) 的对话组织和 [Vercel AI Elements](https://github.com/vercel/ai-elements/blob/3f8282d135ca36a51120a3400c9ff5e12bc1dc51/packages/elements/src/message.tsx#L33-L65) 的消息组件。采用后者的 Message 和 MessageContent，沿用现有 React、AffectUI 进度动画和原生主题。改编源码见 [ai-message.tsx](../WebContent/ai-message.tsx)，[Apache 2.0 声明](../WebContent/AI-Elements-LICENSE.txt)随包附带。没有新增 npm 依赖。

中文正文和输入用系统常规字重 13.5 pt，窄版对话降至 13 pt。标题 14 pt，辅助标签 11–12 pt，时间码 10.5–11 pt 等宽。优先让用户看清自己的要求、回答、片段和操作落点。原生输入继续处理中文输入法、快捷键和拖放。网页只显示文字与进度，回传消息标识和布局尺寸。默认显示最近几轮，可展开更早消息。

- [CodexDialog](../Editroom/Interview/CodexDialog.swift) 管理本机命令行子进程与 stdio。校验隔离工具、临时会话、只读权限后才提供本轮内容。按进程、会话、轮次和调用编号过滤迟到或重复消息。30 秒连接空闲、120 秒会话空闲、单轮 420 秒超时。
- [InterviewSession](../Editroom/Interview/InterviewSession.swift) 管理时间线级会话、可用工具和写入确认。断开后下一轮用最近八轮有长度限制的文字及当前状态恢复，不自动重发一次写操作。新对话关闭旧进程。上次列表和手动排序由原生层持有。
- [AgentReference](../Editroom/Interview/AgentReference.swift) 绑定引用和播放头。[AgentMentions](../Editroom/UI/AgentMentions.swift) 复用剪辑室渲染缓存。[AgentReferenceInsert](../Editroom/Interview/AgentReferenceInsert.swift) 和 [AgentBoard](../Editroom/Interview/AgentBoard.swift) 使用已有 ContentEdit 和 commitAgentEdit，保留撤销、锁和媒体校验。
- [内置剪辑 Skill](../Editroom/Resources/zsir-edit-master/interview.md) 负责选段标准和追问约定。剪辑室给本机 Codex 提供选定范围的文字、时间和必要元数据。CLI 可能使用在线模型，原片及音频不随选段请求发送。

## 在解压包上复现你的对话

在临时工程上使用已授权的《访谈原版》转写和静音占位画面。逐字保留「5局」和「他们」这两个容易误解的写法。原片没有传给 Codex。

| 你的操作 | 看到的结果 | 如何核验 |
| --- | --- | --- |
| 查找所有和豆包工作直接夸赞他省时间的部分，剪出来 | 看完 38 段后给出没有直接证据的说明，时间线未变 | 返回 `finish_search`。离线测试另证实只翻一页不能下结论。 |
| 挑选出5局你觉得是金句的 | 呈现五段，等待用户选择 | 核对时间线版本和内容未变。 |
| 把最后一段拖到第一位，点全部加入，再调一次顺序 | 片段顺序与已加入位置分别记录 | 切到新时间线确认空白，再切回来确认原顺序和播放头。 |
| 把他们处理一下气口，然后插入在从第1分钟开始，顺序你觉得舒适就行，能自成逻辑就行 | 只处理前面的五段，确认按钮显示「移到 01:00」 | 三轮同一进程、同一会话。第三轮没再搜原话。确认后首帧在第 60 秒，重复确认无效。一次撤销、重做均通过。 |

结果见[真实转写日志](../build/mac-dev-v46b5-59/实测/核验/real-dialog.log)。这验证了连续性、选段身份、位置和撤销。五句的内容质量、顺序是否自然、气口听感还需要听审。

**跳过整组追加也能直接剪入。** 单独用相同业务源码和合成台词补测了「挑五句 → 处理气口，插入第一分钟 → 确认插入 → 撤销本轮」。前两轮共用真实 Codex 会话，后两句由剪辑室直接处理。确认前未写入，确认后只在第 60 秒插入一次，撤销后完整恢复。见[补测记录](../build/mac-dev-v46b5-59/实测/核验/fresh.log)及[诊断副本唯一新增的测试代码](../build/mac-dev-v46b5-59/实测/核验/fresh-probe.diff)。

另用[有正反例的合成转写](../build/mac-dev-v46b5-59/实测/核验/live-dialog.log)验证语义检索。在测试台词中，点名 V1 后能找出「以前得做半天，现在用豆包工作十分钟就做好了」这样的对比，排除在范围外、直接说「省时间」的一句。追问镜头起点时，回答 V1 的 00:00:14:00，选中台词本身从第 21 秒开始。还测试了同名素材各选一句、指定先后和追问理由。开发时发现「各选一句」被误解成共一句、入选片段带入了另一机位、把台词开头误作镜头起点，分别修正并补测。

## 验证

- [会话与素材引用](../build/mac-dev-v46b5-59/实测/核验/offline.log)覆盖停止、迟到消息、重复调用、旧版 CLI、同名素材、剪裁过期、跨来源以及坐标变化。测试时使用本机 Codex 0.179.0。旧 CLI 没有确认剪辑工具隔离时会提示更新，不向它发送当前指令和转写。
- [Claude Code 单独验证](../build/mac-dev-v46b5-59/实测/核验/claude-isolated.log)使用 2.1.354 和两条合成消息。只验证同进程的连续输入。
- [46A 剪辑回归](../build/mac-dev-v46b5-59/实测/核验/v46a.log)包含三轮真实 Codex 查找、剪辑、替换第二段、确认新建时间线、重开后撤销，以及 128 项内容面板检查。[独立单测](../build/mac-dev-v46b5-59/实测/核验/units.log)通过 11 组。
- [构建检查](../build/mac-dev-v46b5-59/实测/核验/package.log)核对 Apple 芯片架构、ZIP 校验和、解压内容、应用与 FFmpeg 签名、网页资源和授权文件。与 Build 58 相比，编译器警告仍为 33 条，按源文件和信息比对无新增。[网页资源](../build/mac-dev-v46b5-59/实测/核验/web-resources.log)连续两次生成一致，内容面板文件未变。

离线可用 `bash scripts/check-agent-dialog.sh` 和 `bash scripts/check-agent-picks.sh`。只有显式指定 `--codex` 的验证会调用登录的本机 Codex。默认用合成素材和预设转写。真实转写另行指定，路径与内容不入仓。

### 面板实测

- [46B 回归](../build/mac-dev-v46b5-59/实测/核验/v46b.log)在五套主题下分别检查中文和英文，每组切换 120 次，右栏分界线最大偏移为 0 点。三种画幅的字幕导出通过。[Codex 连续操作回归](../build/mac-dev-v46b5-59/实测/核验/journey.log)覆盖双语剪辑、只改第三段、英文转中文、参考稿和中途停止。
- [同一份解压包复测](../build/mac-dev-v46b5-59/实测/核验/picks.log)通过离线、中文深色 384 点、英文浅色 320 点及真实 Codex 四组。手动把第三段排到最前，再说「从这几个里只留下前两个，按现在的顺序给我」，返回原列表中的第三段和第一段。追问不重新搜索。另查了卡片与表格排序、单段拖入、整组插入、撤销，以及按回车选中引用不会直接发送。
- [真实画面预览](../build/mac-dev-v46b5-59/实测/核验/preview.log)用授权素材第 210 到 245 秒的画面，附加静音轨，仅本机运行。程序在隐藏窗口调用悬停预览，核对两处实际解码时间、编辑播放头、选区和工程版本。没有用实体鼠标操作。临时视频和原始整屏测试截图已清理，保留面板截图。[原片和工程校验](../build/mac-dev-v46b5-59/实测/核验/unchanged.log)一致。
- [首轮失败记录](../build/mac-dev-v46b5-59/实测/核验/picks-first.log)保留了一次模拟点击来源标签后未定位到第 3 秒的情况。同一包中英文复测均通过。另在加入按钮日志的诊断副本交替点击 3 个来源，[中文 24 次](../build/mac-dev-v46b5-59/实测/核验/source-press-zh.log)、[英文 24 次](../build/mac-dev-v46b5-59/实测/核验/source-press-en.log)全部触发回调并跳到对应时间，未改动发给你的应用。暂时无法判定首次漏点的原因。

所有画面来自隐藏的原生测试窗口，音频渲染器保持静音。开发包用于本机体验，未做分发公证。工程交换格式未改动，本轮没有做外部剪辑软件回读。
