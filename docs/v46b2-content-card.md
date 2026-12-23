# 46B2 · 从内容卡片拖入选段

Mac Dev 1.3.15-dev.46b2（54） · Apple 芯片 · 2026-12-22

[下载测试版](../build/mac-dev-v46b2/zsir-editroom-1.3.15-dev.46b2-arm64.zip) · [5 秒无声演示](../build/mac-dev-v46b2/实测/拖动选段.mp4) · [落点截图](../build/mac-dev-v46b2/实测/落点预览.jpg)

## 怎么用

在「内容」里划选一句话，按住下方卡片的文字、时长、点阵或留白，直接拖到时间线。拖起后，缩略图和原话跟随鼠标。轨道上会显示片段范围，靠近剪辑点可以吸附，按住 ⌘ 可临时切换吸附。移到合适的位置再松手。拖出去松手或按 Esc 可取消，放好后按 ⌘Z 可撤销。

| 操作 | 结果 |
|---|---|
| 拖动素材文稿的选段 | 按原片入出点取材，拖到 V2 的带声片段同时进入 V2、A2 |
| 拖动时间线文稿的选段 | 复制所选时段的轨道组合，保留原片段与声画关系 |
| 经过锁定轨道 | 不可落片时在鼠标旁提示，原卡片留在原位 |
| 选段或工程在拖动期间改变 | 取消这次放置，防止把旧内容放到新位置 |
| 点击右侧按钮 | 试听只管预览，星形只收进采访草稿，「追加」只放到末尾。拖出按钮不会落片 |

已有内容处沿用原来的顺移确认。演示用 3 秒时间线，将原片 0.4 至 2 秒这段话拖到 4.4 秒，保留中间 1.4 秒空隙。

## 为什么要改

[旧版记录](library-v43.md) 曾以按住「追加」拖动作为验收方式。旧版透明层覆盖整张卡，拖动和按钮点击共用一套判断，还会把草稿按钮当成追加。新增测试在旧实现上复现了从「追加」拖到空白位置会插入一对音视频片段的问题。

- [卡片](../Editroom/UI/ContentWorkspace.swift#L214) 把拖动放在底层。按钮按实际布局独立响应，窄栏下提示保持一行。
- [拖动处理](../Editroom/UI/ContentDragHandle.swift) 冻结选段和当前工程版本，复用胶片缩略图缓存。鼠标移动 4 点后再提起，悬停只更新预览。
- [时间线](../Editroom/UI/TimelineCanvas.swift#L1360) 复用落轨、吸附和片段预览。吸附读取当前鼠标事件的修饰键。松手后再通过[原编辑入口](../Editroom/Model/ContentSession.swift#L189)复核并落片。

## 验收记录

[回归测试](../Editroom/App/ContentCardTests.swift) 在本机 macOS 27.3 上使用合成视频、内置文稿和真实编辑器视图。程序向自己的离屏窗口派发鼠标事件，无需接管桌面。演示从测试帧裁出卡片与时间线，按记录的坐标标出手形指针，关键节点停帧便于查看。未做前台手动鼠标测试，也未触发带弹窗的顺移确认。没有读取用户采访、调用语音服务或新增依赖。

| 解压版检查 | 结果 |
|---|---|
| [中文与助手开启](../build/mac-dev-v46b2/实测/核验/zh-release.log) · [英文窄栏](../build/mac-dev-v46b2/实测/核验/en-release.log) · [隐藏助手](../build/mac-dev-v46b2/实测/核验/no-release.log) | 分别通过 72、72、70 条检查。包含原有 40 条文稿与项目检查 |
| [46A 兼容性](../build/mac-dev-v46b2/实测/核验/v46a.log) · [Swift 独立测试](../build/mac-dev-v46b2/实测/核验/v46units.log) | 默认离线套件和 11 个独立测试通过 |
| [原生窗口与导出](../build/mac-dev-v46b2/实测/核验/native.log) | 222 条通过，横竖方三种导出验证通过 |
| [五套主题和中英文](../build/mac-dev-v46b2/实测/核验/v46b.log) | 10 组各通过 197 条检查。每组在属性、字幕、内容间切换 120 次，分隔线最大偏移 0 点 |
| [安装包](../build/mac-dev-v46b2/实测/核验/package.log) · [SHA-256](../build/mac-dev-v46b2/SHA256SUMS) | ZIP 回读与本机构建一致，应用与内置 FFmpeg 签名验证通过。本地临时签名，未公证 |

[选中文字](../build/mac-dev-v46b2/实测/选中文字.jpg) · [拖动](../build/mac-dev-v46b2/实测/放置预览.jpg) · [插入后](../build/mac-dev-v46b2/实测/插入完成.jpg) · [英文窄栏](../build/mac-dev-v46b2/实测/英文窄侧栏.jpg) · [关闭助手](../build/mac-dev-v46b2/实测/隐藏助手.jpg)

构建沿用 Swift 5 模式。已有的系统接口弃用和 Swift 6 并发警告仍在。可在仓库根目录用下面的命令复测拖放。

```sh
bash scripts/check-content.sh build/mac-dev-v46b2/zsir-editroom.app -workspaceInspectorWidth 384 -magicEnabled YES -editorLanguage zh
```
