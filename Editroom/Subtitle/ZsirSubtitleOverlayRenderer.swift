import AVFoundation
import AppKit
import CoreText
import Foundation

/// The result of a subtitle render. The file itself is a video-only ProRes 4444 movie with an
/// unassociated transparent alpha channel. No source media or project state is modified.
struct ZsirSubtitleRenderReport: Codable, Equatable {
    static let schema = "zsir.subtitle-render.v1"
    let schema: String
    let path: String
    let frameCount: Int64
    let durationMilliseconds: Int64
    let codec: String
    let pixelFormat: String
    let transparent: Bool
}

enum ZsirSubtitleRenderError: LocalizedError {
    case invalidManifest(String)
    case destinationExists
    case cannotCreateWriter(String)
    case cannotStartWriter(String)
    case cannotCreatePixelBuffer
    case appendFailed(String)
    case finishFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidManifest(let message): return "字幕渲染清单无效：\(message)"
        case .destinationExists: return "字幕渲染目标已经存在。为避免覆盖，渲染已停止。"
        case .cannotCreateWriter(let message): return "无法创建 ProRes 4444 写入器：\(message)"
        case .cannotStartWriter(let message): return "无法启动 ProRes 4444 写入器：\(message)"
        case .cannotCreatePixelBuffer: return "无法创建字幕帧缓冲区。"
        case .appendFailed(let message): return "字幕帧写入失败：\(message)"
        case .finishFailed(let message): return "字幕文件收尾失败：\(message)"
        }
    }
}

/// Renders the subtitle contract using AVFoundation's native ProRes encoder. The render is kept
/// deliberately small and deterministic so it can be replaced by a background job later without
/// changing the MCP or manifest contract.
enum ZsirSubtitleOverlayRenderer {
    static func render(manifest: ZsirSubtitleOverlayManifest, to destination: URL,exactFrames:Int64? = nil,
                       renderFrame:((Double,CVPixelBuffer)->Void)? = nil) async throws -> ZsirSubtitleRenderReport {
        guard destination.isFileURL, destination.path.hasPrefix("/") else {
            throw ZsirSubtitleRenderError.invalidManifest("目标必须是绝对文件路径。")
        }
        guard manifest.width > 0, manifest.height > 0 else {
            throw ZsirSubtitleRenderError.invalidManifest("画面尺寸必须大于 0。")
        }
        guard manifest.frameRate.numerator > 0, manifest.frameRate.numerator <= Int32.max, manifest.frameRate.denominator > 0 else {
            throw ZsirSubtitleRenderError.invalidManifest("帧率必须是正有理数。")
        }
        guard manifest.codec.lowercased() == "prores4444", manifest.transparent else {
            throw ZsirSubtitleRenderError.invalidManifest("字幕渲染只接受透明 ProRes 4444 清单。")
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw ZsirSubtitleRenderError.destinationExists
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        let numerator = Int64(manifest.frameRate.numerator)
        let denominator = Int64(manifest.frameRate.denominator)
        let duration = max(1, manifest.durationMilliseconds)
        let frameCount = exactFrames ?? max(1, (duration * numerator + (1_000 * denominator) - 1) / (1_000 * denominator))
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: temporary, fileType: .mov)
        } catch {
            throw ZsirSubtitleRenderError.cannotCreateWriter(error.localizedDescription)
        }
        var writerCompleted = false
        defer {
            if !writerCompleted { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: temporary)
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes4444,
            AVVideoWidthKey: manifest.width,
            AVVideoHeightKey: manifest.height
        ])
        // The default MOV scale (600) cannot represent 1001/30000 or 1001/60000.
        // Match track and container to the exact presentation grid, including the last sample.
        input.mediaTimeScale = CMTimeScale(numerator)
        writer.movieTimeScale = CMTimeScale(numerator)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: manifest.width,
            kCVPixelBufferHeightKey as String: manifest.height,
            kCVPixelBufferBytesPerRowAlignmentKey as String: manifest.width * 4,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        guard writer.canAdd(input) else {
            throw ZsirSubtitleRenderError.cannotCreateWriter("AVAssetWriter 不接受视频输入。")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw ZsirSubtitleRenderError.cannotStartWriter(writer.error?.localizedDescription ?? "未知错误")
        }
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<frameCount {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(2))
                if writer.status == .failed { throw ZsirSubtitleRenderError.appendFailed(writer.error?.localizedDescription ?? "未知错误") }
            }
            guard let pool = adaptor.pixelBufferPool else { throw ZsirSubtitleRenderError.cannotCreatePixelBuffer }
            var pixelBuffer: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
            guard status == kCVReturnSuccess, let pixelBuffer else { throw ZsirSubtitleRenderError.cannotCreatePixelBuffer }
            // Tell the ProRes writer explicitly that the source buffer carries alpha. Without
            // these attachments some macOS codec paths flatten transparent pixels to black.
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferAlphaChannelIsOpaque, kCFBooleanFalse, .shouldPropagate)
            let frameTimeMilliseconds = (Int64(frame) * 1_000 * denominator) / numerator
            if let renderFrame {
                autoreleasepool { renderFrame(Double(frame*denominator)/Double(numerator),pixelBuffer) }
            } else { draw(frameTimeMilliseconds: frameTimeMilliseconds, manifest: manifest, into: pixelBuffer) }
            let presentation = CMTime(value: Int64(frame) * denominator, timescale: Int32(numerator))
            guard adaptor.append(pixelBuffer, withPresentationTime: presentation) else {
                throw ZsirSubtitleRenderError.appendFailed(writer.error?.localizedDescription ?? "未知错误")
            }
        }
        writer.endSession(atSourceTime:CMTime(value:frameCount*denominator,timescale:Int32(numerator)))
        input.markAsFinished()
        try await finish(writer)
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: temporary.path) else {
            throw ZsirSubtitleRenderError.finishFailed("写入器完成后没有生成文件。")
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw ZsirSubtitleRenderError.destinationExists
        }
        do {
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            throw ZsirSubtitleRenderError.finishFailed(error.localizedDescription)
        }
        writerCompleted = true
        return ZsirSubtitleRenderReport(schema: ZsirSubtitleRenderReport.schema, path: destination.path,
                                        frameCount: frameCount, durationMilliseconds: duration,
                                        codec: "prores4444", pixelFormat: "yuva444p12le", transparent: true)
    }

    private static func finish(_ writer: AVAssetWriter) async throws {
        await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume() }
        }
        guard writer.status == .completed else {
            throw ZsirSubtitleRenderError.finishFailed(writer.error?.localizedDescription ?? "未知错误")
        }
    }

    private static func draw(frameTimeMilliseconds: Int64, manifest: ZsirSubtitleOverlayManifest,
                             into pixelBuffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let context = CGContext(data: base, width: manifest.width, height: manifest.height,
                                      bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        context.clear(CGRect(x: 0, y: 0, width: manifest.width, height: manifest.height))
        // Flip the Core Graphics origin so positions in the manifest are measured from the top.
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(manifest.height))
        context.scaleBy(x: 1, y: -1)
        let active = manifest.cues.filter { $0.startMilliseconds <= frameTimeMilliseconds && frameTimeMilliseconds < $0.endMilliseconds }
        for cue in active {
            draw(frameTimeMilliseconds: frameTimeMilliseconds, cue: cue, style: manifest.style,
                 width: manifest.width, height: manifest.height, in: context)
        }
        context.restoreGState()
    }

    private static func draw(frameTimeMilliseconds: Int64, cue: ZsirSubtitleCue, style: ZsirSubtitleStyle,
                             width: Int, height: Int, in context: CGContext) {
        let pointScale = CGFloat(min(width, height)) / 1_080
        let pointSize = CGFloat(max(1, style.fontSize)) * pointScale
        let requestedName = style.fontFamily == "system" ? "PingFang SC" : style.fontFamily
        func familyFont(_ family: String) -> CTFont {
            let name: String
            if family == "system" || family == "PingFang SC" {
                name = style.bold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
            } else {
                name = family
            }
            return CTFontCreateWithName(name as CFString, pointSize, nil)
        }
        let requested = familyFont(requestedName)
        let fonts = [requested,
                     CTFontCreateWithName("PingFangSC-Regular" as CFString, pointSize, nil),
                     CTFontCreateWithName("HiraginoSansGB-W3" as CFString, pointSize, nil),
                     CTFontCreateWithName("STHeiti-Light" as CFString, pointSize, nil),
                     CTFontCreateWithName("ArialUnicodeMS" as CFString, pointSize, nil)]
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let metricsLine = CTLineCreateWithAttributedString(NSAttributedString(string: cue.text,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): requested]))
        _ = CTLineGetTypographicBounds(metricsLine, &ascent, &descent, &leading)
        let tracking = CGFloat(style.tracking * Double(pointSize) / 100)
        let lines = cue.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let lineHeight = max(1, ascent + descent + leading)
        let totalHeight = lineHeight * CGFloat(max(1, lines.count))
        let lineWidths = lines.map { glyphs(for: $0, fonts: fonts).reduce(CGFloat(0)) { $0 + $1.advance } }
        let maxLineWidth = lineWidths.max() ?? 0
        let centerY = max(0, min(CGFloat(height), CGFloat(height) * CGFloat(style.positionY)))
        let firstBaseline = centerY - totalHeight / 2 + ascent
        context.saveGState()
        if style.background == true {
            let padding = pointSize * 0.24
            let anchorX = max(0, min(CGFloat(width), CGFloat(width) * CGFloat(style.positionX)))
            let originX = style.alignment == "left" ? anchorX : style.alignment == "right" ? anchorX - maxLineWidth : anchorX - maxLineWidth / 2
            let rect = CGRect(x: originX - padding, y: firstBaseline - ascent - padding,
                              width: maxLineWidth + padding * 2, height: totalHeight + padding * 2)
            let radius = min(rect.height / 2, max(0, CGFloat(style.backgroundCornerRadius ?? 14) * pointScale))
            context.setFillColor(color(style.backgroundColor ?? "#000000").copy(alpha: CGFloat(max(0, min(1, style.backgroundOpacity ?? 0.68)))) ?? color(style.backgroundColor ?? "#000000"))
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        if style.shadow {
            let alpha = max(0, min(1, style.shadowOpacity))
            let offset = CGFloat(style.shadowDistance) * pointScale
            let effectiveBlur = max(0, style.shadowBlur + style.shadowSpread)
            context.setShadow(offset: CGSize(width: offset, height: offset), blur: CGFloat(effectiveBlur) * pointScale,
                              color: color(style.shadowColor).copy(alpha: alpha))
        }
        if !cue.words.isEmpty && (style.highlight || style.reveal) {
            drawWordCue(frameTimeMilliseconds: frameTimeMilliseconds, words: cue.words, style: style,
                        fonts: fonts, anchorX: CGFloat(width) * CGFloat(style.positionX), baseline: firstBaseline,
                        tracking: tracking, in: context)
            context.restoreGState()
            return
        }
        for (lineIndex, line) in lines.enumerated() {
            let glyphs = glyphs(for: line, fonts: fonts)
            let lineWidth = glyphs.reduce(CGFloat(0)) { $0 + $1.advance } + tracking * CGFloat(max(0, glyphs.count - 1))
            let anchorX = max(0, min(CGFloat(width), CGFloat(width) * CGFloat(style.positionX)))
            let originX = style.alignment == "left" ? anchorX : style.alignment == "right" ? anchorX - lineWidth : anchorX - lineWidth / 2
            drawGlyphs(glyphs, style: style, originX: originX, baseline: firstBaseline + CGFloat(lineIndex) * lineHeight,
                       tracking: tracking, fillColor: color(style.textColor), in: context)
        }
        context.restoreGState()
    }

    /// CoreText's line rasterizer can be unavailable on a headless render worker. Drawing glyph
    /// outlines keeps the same font metrics and produces actual pixels in both UI and background
    /// render paths.
    private struct RenderGlyph {
        let font: CTFont
        let glyph: CGGlyph
        let advance: CGFloat
    }

    private static func glyphs(for text: String, fonts: [CTFont]) -> [RenderGlyph] {
        let units = Array(text.utf16)
        guard !units.isEmpty else { return [] }
        return units.map { unit in
            for font in fonts {
                var character = unit
                var glyph: CGGlyph = 0
                if CTFontGetGlyphsForCharacters(font, &character, &glyph, 1), glyph != 0 {
                    var advance = CGSize.zero
                    CTFontGetAdvancesForGlyphs(font, .default, [glyph], &advance, 1)
                    return RenderGlyph(font: font, glyph: glyph, advance: advance.width)
                }
            }
            return RenderGlyph(font: fonts[0], glyph: 0, advance: 0)
        }
    }

    private static func drawGlyphs(_ glyphs: [RenderGlyph], style: ZsirSubtitleStyle,
                                   originX: CGFloat, baseline: CGFloat, tracking: CGFloat,
                                   fillColor: CGColor, in context: CGContext) {
        var cursor = originX
        for item in glyphs {
            if item.glyph != 0, let path = CTFontCreatePathForGlyph(item.font, item.glyph, nil) {
                // The surrounding context uses top-left coordinates. Invert the outline once so
                // the glyph remains upright after that context flip.
                var transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: cursor, ty: baseline)
                if let transformed = path.copy(using: &transform) {
                    context.addPath(transformed)
                    if style.outline && style.outlineWidth > 0 {
                        context.setStrokeColor(color(style.outlineColor))
                        context.setLineWidth(CGFloat(style.outlineWidth) * 2)
                        context.setLineJoin(.round)
                        context.drawPath(using: .stroke)
                    }
                    context.addPath(transformed)
                    context.setFillColor(fillColor)
                    context.drawPath(using: .fill)
                }
            }
            cursor += item.advance + tracking
        }
    }

    private static func drawWordCue(frameTimeMilliseconds: Int64, words: [ZsirSubtitleWord], style: ZsirSubtitleStyle,
                                    fonts: [CTFont], anchorX: CGFloat, baseline: CGFloat, tracking: CGFloat,
                                    in context: CGContext) {
        let shown = style.reveal ? words.filter { $0.startMilliseconds <= frameTimeMilliseconds } : words
        guard !shown.isEmpty else { return }
        let parts = shown.map { (word: $0, glyphs: glyphs(for: $0.text, fonts: fonts)) }
        let gapWidth = glyphs(for: " ", fonts: fonts).reduce(CGFloat(0)) { $0 + $1.advance } + tracking
        let separators = zip(parts.dropLast(), parts.dropFirst()).map { CaptionText.needsSpace(between: $0.0.word.text, and: $0.1.word.text) ? gapWidth : 0 }
        let totalWidth = parts.enumerated().reduce(CGFloat(0)) { total, item in
            total + item.element.glyphs.reduce(CGFloat(0)) { $0 + $1.advance } + tracking
                + (item.offset < separators.count ? separators[item.offset] : 0)
        }
        var cursor = style.alignment == "left" ? anchorX : style.alignment == "right" ? anchorX - totalWidth : anchorX - totalWidth / 2
        for (index, part) in parts.enumerated() {
            let isActive = part.word.startMilliseconds <= frameTimeMilliseconds && frameTimeMilliseconds < part.word.endMilliseconds
            let fill = style.highlight && isActive ? color(style.highlightColor) : color(style.textColor)
            drawGlyphs(part.glyphs, style: style, originX: cursor, baseline: baseline, tracking: tracking,
                       fillColor: fill, in: context)
            cursor += part.glyphs.reduce(CGFloat(0)) { $0 + $1.advance } + tracking
            if index < separators.count { cursor += separators[index] }
        }
    }

    private static func color(_ value: String) -> CGColor {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard raw.count == 6, let rgb = UInt32(raw, radix: 16) else { return NSColor.white.cgColor }
        return CGColor(red: CGFloat((rgb >> 16) & 0xFF) / 255,
                       green: CGFloat((rgb >> 8) & 0xFF) / 255,
                       blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}
