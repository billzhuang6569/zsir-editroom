# 46B 调研与互审记录

2026-12-22 · [开发计划](v46b-plan.md) · [产品图解](v46b-explained.html) · [动效样机](v46b-motion.html) · [全局规范](v46b-visual-motion.md)

**这份记录回答为什么这样做。** 下文「现状」来自 46A 工作区、既有验收记录和本轮用户截图。「借鉴」来自公开源码、项目手册及平台文档。「目标」都要等实施后验证。本轮只读研究，没有跑识别、上传采访、打开真实工程、编译应用或向软件添加依赖。

## 1．从 46A 代码找到的问题

基线是 `zsir-editroom` 的 `codex/p1-feishu-highlight`，`f7315d0` 加当前工作区，含未提交文件。单独签出提交缺少 46A 功能。相邻 `zsir-cut` 仅作为经验来源。行号对应本次阅读。

| 风险 | 代码证据 | 对方案的影响 |
|---|---|---|
| 高 · 同句拆开后可能黏住下一条 | [回车回调](../Editroom/UI/CaptionWorkspace.swift#L222) 按时间猜下一行。[提交](../Editroom/Model/EditorModel.swift#L2890) 按字符比例猜词位，单词内拆分会替换原取词结果。[改字](../Editroom/Model/Captions.swift#L358) 按空格重配，中文常折成一个词。[重排](../Editroom/Model/Captions.swift#L555) 又合并短组 | 不只修键盘。锁住原条外界，按字素映射定位，返回新条 ID，原下一条做逐字段回归。现有机制足以解释风险，仍需用例录下完整事件顺序 |
| 高 · 切句和行宽混用 | [CaptionLayout](../Editroom/Model/Captions.swift#L439) 以中文 16、英文 42 和 6 秒估计份数，再在附近打分。[播放器](../Editroom/Engine/CaptionRenderer.swift#L188) 另按画幅 86% 测宽 | 用整段寻优取代等分，生成时做一次真实测宽。标点参与理解，最后决定显示。不要为每条强制凑满字数 |
| 高 · 文稿被字幕布局牵动 | [文稿](../Editroom/Model/ContentDocument.swift#L31) 用 1.4 秒、46/116 字及 owner 切段，时间线在 [这里](../Editroom/Model/ContentDocument.swift#L86) 从字幕块取词。[采访候选](../Editroom/Interview/InterviewEvidence.swift#L180) 又利用句末标点 | 文稿、检索和采访共享带标点的语句。去标点只在画面投影执行，不能损坏候选、逐词高亮和文稿选区 |
| 高 · 多轨数据只能装一套 | [Project](../Editroom/Model/Project.swift#L660) 只有一个可选轨，片段持有 take。[布局](../Editroom/Model/Captions.swift#L425) 统一给相邻条截尾。[时间线](../Editroom/UI/TimelineLayout.swift#L25) 只有一个 captionY，[命中](../Editroom/UI/TimelineCanvas.swift#L289) 也只测这一行 | 不能只复制一份样式。轨、文本、条、样式、锁、选中行、碰撞、撤销都要独立。相同源词可同时被多轨引用 |
| 高 · 重识别与参考稿 | [混音识别](../Editroom/Model/EditorModel.swift#L2615) 先试极速，异常且有桥接时再走标准。另一分支是本机语音。[结果安装](../Editroom/Model/EditorModel.swift#L2764) 已有快照和上版恢复，[applyMix](../Editroom/Model/Captions.swift#L259) 会重置命中片段的部分手改关系 | 延用先暂存再校验。增加校对三方合并、范围核对、分片恢复与敏感文本隔离。不能把所有错误都转成再次上传 |
| 高 · 显示与交接分叉 | [组合](../Editroom/Engine/CompositionBuilder.swift#L473) 从单轨建图层，[合成器](../Editroom/Engine/TimelineCompositor.swift#L449) 已能混多层。[透明片](../Editroom/Subtitle/ZsirSubtitleOverlayRenderer.swift#L165) 仍读同一 manifest.style，[导出工具](../Editroom/MCP/MCPTools.swift#L762) 仍取单轨 | 统一几何、字体和层顺序，v1 仅单轨兼容，多轨需新清单。不能把工具内的导出能力误写成已有 UI |
| 高 · 完成回执与锁可能漏报 | [事务](../Editroom/Model/EditorModel.swift#L4580) 按 clip 集合差异计数，[锁](../Editroom/Interview/CutLedger.swift#L121) 检查旧字幕字段，[短版](../Editroom/Interview/CutCompiler.swift#L192) 及 [文稿插入](../Editroom/Model/ContentDocument.swift#L233) 拷贝现有关系 | 样式改了但 clip 数没变仍要回报字幕变化。所有编辑先统一变更集，再走宿主现有写入与历史 |
| 高 · 素材操作漏到主时间线 | [菜单](../Editroom/App/EditroomApp.swift#L314) 和 [键盘](../Editroom/UI/ContentView.swift#L467) 直接调用时间线命令。[网格档位](../Editroom/UI/LibraryView.swift#L62) 调整卡片宽度，[素材缩略图](../Editroom/UI/LibraryView.swift#L497) 只将鼠标映到整段时长，[源预览](../Editroom/Model/SourcePreview.swift#L8) 是临时画面。[双击](../Editroom/UI/LibraryView.swift#L579) 后的[落片](../Editroom/Model/EditorModel.swift#L2291) 按素材全长。现有 [MCP 添加片段](../Editroom/MCP/MCPTools.swift#L1081) 已有源起点和时长参数，但自行换算 | 按键和菜单共用焦点路由。单独保存素材视口和入出点。拖放预览、双击、加号、落片共用同一个源范围 |
| 中 · 事件很难找 | [EventBar 控件](../Editroom/UI/LibraryControls.swift#L162) 在[素材区顶部](../Editroom/UI/LibraryView.swift#L236) 作为下拉。[事件成员](../Editroom/Model/LibraryBook.swift#L12) 已在项目内，[归类](../Editroom/Model/EditorModel.swift#L4326) 是单归属。[文件夹](../Editroom/Model/MediaFolders.swift#L4) 镜像磁盘 | 事件树换入口，数据照旧。树叶不能假装能展开。新建空事件不应暗中移走当前选择 |
| 中 · 切页跳宽和跟随失效 | [右栏](../Editroom/UI/ContentView.swift#L9) 有四份宽度，内容还可展开至 620。[字幕列表](../Editroom/UI/CaptionWorkspace.swift#L118) 手滚会关 follow，只有播放中且行变化才居中 | 所有面板共享一份宽度。区分偏好、临时浏览和编辑保护，主动定位事件独立于播放帧 |
| 中 · 面板与路由绑定 | [双模式](../Editroom/UI/AgentChatPopover.swift#L71) 和 [切换取消](../Editroom/UI/AgentChatPopover.swift#L116) 会混合导航和任务生命周期。[Skill 加载](../Editroom/Interview/InterviewRun.swift#L16) 固定三份文件和摘要，[消息](../Editroom/Interview/InterviewSession.swift#L88) 限制 16,000 字节 | 统一会话与任务，扩展内置 Skill 清单，宿主保留授权和工具隔离。长稿走附件引用，不把全文塞进聊天框 |
| 中 · 中英混排跨层存在 | [字幕](../Editroom/UI/CaptionWorkspace.swift#L30) 用中文，[设置](../Editroom/UI/SettingsView.swift#L185) 和 [命令](../Editroom/App/Shortcuts.swift#L164) 有英文，[技能](../Editroom/Resources/zsir-edit-master/SKILL.md) 要求中文。[Dev 打包](../scripts/build-mac-dev.sh#L50) 单独拷贝资源 | 主菜单、错误、提示、默认名、文稿 Web 视图和助手都按界面语言取文案。开发包和 Xcode 都要验资源 |

### 46A 原生截图复核

对照 46A 实测目录的「采访入口」「试听草稿」「应用回执」和本轮两张参考图。以下是评审判断，未运行新界面。

- **优先修操作**。已有 384 × 446 pt 截图中，顶部模式和范围占两行以上，底部输入区约 94 pt。空态第二张建议在首屏只露出上半部，草稿首屏看不到具体改句。把范围收成一行，空态建议缩成短动作，草稿第一处变化优先，输入区按内容生长。
- **再修阅读**。字幕行现用 82 pt 帧码列、41 pt 时长列、常驻待复核数与表头。窄窗中英文混说时挤占正文。借鉴用户提供的剪映图的时间顺序、轻分隔和就地编辑。保留本应用强调色和亮暗主题，避免参考图中过暗的正文。
- **再修反馈**。拖动字幕时已有位置值变化，缺少可见命中范围和中心线。[现有拖动](../Editroom/UI/PreviewView.swift#L212) 以选中和全轨位置为依据。预览应先命中真实字幕块，再显示当前操作对象、吸附与取消反馈。
- **值得留住**。保留右上角三个图文方按钮、原生预览器、现有样式缩略图、时间线标签和项目共享媒体池。参考图中的动画、数字人、智能精选只作视觉背景，不据此新增功能。


## 2．先看别人怎么做，再选适合 Mac 的做法

下列短码为本轮读取文件的 Git blob SHA 前九位，方便判断链接指向的源码是否已变化。链接定位的是上游分支文件。这里只借鉴设计和测试策略，不拷贝第三方源码，不随应用分发外部模型。库和模型权重分别核许可证、体积、最低系统与离线构建成本后，才能进入依赖清单。

| 研究对象 | 看见的机制 | 本轮选择 |
|---|---|---|
| Subtitle Edit · [断点评分](https://github.com/SubtitleEdit/subtitleedit/blob/main/src/libse/Common/Utilities.cs#L486-L504) `97f4ac9fe`、[像素与禁断设置](https://github.com/SubtitleEdit/subtitleedit/blob/main/docs/features/settings.md) | 对话、句末、逗号有不同权重，禁断位置代价高。可按像素考虑行宽 | 真实字体先测可放宽度，词界、语义和气口联合打分。字体宽度和语速分开验 |
| stable-ts · [重组](https://github.com/jianfch/stable-ts/blob/main/stable_whisper/result.py#L2893) `794e04cf6` | 以词为基础按标点、间隔、长度、时长重组并保护边界 | 提取停顿、句读与锁作候选。禁止用字数平分时间当识别证据 |
| FunASR · [标点恢复](https://github.com/modelscope/FunASR/blob/main/funasr/models/ct_transformer/model.py#L291) `b82cafdae` | 标点预测可以作为独立处理，返回结构化标点 | 保留词证据，标点落在词间隙。优先利用识别器现有信息。首版不带 Python、Torch 和额外权重 |
| VideoLingo · [语义切分](https://github.com/Huanshere/VideoLingo/blob/main/core/_3_2_split_meaning.py#L18-L43) `1f7cc70b8` | 先处理自然语言，再把模型建议的位置映回原句 | 只给模型可选边界编号。对重复句不用模糊字符串定位。格式错误回退到同窗本地结果 |
| [stable-ts 对齐](https://github.com/jianfch/stable-ts/blob/main/stable_whisper/alignment.py#L27-L86) `9634569a8` 和 [WhisperX 失败路径](https://github.com/m-bain/whisperX/blob/main/whisperx/alignment.py#L266-L331) `378a24f8c` | 提供已有文本对齐和失败回退思路。插值与声学定位的证据强度不同 | 首版沿已有词时钟做文本对齐。参考稿不直接上时间线，未对齐的词不能当精准剪点。专有名词提示可参考 [Whisper 提示词](https://github.com/openai/whisper/blob/main/whisper/transcribe.py) |
| VideoLingo · [译文上下文](https://github.com/Huanshere/VideoLingo/blob/main/core/_4_2_translate.py#L36-L52) `33b716a7e`、[源译对齐](https://github.com/Huanshere/VideoLingo/blob/main/core/_5_split_sub.py#L27-L63) `92ee19fdc` | 批次可读相邻句，合并前核对译段完整性 | 按源语义单元分批、验证 ID 与数字。允许两种语言断行不同，不强制字对字 |
| Kdenlive · [分层剪开](https://github.com/KDE/kdenlive/blob/master/src/bin/model/subtitlemodel.cpp#L705-L766) `d377905bf`、[样式管理](https://docs.kdenlive.org/en/effects_and_filters/subtitles.html) | 剪开时传入层号，样式和内容有独立身份 | 每轨单独样式和可见性，支持同屏。轨道与内部样式层分开理解，不照搬外部项目的层级 |
| Aegisub · [光标拆条](https://github.com/TypesettingTools/Aegisub/blob/master/src/command/edit.cpp#L1091-L1110) `cd1731e1e`、[画布操控](https://github.com/TypesettingTools/Aegisub/blob/master/src/visual_tool_drag.cpp#L40) `c81c98e68` | 光标位置切成两个事件，新事件插在原事件后，时间策略单独处理。画面提供可拖控件 | 保留编辑器的中文输入法处理，新条按 ID 聚焦。框来自实际绘制结果，拖动只提交一次 |
| Subtitle Edit · [居中或保持可见](https://github.com/SubtitleEdit/subtitleedit/blob/main/src/ui/Features/Main/MainViewModel.cs#L27214-L27224) `22798cb1e` | 将完整可见与选中行居中拆开 | 两种跟随行为可选，另加主动浏览、搜索和输入保护 |
| Kdenlive · [素材时间尺](https://github.com/KDE/kdenlive/blob/master/src/monitor/view/MonitorRuler.qml#L27-L45) `6f2f4b035`、[设置选区](https://github.com/KDE/kdenlive/blob/master/src/monitor/monitor.cpp#L948-L1014) `29b753fe5`、[片段监视器](https://docs.kdenlive.org/en/user_interface/monitors/clip_monitor.html) | 区别原始片段和成片，视口有时长比例、偏移和刻度 | 只拉伸素材时间轴，复用现有素材预览与波形。源入出点不写入主时间线范围 |
| Kdenlive · [素材树](https://github.com/KDE/kdenlive/blob/master/src/bin/bin.cpp#L1310) `4e6a55f86`、[虚拟文件夹](https://docs.kdenlive.org/en/project_and_asset_management/project_bin/project_bin_use.html) | 素材分组可独立于物理路径 | FCP 式左树选事件，右边看素材。事件保留单归属，物理文件夹继续做路径导航 |
| SwiftGen · [本地化资源](https://github.com/SwiftGen/SwiftGen#strings) 和 [Swift Snapshot Testing](https://github.com/pointfreeco/swift-snapshot-testing/blob/main/README.md#L1) `c26595221` | 强类型资源和界面快照适合发现键名遗漏、布局回退 | 先接系统语言资源与现有 Mac 自检，测试工具按需单独引入，不进入产品二进制 |

### 平台与产品依据

- **直出风格**。按用户选择，中文画面尽量去掉句读。[Netflix 简体中文规范](https://partnerhelp.netflixstudios.com/hc/en-us/articles/215986007-Chinese-Simplified-Timed-Text-Style-Guide) 用作两行、阅读速度和孤行对照。项目自定的口播样式与该交付规范不同。中文行首行尾禁则、标点组合参照 [W3C 中文排版需求](https://www.w3.org/TR/clreq/) 和 [Unicode 换行算法](https://www.unicode.org/reports/tr14/)。
- **识别能力**。[豆包极速版](https://docs.volcengine.com/docs/doubao-voice/recording-file-recognition-lite-http?lang=zh) 说明语料配置与自动语种参数的互斥关系。[标准版](https://docs.volcengine.com/docs/doubao-voice/large-model-recording-file-recognition-standard-version-api?lang=zh) 与 [热词和上下文](https://docs.volcengine.com/docs/doubao-voice/hotwords-and-context?lang=zh) 分开核对。识别中英文夹说与自动判断语种是两项能力。热词是偏好，命中率需要用账号、实际端点和真片测。
- **本机能力**。46A [实际读取路径](../Editroom/Engine/Transcripts.swift#L371) 使用 macOS 26 条件分支的 SpeechTranscriber。只探测适用的 [AnalysisContext](https://developer.apple.com/documentation/speech/analysiscontext/contextualstrings)，不能把另一套识别 API 的属性直接套过来。保留已有转写、明确选择的豆包和手工编辑路径。翻译优先使用已配置的 Codex。可另测 [系统翻译会话](https://developer.apple.com/documentation/translation/translationsession) 的系统版本、语言资源与长句质量，首版不依赖它。
- **事件与素材**。参照 Apple 的 [资源库介绍](https://support.apple.com/zh-cn/guide/final-cut-pro/ver26ccfda0/mac)、[界面布局](https://support.apple.com/zh-cn/guide/final-cut-pro/ver92bd100a/mac)、[连续画面时长](https://support.apple.com/zh-cn/guide/final-cut-pro/ver7ff5e14b9/mac) 和 [素材范围](https://support.apple.com/zh-cn/guide/final-cut-pro/veradbf2dce/mac)。沿用本产品的项目、事件和时间线归属。⌘± 的焦点约定由本产品制定，依据 [SwiftUI 焦点命令](https://developer.apple.com/documentation/SwiftUI/Building-and-customizing-the-menu-bar-with-SwiftUI)，不声称与 FCP 每个按键一致。

### 邻仓已经解决过的事

| 相邻 zsir-cut 的文件 | 沿用 | 需要调整 |
|---|---|---|
| `docs/adr/0020-semantic-subtitle-pass.md`、`packages/app-host/src/subtitle-pass.ts` | 生成阶段自动整理、宿主校验来源、语义失败时本地可用 | 只收边界与标点，默认不删水词，避免把原话改成摘要 |
| `packages/core/src/project/subtitle-rules.ts`、`packages/app-host/src/subtitle-proofread.ts` | 数字与术语保护、断点反例、逐词编辑和校对差异 | 复用测试意图。现有 Swift 渲染测宽替代固定字符近似，长稿不用整篇距离矩阵 |
| `docs/spec/timeline-schema.md` 第五节、`docs/adr/0022-subtitle-experience-capcut.md` | 区分听到的内容、校对文字、字幕条和输出。保存预设为可复用样式 | 旧版重新整理按钮和部分操作不进入新面板。Swift 工程直接复用现有组件，避免再引入一个编辑内核 |


## 3．Mac 组件与视觉决策

评审用 `design-review` 看信息优先级，`interaction-design` 看键鼠、撤回与减少动态效果，`build-macos-apps:swiftui-patterns` 和 `appkit-interop` 看右栏、命令和第一响应者。应用最低 macOS 14，有 Command Line Tools 直接编译路径。[46A 环境记录](v46a-acceptance.md) 与 [构建脚本](../scripts/build-mac-dev.sh) 共同约束选型。

| 候选 | 核对结果 | 决定 |
|---|---|---|
| [CodeEdit 快捷键](https://github.com/CodeEditApp/CodeEdit/blob/main/CodeEdit/Features/NavigatorArea/ProjectNavigator/OutlineView/ProjectNavigatorNSOutlineView.swift#L10-L28) `58e77ebfc`、[树与拖放](https://github.com/CodeEditApp/CodeEdit/blob/main/CodeEdit/Features/NavigatorArea/ProjectNavigator/OutlineView/ProjectNavigatorViewController%2BNSOutlineViewDataSource.swift#L57-L95) `2cc45c4b1` | 先检查窗口及第一响应者，区分是否有子节点、能否接收、实际落下 | 以系统 NSOutlineView 接入 SwiftUI，复用事件数据和系统键盘行为。只传素材 ID，禁止执行文件管理器的移动操作 |
| [SwiftUIChat](https://github.com/Techopolis/SwiftUIChat/blob/main/README.md) `be8f6a5ae`、[系统要求](https://github.com/Techopolis/SwiftUIChat/blob/main/Package.swift#L6) `db91c62e7` | 将消息阅读、辅助功能、附件分开。当前包以 macOS 15 起步 | 采纳阅读顺序和播报思路，保留 macOS 14 |
| [QSChatView](https://github.com/FiveSheepCo/QSChatView/blob/main/README.md) `4e375bfff`、[包清单](https://github.com/FiveSheepCo/QSChatView/blob/main/Package.swift) `40eb8446c`、[许可](https://github.com/FiveSheepCo/QSChatView/blob/main/LICENSE) `89b92c12d` | MIT，支持 macOS 12，当前清单无外部包依赖，支持明暗界面 | 作为消息列表的备选，用「长采访、键盘、草稿局部试听、回执更新」四个用例比较。现有会话已持有状态，优先复用原生列表和编辑器，避免维护两套聊天控制器 |
| [ChatView](https://github.com/oqwif/ChatView/blob/main/Package.swift) `b6075c1a4`、[Textual](https://github.com/gonzalezreal/textual/blob/main/Package.swift) `85ff53676` | 前者额外依赖 OpenAI 客户端，后者的当前包最低 macOS 15 | 保留本机 CLI 和现有文稿编辑器。普通回答用系统富文本能力，交互结果用原生控件 |
| [现有主题与控件](../Editroom/UI/Theme.swift#L271)、[分隔与拖柄](../Editroom/UI/Theme.swift#L441) | 已有图标按钮、颜色、状态与分隔 | 采用 SwiftUI / AppKit 系统组件库，加现有 Theme、SF Symbols、原生文本输入、列表与菜单。扩展少数共用行，防止第三套样式。开发包和 Xcode 两条构建都验 |

**依赖结论**。首选方案无新增运行时依赖。优先复用已经在库内的转写、字幕绘制、媒体缓存、文稿编辑与剪辑宿主。外部实现只作设计对照。查到的许可示例有 [Subtitle Edit 当前文件](https://github.com/SubtitleEdit/subtitleedit/blob/main/LICENSE) `b46bc579f`、[stable-ts](https://github.com/jianfch/stable-ts/blob/main/LICENSE) `b28e076aa`、[FunASR 代码](https://github.com/modelscope/FunASR/blob/main/LICENSE) `26b5e09e9`、[VideoLingo](https://github.com/Huanshere/VideoLingo/blob/main/LICENSE) `261eeb9e9`、[SnapshotTesting](https://github.com/pointfreeco/swift-snapshot-testing/blob/main/LICENSE) `cb545c0dd`。单一分支的许可文件不能代替固定版本、传递依赖与模型授权审查。Kdenlive 和 Aegisub 不引入二进制或代码。若系统控件无法满足实际验收，先用最小样例说明缺口，再决定是否加入候选包。

## 4．Orca × Fable 5.2 方案互审（第一、二轮）

2026-12-22，通过 `orca-cli` 在当前 zsir-editroom 工作区调用，模型记录为 `claude-fable-5-2`。同一次会话 `015b7d0e-59ff-4480-89c2-2413cb127132` 进行了两个已完成的回合。第一轮独立给方案，第二轮读本方九点提纲并复核新增素材要求、数据与安全边界。以下是压缩后的结论与取舍。复审针对方案提纲，未对成品做验收。

| 复审提出的风险 | 计划落点与取舍 |
|---|---|
| ① 按字数硬拆、短尾回并、文稿和画面相互污染 | 采纳按词、停顿和语义分层。保留标点做语义分析，画面最后隐藏句读。中间回车即使落在词内也允许创建新显示条，缺精准词界时禁止伪造剪点 |
| ① 一轨一份样式，多个工具遗漏轨归属 | 采纳独立样式和锁。推翻「一段音频只挂一个轨 ID」的限制，同一时间段能同时供原文、译文及其他轨引用 |
| ① 无模型也能断句，参考文本只作辅助 | 采纳。根据 CPO 答复，把独立中英互译列入本期必验。长参考稿只在本机对齐，整稿不得暗中发送 |
| ② 旧 ID 由片段和时间派生，文本重复、词内切分和重识别可能失联 | 采纳稳定身份和来源摘要。未将每次分条都必然撞 ID 当成已复现事实。手改译文保留，失去来源的译条不得悄悄送出 |
| ② 逐批写翻译会留下半轨，旧确认可能应用过期稿 | 采纳完整暂存、原子提交、同批重试。草稿、词版本、轨变化和试听回执一起核对，改色等零片段变更也要有真实回执 |
| ② 全局快捷键和源预览不能代表素材范围 | 采纳按窗口焦点路由，源 I/O 单独保存。实际落片与拖动预览统一，变帧率走实际播放时间戳。悬停只预览 |
| ② 事件属于共享池，需要跨时间线重验 | 采纳池修订、差异撤销和拖拽重验。事件分类与字幕锁分开，纯分类不重算转写，不应被字幕锁挡住。只有依赖受影响时才使草稿失效 |
| ② 自动滚动可能解除跟随，切页与任务耦合 | 把「程序滚动被误认」列为待测反例。明确暂停、恢复、输入保护和程序滚动来源。单一入口覆盖旧双模式约定 |
| ② 更新 Skill 如只改规则文件，资源校验会失败 | 同版本更新清单、摘要、加载顺序、注入内容、构建拷贝、工具范围和包内自检。必须从归档解压后再跑真实 CLI |

### 可追溯记录

- 第一轮启动操作 `1797899003890-3c9a58a726e24ac88987741c096786b5`。提取的答复文本 SHA-256 为 `4af99c31f9b77de3b43dc97daf0853a6c8cf13033ce58746a11cbbca42e0fe44`。
- 第二轮请求 `4052eba6-976d-423b-b01e-1bfec39bbcb1`。提取的答复文本 SHA-256 为 `fbf1c3d1bbbc12c47d66486b48eddc23d1e9c7154a82bcb0801466f706ea9e68`。两轮都读到最终答复后才登记为完成。
- 互审只决定设计。字幕质量、焦点分发、导出一致性和执行器可用性，分别按 [开发计划](v46b-plan.md) 的可操作剧本验收。此前版本的数字只作对照。

## 5．第三轮 · 视觉与动效专项复审

**原计划的遗漏**　右栏一节已有尺寸和跟随描述，缺的是从打开项目到导出都适用的视觉层级、直接操作的时序、冲突处理，以及贯穿 00–08 的交付条件。全局设计在 [主计划开篇](v46b-plan.md) 说明，逐屏细节在 [独立规范](v46b-visual-motion.md)。专项结合 `design-taste-frontend` 的对齐、密度与状态检查，以及 `emil-design-eng` 的频率、中断和直接操控原则。原生应用沿用原来的 Mac 窗口和时间线结构。

通过 Orca 延续上面的 Fable 5.2 会话。追加请求 `d825f058-5863-439b-9a23-cc73cd0d29b3`，返回独立回合 `done / own / success`，模型记录 `claude-fable-5-2`。提取的答复 SHA-256 为 `dde83cbe88b699ab48a0f1d5047bab628ab5310b83384fc6d9decb5a308e15d3`。复审对象为原计划和增补提纲，未让评审者把浏览器样机当作真机证据。

| 复审意见 | 修订 |
|---|---|
| 00 同时重画所有界面会拖住功能修复 | 00a 固定现状，00b 定规则和关键样机。高频界面优先，首页、设置、导出、异常分别随切片实施。08 再合验 |
| 两处写的动效时长不同，也容易混淆焦点和悬停 | 时长只维护在 M0–M4。键盘即时，非必要视觉反馈可以关掉。保留原有强调色，只突出当前操作和播放位置 |
| 播放、选中、锁定、焦点是可以共存的 | 做状态组合和打断用例，预留操作槽。把锁定和禁用分开处理 |
| 多框架隐式动画会影响文字、滚动和拖动 | 分别约束 SwiftUI、AppKit 和文稿 WebKit 的更新边界。以同一动作 ID 取消未结束的反馈，禁止用结束回调触发编辑 |
| 静态图无法判断操作是否跟手 | 样机只展示状态与时序意图。Mac 需要真实按键、输入法、焦点、VoiceOver、播放、刷新率、功耗及重试实录 |

### 追加调研

| 项目 | 看到的做法与可借鉴点 |
|---|---|
| [IINA 辅助功能设置](https://github.com/iina/iina/blob/develop/iina/AccessibilityPreferences.swift#L20-L42) `9b4b5bcd2`、[树的展开与收起](https://github.com/iina/iina/blob/develop/iina/OutlineView.swift#L18-L39) `8c25238b0` | 分开检查系统偏好和控件的实际动画路径。素材树还需验证原生展开和选择，不能只关 SwiftUI 的动画 |
| [CodeEdit 标签拖动](https://github.com/CodeEditApp/CodeEdit/blob/main/CodeEdit/Features/Editor/TabBar/Tabs/Views/EditorTabs.swift#L27-L48) `c2287c144` | 记录当前对象、起点、最后位置及方向。标题栏只让邻居让位，拖动对象由指针直接控制 |
| [Motion 的减少动态效果监听](https://github.com/motiondivision/motion/blob/main/packages/motion-dom/src/render/utils/reduced-motion/index.ts#L5-L18) `6ee2128cd` | 运行中跟随偏好更改。文稿与样机都要能中途转为静态。无需把另一套动画框架打入 App |
| [Apple 动效指南](https://developer.apple.com/design/human-interface-guidelines/motion)、[Designing Fluid Interfaces](https://developer.apple.com/videos/play/wwdc2018/803/)、[动画停顿与渲染循环](https://developer.apple.com/videos/play/tech-talks/10855/) | 直接操作、中断与渲染停顿分开考虑。本文的具体时长和建议验收值属于产品提案 |
| [SwiftUI 动态效果偏好](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilityreducemotion)、[AppKit 对应设置](https://developer.apple.com/documentation/appkit/nsworkspace/accessibilitydisplayshouldreducemotion) | 原生两个层次与文稿视图各自核对同一偏好 |
| [文字对比度](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html)、[非文字对比度](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html)、[交互动效](https://www.w3.org/WAI/WCAG22/Understanding/animation-from-interactions.html)、[焦点可见](https://www.w3.org/WAI/WCAG22/Understanding/focus-not-obscured-minimum.html) | 作为可核对的设计参照。仅比较色值不能证明整套原生软件满足无障碍要求 |

以上项目仅作交互与测试参考。离线样机的静帧取自仓库已有的 [产品截图](screenshot.webp)，图标使用 Lucide 的线性符号，许可随样机内嵌。Mac 产品继续使用 Theme、LineIcon 和系统符号，未增加运行时依赖。
