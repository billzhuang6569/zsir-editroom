# 多机位素材与三家 XML 双向交换

**目标**：一个项目级的「多机位」素材，像一条视频一样剪，可双击进入对轨，人和 Agent 都能切角度。FCP、Resolve、Premiere 三家都列入原生可编辑双向目标。当前无一家据此获得通过。内部多机位不依赖任何一个宿主。

## D1 素材与母版

1. 素材池多选 →「创建多机位」→ 选参考机位、主录音和同步方式。优先可信时码、可选波形相关、最后手动标记共同点。展示每路偏移、置信度、缺口、首中尾漂移和相同机位跨文件拼接建议。低置信或缺音轨不自动确认。
2. 素材卡显示四宫格、角度数、时长和音频源。拖入任意项目内时间线只出现一个视频块与关联音频。双击素材或外层块进入同一母版编辑器，面包屑返回原时间线、播放头和缩放。入口由块进入时换算母版位置。双击后顶层标签仍代表时间线，避免把母版误当成另一条成片。
3. 内层每条 V 轨一个角度，可有多段原片及空隙；上下排序改变显示和快捷键，不改变角度身份。A 轨可有相机声、外录和多声道。共用原时间线、波形、对齐、锁定、静音、微移、同步点和试听控件。角度内禁止重叠，允许明确空隙。画面按帧对齐，音频可按采样点移动。负偏移统一平移到储存原点，同时记录参考时码。不同起点、掉帧、缺段必须可见。
4. 退出前显示受影响的时间线、引用数、切点和音频风险。默认发布新母版版本并更新所选引用，提供「更新全部引用」「仅此实例独立」「取消」。已审版本保留旧引用。删除被使用的角度、覆盖失效、移位造成主声断裂需修复或取消。对轨和切镜分开撤销。
5. 外层多机位监看器显示同步缩略预览和当前画面、主声标记。支持「整段换角度」「从播放头切换」「仅声音」「声画一起」，默认只切画面。播放时按数字键切镜，输入文字时禁用；先检查已有快捷键冲突。空角度灰显。切点可拖动、移除或合并。默认禁止无提示切黑、重复叠声和切断主录音。

### 数据模型与播放

当前 Model/Project.swift 的 MulticamGroup.Member 只有素材、毫秒偏移、置信度和状态；MCPTools.place_multicam_group 铺开为多组链接轨道。保留这个既有行为，新增显式「转为多机位素材」，旧工程打开不自动折叠。转换先展示识别的机位轨道、偏移和主音频，不确定时手工映射。现有可见性不代表历史切角记录。

| 实体 | 持久字段与规则 |
|---|---|
| LibraryBook 中的多机位素材 | assetID、masterID、版本列表、封面、事件；共用项目媒体池，类型与普通素材可区分。无虚构文件路径，不生成合成大文件 |
| MasterRevision | revisionID、父版本、帧率分数、起始时码、参考角、角度表、独立声轨、同步证据、总长。母版内只有源片引用，首期支持成片嵌套母版一层，禁止循环和母版套母版 |
| Angle / Piece | angleID 稳定独立于 V 序号；pieceID、assetID、sourceVersion、母版入出、源入出、声道与同步点。多文件同角度共用一个 ID。参考角与主录音可不同 |
| 外层实例 | instanceID、masterID、固定 revisionID、母版入出、父时间线位置、画面选择段、音频映射。外层同一母版两次出现互不影响，切角只改实例 |
| 选择段 | 母版时间的半开区间和 angleID。覆盖实例可见范围且无重叠。音频选择独立分段，以主录音连续为默认。分割后裁切两侧，复制生成新实例。外拉超出已选范围需验证延伸角覆盖 |

时间投影：等速时，母版时刻 = 实例母版入点 + 父时间线时刻 − 实例起点；源时刻 = piece 源入点 + 母版时刻 − piece 母版入点。按同一精确时基计算后才转帧号或采样点。例：30 fps，父起点 900，母入点 150，父帧 960 对应母帧 210。B 机从母帧 180 起，对应 B 源帧 600，则切到 B 显示源帧 630。声音仍沿主声映射。非等速先走 timeMap，无法精确表示的曲线禁止静默等速化。

实现一个只读解析器，把实例切点、片段边界和声道映射投影为片段流。接入现有 PlaybackEngine、预览、波形、导出、文稿取段和引用查询。持久化仍是一个块。多画面优先低分辨率代理，预热活动机位与下一切点，解码跟不上时降低宫格刷新率，主音频连续。切画面不重转写，改主声只让受影响区间的混音文稿失效并保护人工修正。

### D2 人与 Agent 的同一操作

[04 的共享 Skill](04-tancut-edit-master.md) 在 D2 才增加按词切角。按语义选择某个词与所需景别，由宿主把 occurrenceID、tokenID 映射到实例父帧，再取对应角度。相同原话多处出现必须先确定哪一次。v46 只保留已有画面组合；V 轨堆叠不能冒充原生多机位。切角时对照切点两侧的口型、动作和构图，不为每个改口强制切镜。声音不变要验证实际路由与同步。Resolve 专用能力需要独立探测，不能将 XML 可导入等同于可通过 MCP 指定角度。

拟议工具在现有 MCPTools 中注册，UI 与 Agent 共用模型。list_angles 返回 ID、名称、可用范围、低置信点和主声；preview_angles 按父帧返回各角同一时刻缩略图、源帧与缺失原因。plan_angle_switch 指定目标时间线、instanceID、母版版本、父区间、目标角、切换方式、音频策略；apply 复用 A4 提案确认。另设对轨草稿，不能借切镜改母版。

验收语句「第 12 到 18 秒换嘉宾近景，声音不动」。同一标签存在两个角度时显示候选。无画面证据时不得自称近景。预览区间前后各两秒，结束恢复原角。只允许改目标实例，主声映射、字幕、另一个实例和原版均不变。重试不新增切点。批量切镜需控制最短镜头、禁切区和人工锁；确认前列出每次换角的依据。

## X · 先做交换验证，再冻结内部格式

首轮只需在每个目标软件手工建最小样片、原生导出 XML、检查是否还含角度、回导同软件并尝试换到未选角。这个探针可在 v46 后立即做，早于完整多机位 UI。目标版本以本机应用元数据为起点，收据再记录实际版本、导出选项、XML 根和 DTD。既往普通片段交接不计多机位验收。

| 目标 | Editroom → 宿主 | 宿主 → Editroom | 最大未知 |
|---|---|---|---|
| Final Cut Pro 13.0.1 | 先实现 FCPXML。resources 下 media / multicam / mc-angle 表达母版，每个切点写引用同一母版的 mc-clip，mc-source 选画面和声音，保持 offset、start、duration 与 gap | 先还原资源和角度，再读故事线及独立声画选择，区分同源不同实例；处理 .fcpxmld 包内 XML | 单独外录、多声道、复杂嵌套、宿主重写 ID。DTD 通过仍需回读 |
| DaVinci Resolve 21.1.0 | 分测 FCPXML、FCP7 XML，两条路径各保留导入日志，检查 Media Pool 是否真是 Multicam Clip，能否打开内部对轨 | 从原生多机位导出两种 XML，分别检查角度资源和切换信息；验证是否只剩当前角 | 现有基础 OTIO 和 DRT 铺轨不能证明原生 XML 双向可逆。若两种均有损，再单独验证宿主可支持的重建方式 |
| Premiere Pro 25.4.1 | 走 FCP7 XML / xmeml，分别测 multiclip / angle 与嵌套序列，核查是否为能切的多机位源序列 | 用 Premiere 原生多机位序列导出 Final Cut Pro XML，读实际结构和转换日志，检查源序列、激活角、主声 | 嵌套序列并不自动等于原生多机位。不可直接把现代 FCPXML 当 Premiere 导入路径 |

### 适配器、损失与验收

- 从 Handoff/TimelineImporter.swift、Engine/FCPXMLExporter.swift、Handoff/ZsirNLEExporters.swift、ZsirNLEReadback.swift 和 ZsirHandoffContract.swift 扩展，增加中间角度图。导入先解析及预检，后创建新时间线；导出先试算风险。禁止 XML 外部实体加载，限制体积、层数、循环引用，媒体重链须核身份。复用已验证时基和 ID；陌生 XML 没有自家 ID 时以资源结构、指纹和时码候选匹配，歧义人工确认。
- **原生可切**为目标。其次为**辅助还原**（XML 加伴随清单或明确的宿主重建步骤）；其次为**保留分轨**；最后才是**仅当前成片**。三种后备都必须另获用户选择，不能计入原生通过。仅有扁平 XML 时无法凭空还原没有传输的角度，返回缺失列表。伴随清单要绑定原 XML 摘要和媒体身份，回编后不匹配则进入差异对照，不覆盖外部修改。
- 六个方向独立记账。每个宿主既测 Editroom → 宿主 → 编辑换角后回 Editroom，也测宿主新建 → Editroom → 换角后回宿主。纯 XML 验收拿掉自家清单。原生定义为能打开内层、查看全部角度、切换一个从未激活的角度、保持原声、保存重开后继续切换。导入成功、外观相同、普通嵌套都不够。
- 固定样本 X0 双机位加外录；X1 四角、一路中断续拍、负偏移、空隙、两次引用与不同切角；X2 30000/1001、非零时码、48 kHz 同步脉冲、长片首中尾；X3 同名素材、移盘、离线、不可映射效果与循环引用。每条原生路径逐切点视频误差 0 帧，音频按可表达精度逐采样比较，超出一采样或丢声道记损失，不能标为无损。保存原生样片、XML、版本、差异 JSON、截图和结论，不把大媒体纳入仓库。
- 若某宿主 XML 自身丢失角度，保留该方向「未达标」，单列辅助桥可行性、开发成本和需产品决策项。v46 不以六向验证为前置条件。

### 格式依据

[Apple Multicam Media](https://developer.apple.com/documentation/professional-video-applications/multicam-media) 说明母版、角度和声画选择；[Apple 角度编辑器](https://support.apple.com/en-afri/guide/final-cut-pro/ver23c76b1a/mac) 与 [切换角度](https://support.apple.com/en-nz/guide/final-cut-pro/ver23c76c9c/mac) 为交互参考。[Apple 旧 XML 元素](https://developer.apple.com/library/archive/documentation/AppleApplications/Reference/FinalCutPro_XML/Elements/Elements.html) 提供 multiclip 语义。[Adobe 导入说明](https://helpx.adobe.com/premiere/desktop/organize-media/import-files/migrate-from-final-cut-pro-x.html) 与 [导出说明](https://helpx.adobe.com/in/premiere/desktop/render-and-export/export-files/export-a-project-as-a-final-cut-pro-xml-file.html) 限定转换路径。[Blackmagic XML 说明](https://documents.blackmagicdesign.com/SupportNotes/DaVinci_Resolve_18.6_New_Features_Guide.pdf#page=5) 和 [多机位教材](https://documents.blackmagicdesign.com/UserManuals/DaVinci-Resolve-17-Editors-Guide.pdf#page=259) 仅提供测试线索，不构成目标版本的六向实证。

### 评审补充 · 外录与混合时基

FCPXML 原生路径将独立主声映射为母版中的专用纯音频角度，分配稳定 angleID，以 mc-source 选择 audio，各画面角选择 video。回读将音频角还原为独立 A 轨路由，禁止将它误计为画面角。声画同角时可选择 all。多路独立外录、声道布局与相位要另验，不能表达时按损失报告处理。此为优先实验映射，仍需目标版本 DTD 和实机验证。

X2 增加 25 fps 与 30000/1001 同母版、手机可变帧率与 48 kHz 外录。保留原始 PTS 映射，代理使用可逆源帧表；无法可靠回溯时在预检中阻断精确交换，不能强套固定帧率。X0 检查未激活机位与从未选用的相机声是否还在，并在切换前后对比主录音脉冲。
