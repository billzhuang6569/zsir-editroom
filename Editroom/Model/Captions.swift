import Foundation

/// A recognized take belongs to the project. Its immutable identity keeps playback fingerprints
/// cheap even for a long interview. The source transcript cache is never a mix destination.
struct CaptionTake: Codable, Hashable {
    let id: UUID
    let words: [Transcript.Word]
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct CaptionRevision: Codable, Equatable {
    var clips: [UUID: CaptionTake]
    var assets: [UUID: UUID]
    var fixes: [UUID: [CaptionFix]]?
    var splits: [CaptionSplit]?
    var sheets: [UUID:[SpeechCue]]?
    var fromSource: Set<UUID>?
    var continuous: Set<UUID>?
    var track: CaptionTrack?
}

struct CaptionTrack: Codable, Hashable, Identifiable {
    enum Role: String, Codable { case original, translation, independent }
    // A legacy document has exactly one original track. Scope its stable fallback by slot.
    static let legacy = UUID(uuidString:"00000000-0000-4000-8000-000000000001")!
    var hidden = false
    var style = CaptionStyle()
    var uid: UUID? = UUID()
    var title: String?
    var language: String?
    var purpose: Role?
    var frozen: Bool?
    var manuallyPlaced: Bool?
    var retired: Bool?
    var id: UUID { uid ?? Self.legacy }
    var role: Role { purpose ?? .original }
    var locked: Bool { frozen == true }
    var name: String {
        if let title, !title.isEmpty { return title }
        if role == .original { return ui("原声字幕","Original") }
        if role == .independent { return ui("文字轨","Text") }
        return language == "en" ? ui("英语译文","English") : ui("中文译文","Chinese")
    }
}

/// A reusable caption look saved with the project. Presets contain only visual settings and never
/// change caption text or timing.
struct CaptionStylePreset: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var style: CaptionStyle
}

/// How every caption looks. One style for the whole track.
struct CaptionStyle: Codable, Hashable {
    /// Point size relative to a 1080px frame's shorter side.
    var size: Double = 64
    /// Where the captions sit, as a fraction down the frame (their middle).
    var y: Double = 0.78
    /// The word being said lights up.
    var highlight = true
    var textColor = RGBA.white
    var highlightColor = RGBA(r: 1, g: 0.84, b: 0.25, a: 1)
    /// A dark edge around the letters, so they read over anything.
    var outline = true
    var outlineColor = RGBA.black
    /// Optional rounded background behind the complete caption line.
    var background = false
    var backgroundColor = RGBA.black
    /// Background alpha is separate from the colour well so the same colour can be reused at any opacity.
    var backgroundOpacity = 0.68
    var backgroundCornerRadius = 14.0

    // Everything below is nil until it's set, so a project that doesn't use it reads, draws and saves as before.
    /// Font family; nil is the heavy system font.
    var fontName: String?
    /// With a font: its bold face (nil is bold).
    var bold: Bool?
    /// Space added between letters, as a percentage of the size, like a title's.
    var tracking: Double?
    /// A soft shadow under the letters, like a title's, in points of a frame 1080 pixels on its shorter side.
    var shadow: TextShadow?
    /// Which edge of the caption sits at `x`; nil is its middle.
    var align: CaptionAlign?
    /// Where the captions sit across the frame, as a fraction; nil is the middle, or the margin on the side they're aligned to.
    var x: Double?
    /// Words appear as they're said, the caption filling in.
    var reveal: Bool?

    static let sizeRange = 28.0...400.0
    static let trackingRange = -50.0...100.0

    var isBold: Bool { bold ?? true }
    var alignment: CaptionAlign { align ?? .center }
    var across: Double { x ?? Self.restingAcross(alignment) }
    /// Where captions sit until they're moved: centred ones in the middle, left and right ones at the margin
    /// a full-width line leaves.
    static func restingAcross(_ align: CaptionAlign) -> Double { align == .left ? 0.07 : align == .right ? 0.93 : 0.5 }
    var reveals: Bool { reveal == true }
    var showsShadow: Bool { shadow?.on == true }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CaptionStyle()
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? d.size
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? d.y
        highlight = try c.decodeIfPresent(Bool.self, forKey: .highlight) ?? d.highlight
        textColor = try c.decodeIfPresent(RGBA.self, forKey: .textColor) ?? d.textColor
        highlightColor = try c.decodeIfPresent(RGBA.self, forKey: .highlightColor) ?? d.highlightColor
        outline = try c.decodeIfPresent(Bool.self, forKey: .outline) ?? d.outline
        outlineColor = try c.decodeIfPresent(RGBA.self, forKey: .outlineColor) ?? d.outlineColor
        background = try c.decodeIfPresent(Bool.self, forKey: .background) ?? d.background
        backgroundColor = try c.decodeIfPresent(RGBA.self, forKey: .backgroundColor) ?? d.backgroundColor
        backgroundOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? d.backgroundOpacity
        backgroundCornerRadius = try c.decodeIfPresent(Double.self, forKey: .backgroundCornerRadius) ?? d.backgroundCornerRadius
        fontName = try c.decodeIfPresent(String.self, forKey: .fontName)
        bold = try c.decodeIfPresent(Bool.self, forKey: .bold)
        tracking = try c.decodeIfPresent(Double.self, forKey: .tracking)
        shadow = try c.decodeIfPresent(TextShadow.self, forKey: .shadow)
        align = try c.decodeIfPresent(CaptionAlign.self, forKey: .align)
        x = try c.decodeIfPresent(Double.self, forKey: .x)
        reveal = try c.decodeIfPresent(Bool.self, forKey: .reveal)
    }
}

enum CaptionAlign: String, Codable, CaseIterable { case left, center, right }

/// A change to one word of a file's transcript, made on a caption: new text, or "" to leave it out.
/// Scoped to the clip take, or to the source file for legacy projects.
struct CaptionFix: Codable, Hashable {
    /// The word's start in the file, which identifies it.
    var start: Double
    var text: String
    /// Joined to the word before: its time goes to that word, whose text says them both.
    var merged: Bool?
}

/// One caption: a few words shown together.
struct CaptionBlock: Hashable, Identifiable {
    struct Word: Hashable {
        /// Timeline times.
        var start: Double
        var end: Double
        var text: String
        /// The word's start in its file, for fixes.
        var source: Double
        /// The words in the file it stands for (more than one when a retyped caption has new words).
        var covers: [Double]
        /// When ASR assigns a timestamp to punctuation, keep the end of the actual
        /// spoken token too. Captions still display for their original duration.
        var spokenEnd: Double? = nil
        var identityUs: Int64? = nil
        var speaker: String? = nil
    }

    /// The clip it comes from and its first word's time in the file: steady through trims and moves.
    var trackID: UUID?
    var cueKey: String?
    var review: String?
    var handEdited: Bool = false
    var estimated: Bool = false
    var id: String {
        if let trackID, let cueKey { return "\(trackID.uuidString)/\(clipID.uuidString)/\(cueKey)" }
        return "\(clipID.uuidString)@\(Int((words.first?.source ?? 0) * 1000))"
    }
    var clipID: UUID
    var assetID: UUID
    var start: Double
    var end: Double
    var words: [Word]
    var correctionID: UUID?
    /// Flat occurrence rows behind a display caption; never serialized.
    var members:[CaptionBlock] = []
    var parts:[CaptionBlock] { members.isEmpty ? [self] : members }
    var stopBefore = false
    var stopAfter = false

    var usesProseSpacing:Bool { cueKey != nil && cueKey?.hasPrefix("legacy-") != true }
    var text: String { CaptionText.join(words.map(\.text),prose:usesProseSpacing) }

    /// The words in the file the caption stands for, in order.
    var covered: [Double] {
        var out: [Double] = []
        for w in words { for c in w.covers where out.last != c && !out.contains(c) { out.append(c) } }
        return out
    }
}

/// Joins ASR tokens the way a caption reader expects them. Doubao and Apple's
/// recognisers can return one Chinese character per token. A normal word space
/// between those tokens makes the list look broken, so spaces are only inserted
/// between two ASCII word runs.
enum CaptionText {
    private static let punctuation = CharacterSet(charactersIn: "，。！？；：、,.!?;:…—-()（）【】[]『』“”‘’\"'")

    /// Original projects retain their stored cue layout. Newly recognized
    /// speech also needs a gap after English punctuation, units and names.
    static func proseSpace(_ lhs:String,_ rhs:String) -> Bool {
        guard let a = lhs.last, let b = rhs.first, isASCIIWord(b) else { return false }
        if isASCIIWord(a) { return true }
        if a == "." && b.isNumber && lhs.dropLast().last?.isNumber == true { return false }
        return ".,!?;:%℃°".contains(a) || lhs.hasSuffix("++")
    }

    static func join(_ parts: [String],prose:Bool = false) -> String {
        var result = ""
        for raw in parts {
            let part = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { continue }
            if !result.isEmpty, prose ? proseSpace(result,part) : needsSpace(between: result, and: part) { result.append(" ") }
            result.append(part)
        }
        return result
    }

    static func needsSpace(between left: String, and right: String) -> Bool {
        guard let a = left.last, let b = right.first else { return false }
        return isASCIIWord(a) && isASCIIWord(b)
    }

    static func isASCIIWord(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else { return false }
        return (scalar.value >= 48 && scalar.value <= 57) ||
            (scalar.value >= 65 && scalar.value <= 90) ||
            (scalar.value >= 97 && scalar.value <= 122)
    }

    static func width(of parts: [String]) -> Int { join(parts).count }

    static func normalize(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\s+([，。！？；：、,.!?;:…])", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "([，。！？；：、,.!?;:])\\1+", with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isPunctuationOnly(_ value: String) -> Bool {
        let scalars = value.unicodeScalars.filter { !$0.properties.isWhitespace }
        return !scalars.isEmpty && scalars.allSatisfy { punctuation.contains($0) }
    }

    static func endsSentence(_ value: String) -> Bool {
        value.last.map { "。！？.!?".contains($0) } ?? false
    }

    static func endsClause(_ value: String) -> Bool {
        value.last.map { "，、；：,;:".contains($0) } ?? false
    }

    static func badChineseBoundary(after left: String, before right: String) -> Bool {
        let neverAfter = "的地得和与跟及或在是把被给对向从往让将很最更太都也还就又才再而并这那每各第"
        let neverBefore = "的地得了着过吗呢吧啊呀嘛啦们"
        let a = left.last.map(String.init) ?? ""
        let b = right.first.map(String.init) ?? ""
        return neverAfter.contains(a) || neverBefore.contains(b) ||
            ["这个","那个","这些","那些","一个","一些","一种","一位"].contains(where:left.hasSuffix) ||
            ["似的","一样"].contains(where:right.hasPrefix) || ["上","下","里","中","后","前","时"].contains(right)
    }
}

/// A user-created break between two spoken tokens. It keeps source timing
/// intact while letting Return in the caption list make a new row.
struct CaptionSplit: Codable, Hashable {
    var clipID: UUID
    var afterSource: Double
}

extension Project {
    var mixTargets: Set<UUID> {
        let heard = Set(audioTracks.filter { isAudible($0) && !$0.locked }.map(\.id))
        return Set(clips.filter {
            $0.kind == .audio && $0.playsSource && !$0.playsBackwards && heard.contains($0.trackID)
        }.map(\.id))
    }

    // Snapshots preserve manual corrections even across a successful retry followed by Save / Open.
    func captionRevision(transcript: (Clip) -> Transcript?) -> CaptionRevision {
        var result = CaptionRevision(clips: [:], assets: [:], fixes: captionFixes, splits: captionSplits)
        result.track = captions
        let linked = Set(captionedClips.filter { $0.usesSourceCaptions == true }.map(\.id))
        if !linked.isEmpty { result.fromSource = linked }
        let flow = Set(captionedClips.filter { $0.continuousCaptions == true }.map(\.id))
        if !flow.isEmpty { result.continuous = flow }
        for c in captionedClips {
            if let sheet = c.captionSheet {
                if result.sheets == nil { result.sheets = [:] }
                result.sheets?[c.id] = sheet
            }
            guard let id = c.assetID else { continue }
            result.assets[c.id] = id
            result.clips[c.id] = c.captionTake ?? CaptionTake(id: id, words: transcript(c)?.words ?? [])
        }
        return result
    }

    func canRestore(_ revision: CaptionRevision) -> Bool {
        !revision.clips.isEmpty && revision.clips.keys.allSatisfy { id in
            guard let c = clip(id), let asset = revision.assets[id] else { return false }
            return c.assetID == asset && !isLocked(c.trackID)
        }
    }

    mutating func installCaptionRevision(_ revision: CaptionRevision) {
        for i in clips.indices where clips[i].kind == .audio {
            let take = revision.clips[clips[i].id]
            clips[i].usesSourceCaptions = revision.fromSource?.contains(clips[i].id) == true ? true : nil
            clips[i].continuousCaptions = revision.continuous?.contains(clips[i].id) == true ? true : nil
            clips[i].captionSheet = revision.sheets?[clips[i].id]
            clips[i].captionTake = take
            clips[i].captioned = take == nil ? nil : true
        }
        if let track = revision.track { captions = track }
        captionFixes = revision.fixes
        captionSplits = revision.splits
    }

    /// Assign each mixed word exactly once. Prefer the audible track covering the largest
    /// portion of the word, then the earlier track. An empty take must not fall back to ASR.
    mutating func applyMix(_ words: [Transcript.Word], targets: Set<UUID>, prior: CaptionRevision? = nil) -> Int {
        let tracks = audioTracks.filter(isAudible).map(\.id)
        let candidates = clips.filter {
            targets.contains($0.id) && $0.kind == .audio && $0.playsSource && !$0.playsBackwards &&
                !isLocked($0.trackID) && tracks.contains($0.trackID) && $0.assetID != nil
        }.sorted { tracks.firstIndex(of: $0.trackID)! < tracks.firstIndex(of: $1.trackID)! }
        var mapped: [UUID: [Transcript.Word]] = [:]
        for w in words where w.start.isFinite && w.end.isFinite && w.end > w.start && !w.text.isEmpty {
            var best: Clip?
            var length = 0.0
            for c in candidates {
                let overlap = min(w.end, c.end) - max(w.start, c.start)
                if overlap > length + 0.000001 { best = c; length = overlap }
            }
            guard let c = best else { continue }
            let lo = c.sourceTime(at: max(c.start, w.start))
            let hi = c.sourceTime(at: min(c.end, w.end))
            if hi > lo {
                var word = w
                word.start = lo; word.end = hi
                if candidates.contains(where:{ $0.id != c.id && min($0.end,w.end) > max($0.start,w.start) }) {
                    word.uncertainSource = true
                }
                mapped[c.id, default: []].append(word)
            }
        }
        guard !mapped.isEmpty else { return 0 }
        let eligible = Set(candidates.map(\.id))
        let changed = targets
        for i in clips.indices where changed.contains(clips[i].id) {
            let id = clips[i].id
            clips[i].captionSheet = nil
            clips[i].waitingForCaptions = nil
            clips[i].usesSourceCaptions = nil
            clips[i].captioned = eligible.contains(id) ? true : nil
            let oldWords = clips[i].captionTake?.words ?? prior?.clips[id]?.words ?? []
            let aligned = Transcript.carryingAnchors(mapped[id] ?? [],from:oldWords)
            clips[i].captionTake = eligible.contains(id) ? CaptionTake(id:UUID(),words:aligned) : nil
        }
        captionSplits = captionSplits?.filter { !changed.contains($0.clipID) }
        pruneCaptionFixes()
        return mapped.count
    }

    private mutating func pruneCaptionFixes() {
        let keys = Set(captionedClips.compactMap { $0.captionTake?.id ?? $0.assetID })
        captionFixes = captionFixes?.filter { keys.contains($0.key) }
        if captionFixes?.isEmpty == true { captionFixes = nil }
    }

    /// Clips whose speech is captioned: sound clips (a video's sound is its linked audio clip).
    var captionedClips: [Clip] {
        guard captions != nil else { return [] }
        return clips.filter { $0.captioned == true && $0.kind == .audio && $0.playsSource && !$0.playsBackwards }
    }

    /// The sound clips that captioning these clips means: each one's own sound, or its linked sound.
    func captionTargets(_ ids: Set<UUID>) -> Set<UUID> {
        let group = linked(ids)
        return Set(clips.filter { group.contains($0.id) && $0.kind == .audio && $0.playsSource }.map(\.id))
    }

    /// With nothing picked: the sound of clips from video files (people on camera), and of any track
    /// something ducks under (a voiceover). Music on its own track is left alone.
    var defaultCaptionTargets: Set<UUID> {
        let voices = Set(audioTracks.compactMap(\.duckUnder))
        return Set(clips.filter { c in
            guard c.kind == .audio, c.playsSource, let a = asset(c.assetID) else { return false }
            return a.kind == .video || voices.contains(c.trackID)
        }.map(\.id))
    }

    /// The clip menu targets speech by default. The sidebar always takes the whole mix.
    func captionRequestTargets(_ picked: Set<UUID>) -> Set<UUID> {
        let all = picked.isEmpty || picked.isSuperset(of: Set(clips.map(\.id)))
        let speaking = defaultCaptionTargets.intersection(mixTargets)
        let requested = all && !speaking.isEmpty ? speaking : captionTargets(picked).intersection(mixTargets)
        return requested.subtracting(captionedClips.map(\.id))
    }

    /// Turns captions on for these sound clips, making the caption track if there isn't one.
    mutating func addCaptions(_ ids: Set<UUID>) {
        if captions == nil { captions = CaptionTrack() }
        for i in clips.indices where ids.contains(clips[i].id) { clips[i].captioned = true; clips[i].waitingForCaptions = nil }
    }

    /// Turns captions off for these clips; the track goes when nothing's captioned any more. Words fixed or
    /// left out in a file no captioned clip uses any more go too, so captioning it again starts afresh.
    mutating func removeCaptions(_ ids: Set<UUID>) {
        for i in clips.indices where ids.contains(clips[i].id) {
            clips[i].waitingForCaptions = false
            clips[i].continuousCaptions = nil
            clips[i].captioned = nil; clips[i].captionTake = nil
            clips[i].captionSheet = nil; clips[i].usesSourceCaptions = nil
        }
        if !clips.contains(where: { $0.captioned == true }) { return removeCaptionTrack() }
        pruneCaptionFixes()
        let active = Set(clips.filter { $0.captioned == true }.map(\.id))
        captionSplits = captionSplits?.filter { active.contains($0.clipID) }
        if captionSplits?.isEmpty == true { captionSplits = nil }
    }

    /// Removes the caption track, every clip's captions, and every word fixed or left out.
    mutating func removeCaptionTrack() {
        captionAlternates = nil
        captionOrder = nil
        for i in clips.indices { clips[i].captionDubs = nil }
        captions = nil
        previousCaptions = nil
        captionFixes = nil
        captionSplits = nil
        for i in clips.indices {
            clips[i].waitingForCaptions = false
            clips[i].continuousCaptions = nil
            clips[i].captioned = nil; clips[i].captionTake = nil
            clips[i].captionSheet = nil; clips[i].usesSourceCaptions = nil
        }
    }

    /// Sets what a caption says. As many words as were said replace them one for one; otherwise the first
    /// word takes the whole text and the rest join it, so the caption keeps its time and the new words share
    /// it out. Empty text leaves them all out.
    mutating func setCaptionText(_ block: CaptionBlock, to text: String) {
        if let id = block.trackID, captionTrack(id)?.locked == true { return }
        if !block.members.isEmpty { reviseCombined(block,to:text); return }
        if changeCue(block, { $0.revise(text,in:block) }) { return }
        let new = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let said = block.covered
        var fixes = captionFixes?[block.correctionID ?? block.assetID] ?? []
        func set(_ source: Double, _ t: String, merged: Bool = false) {
            fixes.removeAll { abs($0.start - source) < 0.0005 }
            fixes.append(CaptionFix(start: source, text: t, merged: merged ? true : nil))
        }
        if new.isEmpty {
            for source in said { set(source, "") }
        } else if new.count == said.count {
            // Every word set, so words an earlier edit left out or joined come back.
            for (source, t) in zip(said, new) { set(source, t) }
        } else {
            for (i, source) in said.enumerated() { set(source, i == 0 ? new.joined(separator: " ") : "", merged: i > 0) }
        }
        if captionFixes == nil { captionFixes = [:] }
        captionFixes?[block.correctionID ?? block.assetID] = fixes.sorted { $0.start < $1.start }
    }
}

/// Lays out the captions: each captioned clip's words, where they're said on the timeline, in short
/// phrases that read at a glance.
enum CaptionLayout {
    /// Longest phrase, in characters, and longest time on screen.
    /// Chinese short-video captions are one line at 16 characters. English
    /// speech follows the wider two-line CapCut rule.
    static let maxChars = 16
    static let englishMaxChars = 42
    static let maxSeconds = 6.0
    /// A pause this long starts a new caption.
    static let pause = 0.7
    static let softPause = 0.3

    static func legacyBlocks(_ project: Project, transcript: (MediaAsset) -> Transcript?) -> [CaptionBlock] {
        var out: [CaptionBlock] = []
        // Legacy v39 projects may contain the same mix in several source caches. Collapse
        // overlapping copies before line breaking, retaining corrections and muted-only coverage.
        let audible = Set(project.audioTracks.filter(project.isAudible).map(\.id))
        let clips = project.captionedClips.filter { $0.captionSheet == nil && audible.contains($0.trackID) }
        func priority(_ c: Clip) -> Int {
            if let take = c.captionTake, take.id != c.assetID { return 0 }
            if let id = c.assetID, project.captionFixes?[id] != nil { return 1 }
            return audible.contains(c.trackID) ? 2 : 3
        }
        var seen: [String: [(UUID, Double, Double)]] = [:]
        for clip in clips.sorted(by: { priority($0) < priority($1) }) {
            guard var asset = project.asset(clip.assetID) else { continue }
            asset.audioStreamID = clip.audioStreamID
            guard let original = clip.captionTake?.words ?? transcript(asset)?.words else { continue }
            let words = original.filter { word in
                guard word.start.isFinite, word.end.isFinite, word.end > word.start else { return false }
                let mid = (word.start + word.end) / 2
                guard mid >= clip.sourceStart, mid < clip.sourceStart + clip.sourceLength else { return false }
                let a = clip.start + clip.timelineSpan(from: clip.sourceStart, to: word.start)
                let b = clip.start + clip.timelineSpan(from: clip.sourceStart, to: word.end)
                let key = CaptionText.normalize(word.text) + "|" + String(Int((a * 10).rounded()))
                if clip.captionTake == nil || clip.captionTake?.id == asset.id, seen[key]?.contains(where: {
                    $0.0 != clip.id && abs($0.1 - a) < 0.025 && abs($0.2 - b) < 0.04
                }) == true { return false }
                seen[key, default: []].append((clip.id, a, b))
                return true
            }
            let key = clip.captionTake?.id ?? asset.id
            out += blocks(for: clip, asset: asset, words: words, fixes: project.captionFixes?[key] ?? [],
                          splits: project.captionSplits ?? [])
        }
        out.sort { $0.start < $1.start }
        var rows: [CaptionBlock] = []
        for row in out {
            if let last = rows.last, last.clipID != row.clipID, last.text == row.text,
               abs(last.start - row.start) < 0.08 { continue }
            rows.append(row)
        }
        for i in rows.indices.dropLast() where rows[i].end > rows[i + 1].start {
            rows[i].end = rows[i + 1].start
        }
        return rows.filter { $0.end > $0.start }
    }

    /// A run of talking cut into even phrases: as many as keep each within `maxChars` and `maxSeconds`,
    /// each cut at the word nearest an even share (a little nearer after a comma).
    private static func phrases(_ run: [CaptionBlock.Word]) -> [[CaptionBlock.Word]] {
        guard let first = run.first, let last = run.last else { return [] }
        // Characters up to the end of each word.
        var ends: [Int] = []
        var total = 0
        var accumulated: [String] = []
        for w in run {
            accumulated.append(w.text)
            total = CaptionText.width(of: accumulated)
            ends.append(total)
        }
        let chinese = run.contains { $0.text.unicodeScalars.contains { $0.value >= 0x3400 && $0.value <= 0x9FFF } }
        let characterLimit = chinese ? maxChars : englishMaxChars
        let byChars = Int((Double(total) / Double(characterLimit)).rounded(.up))
        let byTime = Int(((last.end - first.start) / maxSeconds).rounded(.up))
        let n = min(run.count, max(1, byChars, byTime))
        guard n > 1 else { return [run] }
        var cuts: [Int] = []
        var from = 0
        for k in 1..<n {
            let target = Double(total) * Double(k) / Double(n)
            // Cut after word i (from ... run.count - (n - k) - 1, leaving a word for each phrase to come).
            // Never inside a retyped word's new words: they're one edit.
            var best: Int?, bestScore = Double.infinity
            for i in from...(run.count - (n - k) - 1) where run[i].source != run[i + 1].source {
                var score = abs(Double(ends[i]) - target)
                if CaptionText.endsClause(run[i].text) { score -= 6 }
                if CaptionText.endsSentence(run[i].text) { score -= 10 }
                let gap = run[i + 1].start - run[i].end
                if gap >= pause { score -= 20 }
                else if gap >= softPause { score -= 12 }
                // A grammatical boundary is more important than an even visual
                // split. Only fall back to it when the hard width/time limit
                // leaves no legal alternative.
                if chinese, CaptionText.badChineseBoundary(after: run[i].text, before: run[i + 1].text) { score += 100 }
                if score < bestScore { bestScore = score; best = i }
            }
            guard let best else { break }
            cuts.append(best)
            from = best + 1
            if from > run.count - 1 { break }
        }
        var out: [[CaptionBlock.Word]] = []
        var start = 0
        for c in cuts + [run.count - 1] {
            out.append(Array(run[start...c]))
            start = c + 1
        }
        return out
    }

    private static func blocks(for clip: Clip, asset: MediaAsset, words: [Transcript.Word], fixes: [CaptionFix],
                               splits: [CaptionSplit]) -> [CaptionBlock] {
        let s0 = clip.sourceStart, s1 = s0 + clip.sourceLength
        let at = { (s: Double) in min(clip.end, max(clip.start, clip.start + clip.timelineSpan(from: s0, to: s))) }
        // The words heard in the clip (most of the word inside it), on the timeline, with any fixes. A word
        // joined to the one before lends it its time.
        var entries: [CaptionBlock.Word] = []
        var pendingPunctuation = ""
        var previous: Double?
        for w in words {
            // A malformed provider token must never map to the clip's end. The
            // eight-second cap is generous for speech and prevents a bad token
            // from creating a subtitle that covers the complete edit.
            let safeStart = max(0, w.start)
            let safeEnd = min(max(w.end, safeStart + 0.02), safeStart + 8)
            let mid = (safeStart + safeEnd) / 2
            guard mid >= s0, mid < s1 else { continue }
            defer { previous = safeStart }
            let fix = fixes.first { abs($0.start - safeStart) < 0.0005 }
            let a = at(max(safeStart, s0)), b = at(min(safeEnd, s1))
            if fix?.merged == true {
                if let p = previous, let last = entries.last, last.covers.last == p {
                    entries[entries.count - 1].end = max(last.end, b)
                    entries[entries.count - 1].covers.append(safeStart)
                }
                continue
            }
            var text = CaptionText.normalize(fix?.text ?? w.text)
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty, b > a else { continue }
            if CaptionText.isPunctuationOnly(text) {
                if let index = entries.indices.last {
                    if entries[index].spokenEnd == nil { entries[index].spokenEnd = entries[index].end }
                    entries[index].text = CaptionText.normalize(entries[index].text + text)
                    entries[index].end = max(entries[index].end, b)
                } else {
                    // A clip can begin on a punctuation token. Do not let it
                    // become the first character of a new subtitle row.
                    pendingPunctuation = ""
                }
                continue
            }
            if !pendingPunctuation.isEmpty {
                text = pendingPunctuation + text
                pendingPunctuation = ""
            }
            entries.append(CaptionBlock.Word(start: a, end: b, text: text, source: safeStart, covers: [safeStart], identityUs:w.identityUs, speaker:w.speaker))
        }
        // A retyped word with several words in it: they share its time, by length.
        var heard: [CaptionBlock.Word] = []
        for e in entries {
            let parts = e.text.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count > 1 else { heard.append(e); continue }
            let weights = parts.map { Double($0.count + 1) }
            let total = weights.reduce(0, +)
            var t = e.start
            for (part, wt) in zip(parts, weights) {
                let d = (e.end - e.start) * wt / total
                heard.append(CaptionBlock.Word(start: t, end: t + d, text: part, source: e.source, covers: e.covers, spokenEnd:e.spokenEnd, identityUs:e.identityUs, speaker:e.speaker))
                t += d
            }
        }

        // Runs of talking: broken by a pause or the end of a sentence. Each run is then cut into as few
        // even phrases as keep each one short, so no word is left on its own.
        let splitSources = Set(splits.filter { $0.clipID == clip.id }.map { Int(($0.afterSource * 1000).rounded()) })
        var runs: [[CaptionBlock.Word]] = []
        for w in heard {
            if let last = runs.last?.last, w.start - last.end < pause,
               !CaptionText.endsSentence(last.text),
               !splitSources.contains(Int((last.source * 1000).rounded())) {
                runs[runs.count - 1].append(w)
            } else {
                runs.append([w])
            }
        }
        var groups = runs.flatMap(phrases)
        // A pause can produce a one- or two-character orphan. zsir-cut keeps
        // those attached to the following phrase when the combined row remains
        // readable, so the editor does not need to repair every short cue.
        if groups.count > 1 {
            var merged: [[CaptionBlock.Word]] = []
            for group in groups {
                if let previous = merged.last,
                   let a = previous.last,
                   let b = group.first,
                   // A sub-frame sentence at a recognition seam must not flash on its own.
                   // Keep both texts and word timings. Respect explicit user splits.
                   let first = previous.first,
                   (b.start - first.start < 0.10 ||
                    (previous.count <= 4 && !CaptionText.endsSentence(a.text) &&
                     CaptionText.width(of: previous.map(\.text) + group.map(\.text)) <= maxChars)),
                   b.start - a.end < 1.2,
                   !splitSources.contains(Int((a.source * 1000).rounded())) {
                    merged[merged.count - 1].append(contentsOf: group)
                } else {
                    merged.append(group)
                }
            }
            groups = merged
        }

        var out: [CaptionBlock] = []
        for (i, g) in groups.enumerated() {
            guard let first = g.first, let last = g.last else { continue }
            // Held a moment after the last word, never into the next caption or past the clip.
            let next = i + 1 < groups.count ? groups[i + 1][0].start : clip.end
            let safeLastEnd = min(max(last.end, first.start + 0.05), first.start + maxSeconds)
            let held = min(clip.end, max(safeLastEnd + 0.25, first.start + 0.6))
            let end = min(next, clip.end, held)
            let boundedEnd = min(end, clip.end, first.start + maxSeconds)
            out.append(CaptionBlock(clipID: clip.id, assetID: asset.id, start: first.start, end: boundedEnd, words: g, correctionID: clip.captionTake?.id))
        }
        return out
    }
}
