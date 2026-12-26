<p align="left"><img src="assets/app-icon/png/tancut-256.png" width="108" alt="Tan Cut 图标"></p>

# Tan Cut：探咔

面向剪辑师的独立 macOS AI 剪辑工作台，源自开源项目 [Editroom](https://github.com/robbietilton/Editroom)。源码在 [billzhuang6569/tancut](https://github.com/billzhuang6569/tancut)。

Tan Cut：探咔 保留 Editroom 已有的原生 macOS 剪辑交互、时间线、预览、素材库、检查器、快捷键和剪辑手感。它把素材整理、豆包语音转写、字幕校对、Agent 粗剪和三家 NLE 交接能力接在这套成熟体验上。

## 产品定位

剪辑师在 Tan Cut：探咔 里完成素材理解、字幕和预剪，再回到 Final Cut Pro、DaVinci Resolve 或 Premiere Pro 做最终剪辑、调色、混音、包装和交付。

## 已实现的第一批能力

- 保留 Editroom 原有的实时播放、多轨时间线、剪切、修剪、转场、调色和音频工具
- 使用豆包语音 API 生成准确的词级转写和字幕
- 从飞书高亮原始转写稿中定位素材并建立粗剪
- 为素材生成转写、波形、关键帧宫格和 Agent 可读的画面摘要
- 多机位素材音频对位、分组和继续使用 Editroom 的多机位剪辑交互
- 剪映式字幕样式、动画和透明通道字幕渲染
- 人物素材检索、宫格报告和指定帧 MCP 查询
- 气口剪辑、自然停顿处理和切角度建议
- FCPXML、基础 OTIO 和基础 FCP7 XML 导出，配套交接预检和损失报告
- Claude、Codex 和内置 Agent 通过同一套 MCP 能力协同剪辑

## 状态

已具备本地音频安全上传桥接、透明 ProRes 4444 渲染和三种交接格式的稳定 ID 回读报告。Mac Dev `.app` 已在本机通过 LaunchServices 启动，FCPXML fixture 已完成 FCP 和 Resolve 的实机导入检查，Premiere 与完整 Xcode 仍待目标环境验收。产品合同见 [`docs/product-tancut.md`](docs/product-tancut.md)，开发清单见 [`docs/plan.md`](docs/plan.md)，验收清单见 [`docs/nle-acceptance.md`](docs/nle-acceptance.md)。

## 构建

需要 macOS 14 或更高版本和 Apple Silicon。打开 `Editroom.xcodeproj`，运行 `tancut` scheme。

开发模式也可以在没有完整 Xcode 的机器上直接生成标准 `.app` 包：

```bash
scripts/build-mac-dev.sh
open "build/mac-dev/Tan Cut.app"
```

这个脚本使用本机 macOS SDK 直接编译 Swift 5 源码，生成 Apple Silicon Dev 包，内置 `Vendor/ffmpeg/ffmpeg`，并进行临时 ad-hoc 签名。Sparkle 更新在 Dev 构建中保持关闭，发布构建可重新接入签名更新 feed。

完整 Xcode 安装后，推荐使用 `xcodebuild` 或 Xcode scheme 构建。真实 Mac 验收仍以完整 Xcode、签名和三家 NLE 实机导入为准。

## 许可证

本项目保留上游 Editroom 的 MIT 许可证。应用内继续使用 FFmpeg 独立子进程，并保留其 LGPL 说明，详见 `Vendor/ffmpeg/README.md`。
