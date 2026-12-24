# Mac Dev 46C · Build 65 字幕界面

[上一版验收](v46c-64-acceptance.md) · [设计规范](../DESIGN.md) · [Issue #2](https://github.com/billzhuang6569/zsir-editroom/issues/2)

## 修改理由

长采访需要同时看清更多字幕和剪辑点。上一版的断行比较重复展示整句，标题与按钮覆盖相邻轨道，面板的待核对入口另占一行。

- 只排一次原话。旧字用次级文字加删除线，新字用核对色和半粗体。断行显示 ↵，增删的空格显示 ·，未改变的空格照常显示。锁定和冲突才显示额外说明。长段差异可在浮层内滚动。
- 常规短句浮层由 316 点宽收为 236 点，示例高度 65 点。保留「忽略」「全部更新」「更新」以及 Esc 退出和原有更新范围。
- 素材和时间线共用紧凑字幕行，正文 12 点、行高 17 点、上下各留 8 点。单行高度从 46 点缩到 33 点。11 点等宽数字时间码，待核对数量收进搜索栏旁。文字测量和输入使用相同的宽度、字体和折行规则。
- 文本、样式、查找替换、跟随和样式参数控制项使用紧凑间距。顶部工具格、检查器宽度、片中字幕、样式参数值以及导出尺寸不变。
- 320 点面板的常显滚动条曾挡住更新按钮。按可见视口设置列宽，对 24 点更新按钮的完整可见范围做原生断言。

## Mac 原生实测

![行内改字和换行对比](v46c-65-diff.jpg)

![320 点字幕面板](v46c-65-panel.jpg)

在独立目录构建 Apple Silicon Mac Dev，保持后台无窗口和静音保护。截图仅使用合成测试素材。复验命令见下，所有脚本显式指定待测程序。

```bash
OUT="$(mktemp -d)"
bash scripts/build-mac-dev.sh "$OUT"
APP="$OUT/zsir-editroom.app"
bash scripts/check-inline-workspace.sh "$APP"
bash scripts/check-transcript.sh "$APP"
bash scripts/check-46b.sh "$APP"
bash scripts/check-content.sh "$APP"
bash scripts/check-reuse.sh "$APP"
python3 scripts/design-system.py --check
node --check DesignSystem/bundle.js
```

### 本轮结果

- 深色中文、浅色英文、灰色英文、琥珀中文的原生悬停、单条更新、批量更新与撤销通过。含 320 点宽面板常显滚动条和完整按钮范围检查。未逐一人工验收 VoiceOver、所有输入法和主题语言的全排列。
- ZIP 解压的应用通过 62 项字幕专项、248 项编辑器检查。回车插入新条目并移动光标，一万条字幕跟随 6,001 帧，拖动时间线恢复跟随，居中按实际行高计算。120 次工具切换宽度偏移 0 点。三种画幅均通过 SRT、ASS、视频与可见帧检查。
- 172 项主题对比度检查、组件库 JS 语法检查、四主题 38 个组件的本地导出与回读通过。只更新仓库内的设计规范与示例，未替换外部安装的组件库。
- Mac Dev 使用本地临时签名，ZIP 解压后逐文件比对和签名检查通过。本轮只调整字幕界面，真实云端识别不在本次验证范围内。
