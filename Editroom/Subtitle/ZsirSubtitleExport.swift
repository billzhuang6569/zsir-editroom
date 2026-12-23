import Foundation

/// A subtitle cue with integer millisecond timing. The export layer never rounds a floating-point
/// time while serializing a project, so repeated exports produce identical bytes.
struct ZsirSubtitleCue: Codable, Equatable, Hashable {
    let id: String
    let startMilliseconds: Int64
    let endMilliseconds: Int64
    let text: String
    /// Optional word timing used by the renderer for Jianying-style highlight and reveal. Older
    /// manifests omit this field and continue to render the complete cue as one line.
    let words: [ZsirSubtitleWord]

    init(id: String, startMilliseconds: Int64, endMilliseconds: Int64, text: String,
         words: [ZsirSubtitleWord] = []) {
        self.id = id
        self.startMilliseconds = max(0, startMilliseconds)
        self.endMilliseconds = max(self.startMilliseconds + 1, endMilliseconds)
        self.text = text
        self.words = words
    }

    private enum CodingKeys: String, CodingKey { case id, startMilliseconds, endMilliseconds, text, words }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id),
                  startMilliseconds: try c.decode(Int64.self, forKey: .startMilliseconds),
                  endMilliseconds: try c.decode(Int64.self, forKey: .endMilliseconds),
                  text: try c.decode(String.self, forKey: .text),
                  words: try c.decodeIfPresent([ZsirSubtitleWord].self, forKey: .words) ?? [])
    }
}

struct ZsirSubtitleWord: Codable, Equatable, Hashable {
    let startMilliseconds: Int64
    let endMilliseconds: Int64
    let text: String

    init(startMilliseconds: Int64, endMilliseconds: Int64, text: String) {
        self.startMilliseconds = max(0, startMilliseconds)
        self.endMilliseconds = max(self.startMilliseconds + 1, endMilliseconds)
        self.text = text
    }
}

struct ZsirSubtitleStyle: Codable, Equatable, Hashable {
    var fontFamily = "system"
    var fontSize = 64
    var bold = true
    var tracking = 0.0
    var textColor = "#FFFFFF"
    var highlightColor = "#FFD633"
    var outlineColor = "#000000"
    var outline = true
    var outlineWidth = 3.0
    var shadow = false
    var shadowColor = "#000000"
    var shadowOpacity = 0.6
    var alignment = "center"
    var positionX = 0.5
    var positionY = 0.78
    var reveal = false
    var highlight = true
    var shadowBlur = 14.0
    var shadowSpread = 0.0
    var shadowDistance = 5.0
    /// Optional rounded background behind each cue. Optional keeps manifests made
    /// before the BG control readable.
    var background: Bool? = false
    var backgroundColor: String? = "#000000"
    var backgroundOpacity: Double? = 0.68
    var backgroundCornerRadius: Double? = 14
}

struct ZsirSubtitleFrameRate: Codable, Equatable, Hashable {
    let numerator: Int
    let denominator: Int

    init(numerator: Int, denominator: Int = 1) {
        precondition(numerator > 0 && denominator > 0)
        self.numerator = numerator
        self.denominator = denominator
    }

    static func from(_ value: Double) -> ZsirSubtitleFrameRate {
        let known: [(Double, Int, Int)] = [
            (23.976, 24_000, 1_001), (29.97, 30_000, 1_001), (47.952, 48_000, 1_001),
            (59.94, 60_000, 1_001), (119.88, 120_000, 1_001)
        ]
        if let match = known.first(where: { abs($0.0 - value) < 0.0005 }) {
            return ZsirSubtitleFrameRate(numerator: match.1, denominator: match.2)
        }
        let rounded = max(1, Int(value.rounded()))
        return ZsirSubtitleFrameRate(numerator: rounded)
    }
}

/// The handoff contract for a transparent subtitle movie. Rendering is deliberately separate from
/// this manifest, so a failed encoder never changes the project's captions or source media.
struct ZsirSubtitleOverlayManifest: Codable, Equatable {
    static let schema = "zsir.subtitle-overlay.v1"

    let schema: String
    let projectID: String
    let width: Int
    let height: Int
    let frameRate: ZsirSubtitleFrameRate
    let codec: String
    let pixelFormat: String
    let transparent: Bool
    let audio: Bool
    /// Total render duration in integer milliseconds. Keeping this in the contract makes the
    /// renderer independent from the current timeline and avoids a floating-point frame count.
    let durationMilliseconds: Int64
    let style: ZsirSubtitleStyle
    let cues: [ZsirSubtitleCue]

    init(projectID: String, width: Int, height: Int, frameRate: ZsirSubtitleFrameRate,
         style: ZsirSubtitleStyle, cues: [ZsirSubtitleCue], durationMilliseconds: Int64? = nil) {
        self.schema = Self.schema
        self.projectID = projectID
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.codec = "prores4444"
        // Apple's ProRes 4444 writer emits a 12-bit YUVA stream on current macOS codecs.
        self.pixelFormat = "yuva444p12le"
        self.transparent = true
        self.audio = false
        self.style = style
        self.cues = cues.sorted { $0.startMilliseconds == $1.startMilliseconds ? $0.id < $1.id : $0.startMilliseconds < $1.startMilliseconds }
        self.durationMilliseconds = max(1, durationMilliseconds ?? cues.map(\.endMilliseconds).max() ?? 1)
    }

    private enum CodingKeys: String, CodingKey {
        case schema, projectID, width, height, frameRate, codec, pixelFormat, transparent, audio
        case durationMilliseconds, style, cues
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decode(String.self, forKey: .schema)
        projectID = try c.decode(String.self, forKey: .projectID)
        width = try c.decode(Int.self, forKey: .width)
        height = try c.decode(Int.self, forKey: .height)
        frameRate = try c.decode(ZsirSubtitleFrameRate.self, forKey: .frameRate)
        codec = try c.decode(String.self, forKey: .codec)
        pixelFormat = try c.decode(String.self, forKey: .pixelFormat)
        transparent = try c.decode(Bool.self, forKey: .transparent)
        audio = try c.decode(Bool.self, forKey: .audio)
        style = try c.decode(ZsirSubtitleStyle.self, forKey: .style)
        cues = try c.decode([ZsirSubtitleCue].self, forKey: .cues)
        durationMilliseconds = max(1, try c.decodeIfPresent(Int64.self, forKey: .durationMilliseconds)
                                   ?? cues.map(\.endMilliseconds).max() ?? 1)
    }
}

enum ZsirSubtitleExport {
    static func srt(_ cues: [ZsirSubtitleCue]) -> String {
        cues.sorted { $0.startMilliseconds == $1.startMilliseconds ? $0.id < $1.id : $0.startMilliseconds < $1.startMilliseconds }
            .enumerated().map { index, cue in
                "\(index + 1)\n\(timestamp(cue.startMilliseconds)) --> \(timestamp(cue.endMilliseconds))\n\(cue.text.replacingOccurrences(of: "\n", with: "\n"))\n"
            }.joined(separator: "\n")
    }

    static func ass(_ manifest: ZsirSubtitleOverlayManifest) -> String {
        let style = manifest.style
        let primary = assColor(style.textColor)
        let outline = assColor(style.outlineColor)
        let shadow = style.shadow ? max(0, Int((style.shadowDistance + style.shadowSpread).rounded())) : 0
        let border = style.outline ? max(0, Int(style.outlineWidth.rounded())) : 0
        // ASS's 1/2/3 anchors are bottom aligned. CaptionStyle.positionY is measured from the top,
        // so its equivalent bottom margin is the remaining distance to the lower edge.
        let alignment = style.alignment == "left" ? 1 : style.alignment == "right" ? 3 : 2
        let marginY = max(1, Int((Double(manifest.height) * (1 - style.positionY)).rounded()))
        let font = style.fontFamily == "system" ? "Helvetica Neue" : style.fontFamily
        let bold = style.bold ? -1 : 0
        let tracking = String(format: "%.2f", style.tracking)
        let borderStyle = style.background == true ? 3 : 1
        let back = style.backgroundColor ?? "#000000"
        let backAlpha = max(0, min(255, Int(((1 - (style.backgroundOpacity ?? 0.68)) * 255).rounded())))
        let backColour = assColor(back).replacingOccurrences(of: "&H00", with: "&H\(String(format: "%02X", backAlpha))")
        let header = [
            "[Script Info]", "ScriptType: v4.00+", "PlayResX: \(manifest.width)", "PlayResY: \(manifest.height)", "WrapStyle: 2", "",
            "[V4+ Styles]", "Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding",
            "Style: Default,\(font),\(style.fontSize),\(primary),\(assColor(style.highlightColor)),\(outline),\(backColour),\(bold),0,0,0,100,100,\(tracking),0,\(borderStyle),\(border),\(shadow),\(alignment),40,40,\(marginY),1", "",
            "[Events]", "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text"
        ]
        let x = max(0, min(manifest.width, Int((Double(manifest.width) * style.positionX).rounded())))
        let y = max(0, min(manifest.height, Int((Double(manifest.height) * style.positionY).rounded())))
        let events = manifest.cues.map { cue in
                "Dialogue: 0,\(assTime(cue.startMilliseconds)),\(assTime(cue.endMilliseconds)),Default,,0,0,0,,{\\pos(\(x),\(y))}\(assText(cue.text))"
        }
        return (header + events).joined(separator: "\n") + "\n"
    }

    static func manifestData(_ manifest: ZsirSubtitleOverlayManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(manifest)
    }

    private static func timestamp(_ milliseconds: Int64) -> String {
        let total = max(0, milliseconds)
        let hours = total / 3_600_000
        let minutes = (total / 60_000) % 60
        let seconds = (total / 1_000) % 60
        let millis = total % 1_000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, seconds, millis)
    }

    static func assTime(_ milliseconds: Int64) -> String {
        let total = max(0, milliseconds)
        let hours = total / 3_600_000
        let minutes = (total / 60_000) % 60
        let seconds = (total / 1_000) % 60
        let centiseconds = (total % 1_000) / 10
        return String(format: "%d:%02d:%02d.%02d", hours, minutes, seconds, centiseconds)
    }

    private static func assColor(_ value: String) -> String {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard raw.count == 6, let rgb = UInt32(raw, radix: 16) else { return "&H00FFFFFF" }
        let r = (rgb >> 16) & 0xFF, g = (rgb >> 8) & 0xFF, b = rgb & 0xFF
        return String(format: "&H00%02X%02X%02X", b, g, r)
    }

    static func assText(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "{", with: "\\{" )
            .replacingOccurrences(of: "}", with: "\\}")
            .replacingOccurrences(of: "\n", with: "\\N")
    }
}
