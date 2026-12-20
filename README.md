<p align="left"><img src="docs/readme-icon.png" width="108" alt="zsir-editroom icon"></p>

# zsir-editroom

剪辑师的预操作台和跨软件中转站，基于 [Editroom](https://github.com/robbietilton/Editroom) fork 开发。

zsir-editroom 保留 Editroom 已有的原生 macOS 剪辑交互、时间线、预览、素材库、检查器、快捷键和剪辑手感。它把素材整理、豆包语音转写、字幕校对、Agent 粗剪和三家 NLE 交接能力接在这套成熟体验上。

## 产品定位

剪辑师在 zsir-editroom 里完成素材理解、字幕和预剪，再回到 Final Cut Pro、DaVinci Resolve 或 Premiere Pro 做最终剪辑、调色、混音、包装和交付。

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

项目已完成 fork 基线和第一批 P1/P2/P3/P4 代码切片，处于完整 Xcode 与真实 NLE 验收前。产品合同见 [`docs/product-zsir-editroom.md`](docs/product-zsir-editroom.md)，开发清单见 [`docs/plan.md`](docs/plan.md)。

## 构建

需要 macOS 14 或更高版本和 Apple Silicon。打开 `Editroom.xcodeproj`，运行 `zsir-editroom` scheme。

当前开发机的命令行工具环境没有完整 Xcode，因此尚未在本机完成 `xcodebuild` 验证。真实 Mac 验收以完整 Xcode、签名和三家 NLE 实机导入为准。

## 许可证

本项目保留上游 Editroom 的 MIT 许可证。应用内继续使用 FFmpeg 独立子进程，并保留其 LGPL 说明，详见 `Vendor/ffmpeg/README.md`。
