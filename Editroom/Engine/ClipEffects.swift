import CoreImage
import Foundation

/// The effects a clip can have added (Mask, Green screen, Drop shadow), drawn on its picture by the compositor, for
/// the viewer and the export alike. What can be worked out once (a mask's shape, a key's colour table) is kept, so a
/// frame only pays for putting it together.
enum ClipEffects {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var keyTables: [ChromaKey: Data] = [:]
    nonisolated(unsafe) private static var masks: [MaskKey: CIImage] = [:]
    /// Shares the Metal-backed unmanaged CIContext from `TimelineCompositor` to avoid duplicate GPU caches.
    private static var maskContext: CIContext { TimelineCompositor.context }

    private struct MaskKey: Hashable {
        let mask: ClipMask
        let w: Int
        let h: Int
        /// Where the picture is in the frame (a portrait clip in a wide frame, say).
        let picture: [Int]
    }

    // MARK: Hue/Saturation and Levels

    private struct AdjustKey: Hashable {
        let hueSaturation: HueSaturation?
        let levels: LevelsAdjust?
    }
    nonisolated(unsafe) private static var adjustTables: [AdjustKey: Data] = [:]
    static let adjustDimension = 32

    /// One colour table for a clip's Hue/Saturation then Levels (nil when neither changes anything), applied after its
    /// grade the way the grade's own table is.
    static func adjustTable(hueSaturation: HueSaturation?, levels: LevelsAdjust?) -> Data? {
        let hs = hueSaturation.flatMap { $0.isNeutral ? nil : $0 }
        let lv = levels.flatMap { $0.isNeutral ? nil : $0 }
        guard hs != nil || lv != nil else { return nil }
        let key = AdjustKey(hueSaturation: hs, levels: lv)
        lock.lock()
        if let hit = adjustTables[key] { lock.unlock(); return hit }
        lock.unlock()
        let n = adjustDimension
        var cube = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    var c = (Double(r) / Double(n - 1), Double(g) / Double(n - 1), Double(b) / Double(n - 1))
                    if let hs { c = adjust(c, hs) }
                    if let lv {
                        let lo = lv.black / 255, hi = max(lo + 1 / 255, lv.white / 255)
                        let power = 1 / lv.gamma
                        func level(_ v: Double) -> Double { pow(min(1, max(0, (v - lo) / (hi - lo))), power) }
                        c = (level(c.0), level(c.1), level(c.2))
                    }
                    let i = ((b * n + g) * n + r) * 4
                    cube[i] = Float(c.0); cube[i + 1] = Float(c.1); cube[i + 2] = Float(c.2)
                }
            }
        }
        let data = cube.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock()
        if adjustTables.count > 32 { adjustTables.removeAll() }
        adjustTables[key] = data
        lock.unlock()
        return data
    }

    /// A colour through Hue/Saturation: Master for every colour, plus each range for colours near its hue (fully within
    /// 15°, fading out by 45°). Neighbouring ranges overlap so their shares always add up to the whole: a colour between
    /// Yellows and Greens gets half of each, added together and applied once (so −100 on both is fully −100).
    static func adjust(_ c: (Double, Double, Double), _ hs: HueSaturation) -> (Double, Double, Double) {
        var (h, s, l) = hsl(c)
        var dh = 0.0, ds = 0.0, dl = 0.0
        for range in HueSaturation.Range.allCases {
            let shift = hs.shift(range)
            guard !shift.isZero else { continue }
            var w = 1.0
            if let centre = range.hue {
                let d = abs(((h - centre + 540).truncatingRemainder(dividingBy: 360)) - 180)
                w = d <= 15 ? 1 : d >= 45 ? 0 : 1 - (d - 15) / 30
                if w <= 0 { continue }
            }
            dh += shift.hue * w
            ds += shift.saturation / 100 * w
            dl += shift.lightness / 100 * w
        }
        ds = min(1, max(-1, ds)); dl = min(1, max(-1, dl))
        h = (h + dh + 720).truncatingRemainder(dividingBy: 360)
        s = ds < 0 ? s * (1 + ds) : s + (1 - s) * ds
        l = dl < 0 ? l * (1 + dl) : l + (1 - l) * dl
        return rgb(h, min(1, max(0, s)), min(1, max(0, l)))
    }

    private static func hsl(_ c: (Double, Double, Double)) -> (Double, Double, Double) {
        let mx = max(c.0, c.1, c.2), mn = min(c.0, c.1, c.2), l = (mx + mn) / 2
        guard mx - mn > 1e-9 else { return (0, 0, l) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == c.0 { h = (c.1 - c.2) / d + (c.1 < c.2 ? 6 : 0) } else if mx == c.1 { h = (c.2 - c.0) / d + 2 } else { h = (c.0 - c.1) / d + 4 }
        h *= 60
        return (h, s, l)
    }

    private static func rgb(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
        guard s > 1e-9 else { return (l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q
        func f(_ t: Double) -> Double {
            var t = t
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1 / 6 { return p + (q - p) * 6 * t }
            if t < 1 / 2 { return q }
            if t < 2 / 3 { return p + (q - p) * (2 / 3 - t) * 6 }
            return p
        }
        let hh = h / 360
        return (f(hh + 1 / 3), f(hh), f(hh - 1 / 3))
    }

    // MARK: Green screen

    static let keyDimension = 48

    /// The picture with the screen's colour taken out (and the colour it spilled onto what's kept, toned down).
    static func key(_ image: CIImage, _ key: ChromaKey) -> CIImage {
        image.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": keyDimension,
            "inputCubeData": table(for: key),
        ])
    }

    /// For each colour: how much of the screen's colour it is (green or blue above the other two), and from that
    /// how much of it stays.
    static func table(for key: ChromaKey) -> Data {
        lock.lock()
        if let hit = keyTables[key] { lock.unlock(); return hit }
        lock.unlock()
        let n = keyDimension
        // More threshold takes out more: colours less strongly the screen's go too.
        let low = 0.32 * (1 - key.threshold / 100) + 0.02
        let width = 0.01 + key.feather / 100 * 0.3
        var cube = [Float](repeating: 0, count: n * n * n * 4)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let rf = Double(r) / Double(n - 1), gf = Double(g) / Double(n - 1), bf = Double(b) / Double(n - 1)
                    let screen = key.blue ? bf : gf
                    let others = key.blue ? max(rf, gf) : max(rf, bf)
                    let amount = screen - others
                    let gone = smoothstep(low, low + width, amount)
                    let alpha = 1 - gone
                    // What's kept loses the screen's tint where it's near the screen's colour.
                    let spill = amount > 0 ? smoothstep(0, low + width, amount) : 0
                    let cleaned = screen - (screen - others) * spill
                    var out = (r: rf, g: gf, b: bf)
                    if key.blue { out.b = cleaned } else { out.g = cleaned }
                    let i = ((b * n + g) * n + r) * 4
                    // Premultiplied, as Core Image works.
                    cube[i] = Float(out.r * alpha)
                    cube[i + 1] = Float(out.g * alpha)
                    cube[i + 2] = Float(out.b * alpha)
                    cube[i + 3] = Float(alpha)
                }
            }
        }
        let data = cube.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock()
        if keyTables.count > 16 { keyTables.removeAll() }
        keyTables[key] = data
        lock.unlock()
        return data
    }

    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        guard b > a else { return x >= a ? 1 : 0 }
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    // MARK: Mask

    /// The picture inside the mask (or outside it), in the frame `canvas` before the clip is moved or scaled.
    static func mask(_ image: CIImage, _ mask: ClipMask, canvas: CGSize) -> CIImage {
        let frame = CGRect(origin: .zero, size: canvas)
        let picture = image.extent.isInfinite ? frame : image.extent.intersection(frame)
        guard let shape = shape(mask, canvas: canvas, picture: picture) else { return image }
        return image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: shape,
        ])
    }

    /// The mask's shape: white where the picture stays, rendered once for each mask and frame size. Its soft edge
    /// fades inward, from the mask's edge and from the picture's own edges where the mask goes past them, so the
    /// picture never ends in a hard line.
    static func shape(_ mask: ClipMask, canvas: CGSize, picture: CGRect? = nil) -> CIImage? {
        let frame = CGRect(origin: .zero, size: canvas)
        let shown = (picture ?? frame).integral.intersection(frame)
        let key = MaskKey(mask: mask, w: Int(canvas.width), h: Int(canvas.height),
                          picture: [Int(shown.minX), Int(shown.minY), Int(shown.width), Int(shown.height)])
        lock.lock()
        if let hit = masks[key] { lock.unlock(); return hit }
        lock.unlock()
        let w = max(1, mask.width * canvas.width), h = max(1, mask.height * canvas.height)
        // Core Image's y runs up.
        let cx = mask.x * canvas.width, cy = (1 - mask.y) * canvas.height
        let radius = min(w, h) / 2 * min(1, max(0, mask.corners / 100))
        guard var shape = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
            "inputExtent": CIVector(cgRect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h)),
            "inputRadius": radius,
            "inputColor": CIColor.white,
        ])?.outputImage else { return nil }
        shape = shape.transformed(by: CGAffineTransform(rotationAngle: -mask.rotation * .pi / 180)
            .concatenating(CGAffineTransform(translationX: cx, y: cy)))
        // On black: what's kept is white.
        let black = CIImage(color: .black).cropped(to: frame)
        shape = shape.composited(over: black)
        if mask.keepOutside {
            shape = shape.applyingFilter("CIColorInvert")
        }
        // Only where there's picture: the footage's own edges are edges too.
        if shown != frame { shape = shape.cropped(to: shown).composited(over: black) }
        let soft = mask.feather * canvas.height / 1080
        if soft > 0.5 {
            // Shrunk by the feather, then softened by it: the fade sits inside the edge (the frame's own edge isn't one).
            shape = shape.clampedToExtent()
                .applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: soft])
                .applyingGaussianBlur(sigma: soft / 2)
                .cropped(to: frame)
        }
        // Drawn once into a picture of its own, so a frame doesn't blur it again.
        guard let cg = maskContext.createCGImage(shape.cropped(to: frame), from: frame, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray()) else { return nil }
        // Its values as they are (coverage, not a colour to match).
        let image = CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
        lock.lock()
        if masks.count > 24 { masks.removeAll() }
        masks[key] = image
        lock.unlock()
        return image
    }

    // MARK: Grain

    /// The picture with film grain, as film's grain behaves:
    /// - soft clumps rather than single pixels, mixed with bigger clumps by Roughness;
    /// - a softer layer of colour grain (Chroma) that changes hue, not brightness, as colour film's dye clouds do;
    /// - added to the picture (gamma-encoded, as the compositor works), weighted by its brightness: full in the midtones, about a
    ///   third in deep shadows and a quarter in highlights, never none (an Overlay or Soft Light blend leaves the
    ///   ends perfectly clean, which film never is); the brightness stays as it was on average.
    /// A new pattern every frame, the same one for the same frame (so the viewer and the export agree). Sizes are
    /// for a 1080-pixel-tall frame; only what's showing of the picture gets it.
    /// SplitMix64's finisher: every bit of the result depends on every bit of `x`.
    static func scramble(_ x: UInt64) -> UInt64 {
        var z = x &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    static func grain(_ image: CIImage, _ grain: FilmGrain, at t: Double, canvas: CGSize) -> CIImage {
        let frame = CGRect(origin: .zero, size: canvas)
        let shown = image.extent.isInfinite ? frame : image.extent.intersection(frame)
        let amount = min(1, max(0, grain.amount / 100))
        guard amount > 0, !shown.isEmpty else { return image }
        let k = canvas.height / 1080
        // Grain size in pixels: 0.8 (Size 0) to 1.6 (Size 100), softened so even the smallest is a clump of pixels.
        // Any bigger reads as blotches rather than grain.
        // Drawn small (an agent's look at a frame, say), a grain less than a pixel across would be harsh pixel
        // noise: it's kept a pixel across and made fainter instead, as shrinking a full-size frame would.
        let exact = (0.8 + min(1, max(0, grain.size / 100)) * 0.8) * k
        let cell = max(1, exact)
        let rough = min(1, max(0, grain.roughness / 100))
        let chroma = min(1, max(0, grain.colour / 100))
        // Which frame this is, for where in the noise its pattern comes from.
        let h = UInt64(max(0, (t * 60).rounded(.down)))
        /// a + b. Adding images would add their opacity too (to 2, which isn't capped here and then halves the
        /// colour), so it's their average, doubled, at full opacity.
        func sum(_ a: CIImage, _ b: CIImage) -> CIImage {
            a.applyingFilter("CIMix", parameters: [kCIInputBackgroundImageKey: b, kCIInputAmountKey: 0.5])
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 2, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 2, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 2, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                ])
        }
        /// Each channel from its own place in the noise. Core Image's noise is one fixed pattern, so a frame taken from
        /// a single place is the last frame's pattern moved, and the eye sees the grain slide (up, across, diagonally);
        /// the differences between channels from unrelated places are a new pattern every frame, as film's grain is.
        // What's drawn, with room for the softening at its edges.
        let around = shown.insetBy(dx: -16 * k - 8, dy: -16 * k - 8)
        func layer(_ size: CGFloat, _ salt: UInt64) -> CIImage? {
            var channels: [CIImage] = []
            for (i, pick) in [CIVector(x: 1, y: 0, z: 0, w: 0), CIVector(x: 0, y: 1, z: 0, w: 0), CIVector(x: 0, y: 0, z: 1, w: 0)].enumerated() {
                guard let random = CIFilter(name: "CIRandomGenerator")?.outputImage else { return nil }
                // Scrambled (not just multiplied: then every channel's place moved by the same amount from frame to
                // frame, and the pattern still slid).
                let r = scramble(scramble(h) ^ (salt &+ UInt64(i) &* 0x632B_E59B_D9B4_E019))
                let ox = CGFloat(r % 4096), oy = CGFloat((r >> 32) % 4096)
                // Turned to its own angle too: a turned pattern can't be had from the last frame's by any move, so
                // nothing is left for the eye to follow from frame to frame.
                let angle = CGFloat((r >> 12) & 0xFFFF) / 65536 * 2 * .pi
                let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
                channels.append(random
                    .transformed(by: CGAffineTransform(translationX: -ox, y: -oy).concatenating(CGAffineTransform(rotationAngle: angle))
                        .concatenating(CGAffineTransform(scaleX: size, y: size)))
                    // The noise's opacity is random too, and colour filters divide by it: where it's near nothing, that
                    // made values in the thousands (bright and pure-coloured specks). Fully opaque, the values are the
                    // noise's own, evenly spread from 0 to 1.
                    .settingAlphaOne(in: around)
                    .applyingFilter("CIColorMatrix", parameters: [
                        "inputRVector": i == 0 ? pick : zero, "inputGVector": i == 1 ? pick : zero, "inputBVector": i == 2 ? pick : zero,
                        "inputAVector": zero, "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                    ]))
            }
            // One noise value per grain, smoothed between them and softened into round clumps.
            return sum(sum(channels[0], channels[1]), channels[2]).applyingGaussianBlur(sigma: size * 0.5)
        }
        /// Signed noise from differences of a layer's channels (even either side of zero, as one channel alone
        /// isn't, as Core Image reads it). Opaque, or Core Image clears it.
        func signed(_ img: CIImage, _ r: CIVector, _ g: CIVector, _ b: CIVector) -> CIImage {
            img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": r, "inputGVector": g, "inputBVector": b,
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
        }
        guard let fine = layer(cell, 0), let coarse = layer(cell * 1.8, 0x5151) else { return image }
        let mixed = rough > 0 ? fine.applyingFilter("CIMix", parameters: [kCIInputBackgroundImageKey: coarse, kCIInputAmountKey: 1 - rough])
                              : fine
        // Mixing two layers lowers the noise's spread; that's made up. Then it's scaled so Amount 50 is about as
        // strong as fine cinematic grain and 100 is heavy.
        let even = 1 / max(0.5, ((1 - rough) * (1 - rough) + rough * rough).squareRoot())
        let g = even * amount * 0.26 * min(1, exact)
        var noise = signed(mixed, CIVector(x: g, y: -g, z: 0, w: 0), CIVector(x: g, y: -g, z: 0, w: 0), CIVector(x: g, y: -g, z: 0, w: 0))
        // The colour at the grain's own size: any bigger and it shows as coloured blotches.
        if chroma > 0, let dye = layer(cell, 0x3131) {
            // Each channel up or down against the next: colour without changing the brightness.
            let c = chroma * g * 0.8
            let tint = signed(dye, CIVector(x: c, y: -c, z: 0, w: 0), CIVector(x: 0, y: c, z: -c, w: 0), CIVector(x: -c, y: 0, z: c, w: 0))
            noise = sum(noise, tint)
        }
        noise = noise.cropped(to: shown)
        let encoded = image
        let grained = sum(noise, encoded)
        // How much of it shows, from the brightness: (0.3 + 0.7 · 4y(1 − y)) · (1 − 0.25y), as a polynomial.
        let luma = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
        let curve = CIVector(x: 0.3, y: 2.725, z: -3.5, w: 0.7)
        let weight = encoded
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": luma, "inputGVector": luma, "inputBVector": luma,
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
            .applyingFilter("CIColorPolynomial", parameters: [
                "inputRedCoefficients": curve, "inputGreenCoefficients": curve, "inputBlueCoefficients": curve,
                "inputAlphaCoefficients": CIVector(x: 1, y: 0, z: 0, w: 0),
            ])
        return grained
            .applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: encoded, kCIInputMaskImageKey: weight])
            .applyingFilter("CIBlendWithAlphaMask", parameters: [
                kCIInputBackgroundImageKey: CIImage.empty(),
                kCIInputMaskImageKey: image,
            ])
    }

    // MARK: Drop shadow

    /// The picture over its own soft shadow, the shape of what's showing of it (a masked or keyed clip's shadow follows
    /// what's left). Sizes are in points of a 1080-pixel-tall frame.
    static func shadow(_ image: CIImage, _ shadow: TextShadow, canvas: CGSize) -> CIImage {
        let k = canvas.height / 1080
        let c = shadow.color
        let tint = CIImage(color: CIColor(red: c.r, green: c.g, blue: c.b, alpha: shadow.opacity)).cropped(to: image.extent)
        var shade = tint.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: image,
        ])
        // Core Image's drop-shadow path has no separate spread knob. Treat the
        // spread as a controlled blur-radius adjustment so the shadow edge can
        // contract below zero or expand beyond the original blur.
        let sigma = max(0, shadow.blur + shadow.spread) * k / 2
        if sigma > 0 {
            // Downscale large soft blurs on the GPU (4x-16x fewer pixels) and scale back up — visually identical.
            let ds: CGFloat = sigma > 8 ? 0.25 : (sigma > 3 ? 0.5 : 1)
            if ds < 1 {
                shade = shade.transformed(by: CGAffineTransform(scaleX: ds, y: ds))
                    .applyingGaussianBlur(sigma: sigma * ds)
                    .transformed(by: CGAffineTransform(scaleX: 1 / ds, y: 1 / ds))
            } else {
                shade = shade.applyingGaussianBlur(sigma: sigma)
            }
        }
        let offset = shadow.offset(scale: k)
        shade = shade.transformed(by: CGAffineTransform(translationX: offset.width, y: offset.height))
        return image.composited(over: shade)
    }
}
