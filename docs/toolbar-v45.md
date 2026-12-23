# Mac Dev v45 · 时间线原位改名

v44 双击后打开系统对话框，遮住预览。现在单击标签切换时间线，双击或右键选「重命名时间线」在标签内编辑。复用项目名称输入框，全选原名，回车确认，Esc 取消，空白名称保留原值。沿用 EditorModel.renameTimeline 和时间线原有标识。项目名单击改名不变。

## Apple Silicon 实机检查

在 ZIP 解压副本使用 --selftest --toolbar-check --timeline-window。双击「时间线 2」后在标题栏直接输入，Esc 恢复。单击切换「访谈长版」后双击另一条时间线，提交纯空格保留原名。再次双击改成「采访精剪」，回车完成。核对两条时间线标识、顺序、另一条名称及项目名称未变。在原包另用 --toolbar-window 确认单击改项目名后时间线名保持不变。

- [编辑中截图](../build/mac-dev-v45/toolbar45-rename.jpg)
- [默认宽度截图](../build/mac-dev-v45/toolbar45-252.jpg)
- [76 条检查及签名记录](../build/mac-dev-v45/acceptance.log)

使用隔离的临时项目。未对用户实际工程执行改名，未单独实测右键入口。无新增依赖或交接格式变更。
