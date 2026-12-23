# Mac Dev v42 · 内容工作台

右侧一级导航使用 52 × 52 的原生图文按钮，区分「属性」「字幕」「内容」。字幕保留连续校对和样式分区。内容面板默认 400 pt，可用右上角箭头展开。颜色由 Theme.swift 的当前调色板提供，格式工具与选段条也跟随应用主题。

## 试用

打开有口播的项目。选择左侧一条素材，然后点「内容」。没有本地转写时可以在受支持的设备上发起本地识别。如果只有最终混音的转写，音频素材可显示已识别区间，面板会注明范围。它不会把独立录音自动归给一个相机。

- 点击来源名切换素材或当前剪辑线。取消素材选择时回到剪辑线，图钉可固定正在读的文稿。时间线文稿优先展示可听的字幕录音，保留校对结果。没有混音录音时使用缓存的源转写。
- 单击虚线跳到已用位置。一句话用过多次时可选择出现位置。素材视角统计来自可见视频轨或可听音轨的引用，隐藏、静音且没有其他可用引用的部分不画线。相同位置的关联音画合并计数。
- 划选原话，选区按真实转写词的边界取整。单击未用原话可选整段。按工具栏设置标题、粗体、斜体、删除线、高亮、列表和引用。格式随工程保存，原话锁定，可在字幕中校正上屏文字。省略号菜单可调整字号、复制和导出 Markdown。高亮和删除线使用扩展语法。
- 拖动选段条左侧的文字或手柄到剪辑线，或点「追加」。原素材带上自身音频，纯录音仅添加声音。剪辑线选段复制首词至末词的连续时间区间，含原有机位、空隙和独立音轨。落点有其他片段时先确认全轨顺移。锁定轨道、离线素材和冲突转场会阻止有风险的操作。工程撤销可一次回退。
- 用工程副本验证复杂多机位、变速和转场边缘。旧版本无法保存新格式字段，请保留新版工程副本。

## Agent

MCP 客户端连接到本次构建后刷新工具列表。get_content 可分页读词、标注与引用。search_content 按原话查找，可传 usage 为 unused。source 为 timeline 或素材 UUID，first 和 last 使用返回的原话 ID，包含两端。get_content_selection 读取用户选区，get_content_usage 返回已用位置，select_content 和 reveal_content 负责选中与定位。format_content 修改格式。plan_content_edit 返回位置、时长、轨道和顺移影响。获得用户授权后用 plan_id 和 confirm=true 调用 apply_content_edit。每个编辑器只保留最近一个计划，提交前核对草稿和工程，旧计划不可重复应用。confirm 是调用方的确认声明，不等于独立的用户授权窗口。

## 复现与维护

文稿内容使用 WKWebView 承载本地 ProseMirror。工具栏、选段、时间线、项目历史与 MCP 均使用 Swift。禁止远端资源，原话作为文档文本节点传给编辑器。打包资源含上游许可。直接依赖 prosemirror-model 1.25.13、prosemirror-state 1.4.4、prosemirror-view 1.44.4、prosemirror-markdown 1.14.3，均为 MIT。构建工具 esbuild 0.28.2 为 MIT。

变更 WebContent 后在该目录运行 npm ci 和 npm run build，更新 Editroom/Resources/ContentEditor.html。打包和运行 Mac App 不需要 Node。运行 bash scripts/build-mac-dev.sh build/mac-dev-v42 生成本机开发包。scripts/check-content.sh 使用本机 ffmpeg 生成临时测试片，验证格式、时间映射、MCP、撤销与 WebKit。指定 EDITROOM_TEST_SNAPSHOT 为 JPEG 路径可保存原生检查器截图。增加 --content-window 可手动验证拖入原生时间线，测试会在落轨后校验并撤销。

## Mac 验收记录

2026-12-21 在 Apple Silicon Mac 的 1.3.12-dev.42（46）上跑通 30 项 v41 检查和 23 项内容检查。后者含原生窗口操作，使用临时合成视频和带时间的示例词，鼠标划选「我记得」后拖至 V1 的空白处，校验新增音视频的源入点与一次撤销。WebKit 长文测试使用 1,693 个合成段落。完整结果见本机构建目录的 acceptance.log 和 content-inspector.jpg。签名为本机 ad hoc，压缩后解包复验通过。

未用真实 AIVA 工程验收，未连接外部模型或云端 ASR。MCP 覆盖应用内工具调用与草稿，不含第三方客户端端到端测试。没有新增自由笔记或按文字删除视频的能力。当前连续选区包含中间的停顿，精度取决于 ASR 提供的词级时间。
