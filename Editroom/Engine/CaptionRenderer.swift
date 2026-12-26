import AppKit
import CoreImage

/// One caption as it's drawn: its words, which one is lit (the one being said), and when. Drawn in the
/// output's own frame, after any crop to another shape, so captions stay whole and in place on a
/// vertical or square export of a wide sequence.
struct CaptionLayer: Hashable {
    let start: Double
    let end: Double
    let words: [String]
    let lit: Int?
    let style: CaptionStyle
    /// How many of the words show (the rest are yet to be said); nil shows them all.
    var shown: Int? = nil
    /// The font's PostScript name; nil is the system font.
    var font: String? = nil
    var trackID: UUID?
    var pinned = false

    /// The caption placed on a frame of this size.
    func image(output: CGSize) -> CIImage? { CaptionRenderer.image(self, output: output) }
}

enum CaptionRenderer {
    /// A magnified detail rendered with the same face, effects and highlight as the viewer.
    static func preview(_ style: CaptionStyle) -> NSImage? {
        let font = style.fontName.flatMap { postScriptName($0, bold: style.isBold) }
        let sample = CaptionLayer(start: 0, end: 1, words: ["字幕", "预览"],
                                  lit: style.highlight ? 1 : nil, style: style, font: font)
        guard let image = sample.image(output: CGSize(width: 960, height: 540)) else { return nil }
        let w = max(236, image.extent.width, image.extent.height * 2.5)
        let rect = CGRect(x: image.extent.midX - w / 2, y: image.extent.midY - w / 5, width: w, height: w / 2.5)
        let rep = NSCIImageRep(ciImage: image.cropped(to: rect.integral))
        let result = NSImage(size: rep.size)
        result.addRepresentation(rep)
        return result
    }

    /// Each caption, split by word when the word being said lights up or words appear as they're said.
    static func layers(_ blocks: [CaptionBlock], style: CaptionStyle, pinned:Bool = false) -> [CaptionLayer] {
        var out: [CaptionLayer] = []
        let font = style.fontName.flatMap { $0.isEmpty ? nil : postScriptName($0, bold: style.isBold) }
        for b in blocks {
            var words = b.words.map(\.text)
            if b.usesProseSpacing {
                for i in words.indices.dropFirst() where CaptionText.proseSpace(words[i-1],words[i]) &&
                    !CaptionText.needsSpace(between:words[i-1],and:words[i]) {
                    words[i] = " " + words[i]
                }
            }
            func layer(_ start: Double, _ end: Double, lit: Int?, shown: Int?) -> CaptionLayer {
                CaptionLayer(start: start, end: end, words: words, lit: lit, style: style, shown: shown, font: font,trackID:b.trackID,pinned:pinned)
            }
            guard style.highlight || style.reveals, words.count > 1 else {
                out.append(layer(b.start, b.end, lit: style.highlight ? 0 : nil, shown: nil))
                continue
            }
            for (i, w) in b.words.enumerated() {
                // Never past the caption's own end: one cut short by the next would show under it.
                let start = min(i == 0 ? b.start : w.start, b.end)
                let end = min(i + 1 < b.words.count ? b.words[i + 1].start : b.end, b.end)
                guard end > start else { continue }
                out.append(layer(start, end, lit: style.highlight ? i : nil, shown: style.reveals && i + 1 < words.count ? i + 1 : nil))
            }
        }
        return out
    }

    /// The face a family and weight come to, by name: looked up once (on the main thread) so drawing needn't.
    static func postScriptName(_ family: String, bold: Bool) -> String? {
        if let f = NSFontManager.shared.font(withFamily: family, traits: bold ? .boldFontMask : [], weight: 5, size: 12) { return f.fontName }
        return NSFont(name: family, size: 12)?.fontName
    }

    private struct Key: Hashable {
        /// The caption, less its times and its place in the frame (placed after drawing).
        let layer: CaptionLayer
        let w: Int
        let h: Int
    }

    /// A drawn caption: its image, the margin round the text in it, and the text's size.
    private struct Drawn {
        let image: CIImage
        let pad: CGFloat
        let text: CGSize
        var bytes: Int { Int(image.extent.width * image.extent.height) * 4 }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Key: Drawn] = [:]
    nonisolated(unsafe) private static var order: [Key] = []
    nonisolated(unsafe) private static var held = 0
    /// Drawn captions kept, in bytes of picture: the oldest go first.
    private static let limit = 48 << 20

    /// The caption at the style's place in the frame. Drawn once and kept.
    static func image(_ layer: CaptionLayer, output: CGSize) -> CIImage? { placed(layer,output:output)?.image }

    static func placed(_ layer:CaptionLayer,output:CGSize) -> CaptionPlacement? {
        guard !layer.words.isEmpty, output.width > 0, output.height > 0 else { return nil }
        let style = layer.style
        var look = style
        look.y = 0
        look.x = nil
        let key = Key(layer: CaptionLayer(start: 0, end: 0, words: layer.words, lit: layer.lit, style: look, shown: layer.shown,
                                          font: layer.font),
                      w: Int(output.width), h: Int(output.height))
        lock.lock()
        let hit = cache[key]
        lock.unlock()
        let made = hit ?? draw(layer, output: output)
        guard let drawn = made else { return nil }
        if hit == nil {
            lock.lock()
            if cache[key] == nil {
                cache[key] = drawn
                order.append(key)
                held += drawn.bytes
                while held > limit, order.count > 1 {
                    if let old = cache.removeValue(forKey: order.removeFirst()) { held -= old.bytes }
                }
            }
            lock.unlock()
        }
        let cy = (1 - style.y) * output.height
        // The text itself (not its margin) with its left, middle or right at the style's place, kept inside the frame.
        let t = drawn.text
        let ax = style.across * output.width
        var x = ax - t.width / 2
        if style.alignment == .left { x = ax } else if style.alignment == .right { x = ax - t.width }
        // Keep the painted outline and background inside the output, even
        // when the pointer reaches a frame edge.
        let safe = min(drawn.pad,max(1,drawn.pad - CGFloat(style.size)*min(output.width,output.height)/1080 * (style.outline ? 0.18 : 0.28)))
        let dx = max(0,min(safe,(output.width-t.width)/2))
        let dy = max(0,min(safe,(output.height-t.height)/2))
        x = max(dx, min(x, output.width - t.width - dx))
        let y = max(dy, min(cy - t.height / 2, output.height - t.height - dy))
        let image = drawn.image.transformed(by:CGAffineTransform(translationX:(x-drawn.pad).rounded(),y:(y-drawn.pad).rounded()))
        let glyph = CGRect(x:x,y:output.height-y-t.height,width:t.width,height:t.height)
        return CaptionPlacement(layer:layer,image:image,box:glyph.insetBy(dx:-safe,dy:-safe),glyph:glyph)
    }

    private static func context(_ w: Int, _ h: Int) -> CGContext? {
        guard w > 0, h > 0, w < 16384, h < 16384 else { return nil }
        return CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    /// This is visual wrapping only. It never changes caption times or word indices.
    static func balancedSeam(_ words:[String],line:NSAttributedString,width:CGFloat) -> Int? {
        guard (2...80).contains(words.count), !line.string.contains("\n") else { return nil }
        let safe = CaptionLanguage.safeSeams(words)
        let tokens = words.map { Transcript.Word(start:0,end:1,text:$0) }
        var offset = 0, best: Int?, cost = CGFloat.infinity
        for i in 1..<words.count {
            offset += words[i-1].utf16.count
            let stop = offset
            if CaptionText.needsSpace(between:words[i-1],and:words[i]) { offset += 1 }
            guard safe.contains(i), offset < line.length, stop > 0 else { continue }
            let a = line.attributedSubstring(from:NSRange(location:0,length:stop)).size().width
            let b = line.attributedSubstring(from:NSRange(location:offset,length:line.length-offset)).size().width
            guard max(a,b) <= width-1 else { continue }
            let joint = CaptionLanguage.Joint(tokens,i)
            let penalty:CGFloat = joint.depends || joint.unfinished ? 1 : joint.weak ? 0.45 : 0
            let reward:CGFloat = CaptionText.endsClause(words[i-1]) || joint.launch || joint.predicateStart ? 0.15 : 0
            let score = abs(a-b)/max(width,1) + penalty - reward
            if score < cost { cost = score; best = i }
        }
        return best
    }

    /// The words in the style's font, the lit one in the highlight colour, with any outline, spacing or shadow.
    /// Words yet to be said are drawn clear, so the ones showing never move as the rest arrive.
    private static func draw(_ layer: CaptionLayer, output: CGSize) -> Drawn? {
        let style = layer.style, words = layer.words
        // Sizes are given for a frame 1080 pixels on its shorter side.
        let k = min(output.width, output.height) / 1080
        let pt = CGFloat(style.size) * k
        let ns = { (c: RGBA) in NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }
        func font(_ size: CGFloat) -> NSFont {
            if let name = layer.font, let f = NSFont(name: name, size: size) { return f }
            return NSFont.systemFont(ofSize: size, weight: style.isBold ? .heavy : .medium)
        }
        let para = NSMutableParagraphStyle()
        para.alignment = style.alignment == .left ? .left : style.alignment == .right ? .right : .center
        para.lineBreakMode = .byWordWrapping
        let tracking = (style.tracking ?? 0) != 0 ? style.tracking : nil
        // A little wider than a plain space: an outline eats into the gap.
        let gap = pt * 0.06
        let base = font(pt)
        var wrapBefore:Int?
        func text(fill: Bool) -> NSAttributedString {
            let s = NSMutableAttributedString()
            for (i, w) in words.enumerated() {
                if wrapBefore == i {
                    s.append(NSAttributedString(string:"\n",attributes:[.font:base]))
                } else if i > 0, CaptionText.needsSpace(between: words[i - 1], and: w) {
                    var attrs: [NSAttributedString.Key: Any] = [.font: base]
                    if tracking == nil { attrs[.kern] = gap }
                    s.append(NSAttributedString(string: " ", attributes: attrs))
                }
                var attrs: [NSAttributedString.Key: Any] = [.font: base]
                if layer.shown.map({ i >= $0 }) ?? false {
                    attrs[.foregroundColor] = NSColor.clear
                    if !fill { attrs[.strokeColor] = NSColor.clear; attrs[.strokeWidth] = 22.0 }
                } else if fill {
                    attrs[.foregroundColor] = ns(i == layer.lit ? style.highlightColor : style.textColor)
                } else {
                    attrs[.foregroundColor] = ns(style.outlineColor)
                    attrs[.strokeColor] = ns(style.outlineColor)
                    attrs[.strokeWidth] = 22.0
                }
                s.append(NSAttributedString(string: w, attributes: attrs))
            }
            s.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: s.length))
            // As titles do it: the system's letter spacing, by the caption's size.
            if let tracking {
                let amount = CGFloat(tracking / 100) * pt
                s.addAttribute(.tracking, value: amount, range: NSRange(location: 0, length: s.length))
                let str = s.string as NSString
                for i in 0..<str.length where str.character(at: i) == 0x20 {
                    s.addAttribute(.tracking, value: amount + gap, range: NSRange(location: i, length: 1))
                }
            }
            return s
        }
        var fill = text(fill: true)
        let opts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        func measure(_ width: CGFloat) -> CGRect {
            fill.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: opts)
        }
        var bounds = measure(output.width * 0.86)
        let single = measure(.greatestFiniteMagnitude).height
        if bounds.height > single*1.5, bounds.height < single*2.5,
           let seam = balancedSeam(words,line:fill,width:output.width*0.86) {
            wrapBefore = seam
            fill = text(fill:true)
            let paired = measure(output.width*0.86)
            if paired.height <= bounds.height+0.5 { bounds = paired }
            else { wrapBefore = nil; fill = text(fill:true) }
        }
        // Wrapped: as narrow as keeps the same number of lines, so they come out even, not one word left alone below.
        if wrapBefore == nil && bounds.height > single * 1.5 {
            var lo: CGFloat = 0, hi = output.width * 0.86
            for _ in 0..<10 {
                let mid = (lo + hi) / 2
                if measure(mid).height <= bounds.height + 0.5 { hi = mid } else { lo = mid }
            }
            bounds = measure(hi)
        }
        let shadow = style.showsShadow ? style.shadow : nil
        let reach = shadow.map { CGFloat(max(0, $0.blur + $0.spread) * 1.5 + $0.distance + max(0, $0.spread)) * k } ?? 0
        // Room for the outline, shadow, and optional caption background.
        let backgroundPad = style.background ? pt * 0.24 : 0
        let pad = ceil(pt * 0.3 + reach + backgroundPad)
        let tw = ceil(bounds.width) + 1, th = ceil(bounds.height)
        guard let ctx = context(Int(tw + pad * 2), Int(th + pad * 2)) else { return nil }
        ctx.setLineJoin(.round)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let r = CGRect(x: pad, y: pad, width: tw, height: th)
        if style.background {
            let bg = style.backgroundColor
            let alpha = CGFloat(max(0, min(1, style.backgroundOpacity * bg.a)))
            ctx.setFillColor(CGColor(srgbRed: bg.r, green: bg.g, blue: bg.b, alpha: alpha))
            let rect = r.insetBy(dx: -backgroundPad, dy: -backgroundPad)
            let radius = min(rect.height / 2, max(0, CGFloat(style.backgroundCornerRadius) * k))
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }
        if let shadow {
            // One shadow for the letters and their outline together, not one for each.
            let s = shadow.color
            // CoreGraphics has no native spread control. Adjusting the blur radius
            // keeps the edge contraction/expansion stable in the raster renderer.
            let effectiveBlur = max(0, shadow.blur + shadow.spread)
            ctx.setShadow(offset: shadow.offset(scale: k), blur: CGFloat(effectiveBlur) * k,
                          color: CGColor(srgbRed: s.r, green: s.g, blue: s.b, alpha: CGFloat(shadow.opacity)))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        if style.outline { text(fill: false).draw(with: r, options: opts) }
        fill.draw(with: r, options: opts)
        if shadow != nil { ctx.endTransparencyLayer() }
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        return Drawn(image: CIImage(cgImage: cg), pad: pad, text: CGSize(width: tw, height: th))
    }
}
