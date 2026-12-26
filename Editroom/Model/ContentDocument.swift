import Foundation

/// A snapshot of corrected speech. Rendered text offsets never become media references.
struct ContentDocument {
    struct Word: Encodable, Equatable {
        var id: String
        var text: String
        var start: Double
        var end: Double
        var uses: [Double]
        var space: Bool
        var paragraph: Int
        var marks: [String]
        var breaks: [ContentBreak]? = nil
        var owner: String
        var anchor: Int64
        var legacyKey: String
        var spokenEnd: Double? = nil
        var lastParagraph: Int {
            paragraph + (breaks ?? []).filter { $0.offset > 0 && $0.kind == .paragraph }.count
        }
    }

    let assetID: UUID?
    var words: [Word] = []
    var partialSource = false
    var inferredHeads = Set<String>()
    var key: String { assetID?.uuidString ?? "timeline" }
    static let blocks = ["paragraph", "h1", "h2", "h3", "quote", "list"]
    static let inline = ["bold", "italic", "strike", "highlight"]

    init(_ p: Project, assetID: UUID?, sourceSheet:SourceCaptions? = nil, streamSheet:((Clip) -> SourceCaptions?)? = nil, transcript: (MediaAsset) -> Transcript?) {
        self.assetID = assetID
        var count = 0, para = 0, sentences = 0
        var speaker:String?
        var duplicates: [String: Int] = [:]
        func add(_ raw: String, _ t: Double, _ end: Double, _ owner: String, _ source: Double, _ uses: [Double], _ spokenEnd: Double? = nil, identity: Int64? = nil, oldOwner: String? = nil, voice:String? = nil) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, t.isFinite, end.isFinite, source.isFinite, t >= 0, end > t else { return }
            var space = false
            if let prev = words.last {
                let sentence = CaptionText.endsSentence(prev.text)
                if sentence { sentences += 1 }
                // A single speaker can ask a two-part question or answer
                // rhetorically. Use a question mark to infer a turn only
                // when the recognizer could not identify both speakers.
                let answer = (voice == nil || speaker == nil) && prev.text.last.map { "？?".contains($0) } == true
                let change = voice != nil && speaker != nil && voice != speaker
                if change || t - prev.end >= 1.35 || answer || (sentence && (sentences >= 3 || count >= 68)) ||
                    (count >= 200 && !CaptionText.badChineseBoundary(after:prev.text,before:text)) {
                    sentences = 0
                    para += 1
                    count = 0
                } else {
                    space = Self.needsSpace(prev.text,text)
                }
            }
            if let voice { speaker = voice }
            guard abs(source) < 1e10 else { return }
            let anchor = Int64((source * 1_000_000).rounded())
            let base = "\(owner):us\(identity ?? anchor)"
            let n = duplicates[base, default: 0]
            duplicates[base] = n + 1
            let id = n == 0 ? base : "\(base):\(n)"
            let suffix = n == 0 ? "" : ":\(n)"
            let priorKey = "\(oldOwner ?? owner):us\(anchor)" + suffix
            let legacy = priorKey != id && p.contentStyles?[priorKey] != nil ? priorKey :
                "\(oldOwner ?? owner):\(source.bitPattern)" + suffix
            words.append(Word(id: id, text: text, start: t, end: end, uses: uses,
                              space: space, paragraph: para, marks: p.contentStyles?[id] ?? p.contentStyles?[legacy] ?? [],
                              owner: owner, anchor: anchor, legacyKey: legacy, spokenEnd:spokenEnd))
            count += text.count
        }
        let audible = Set(p.audioTracks.filter(p.isAudible).map(\.id))
        if let id = assetID {
            guard let asset = p.asset(id) else { return }
            // Initial reading and every later edit share tokenization and punctuation.
            // Raw ASR remains available as the recovery point.
            let sheet:SourceCaptions
            if let sourceSheet { sheet = sourceSheet }
            else {
                let (words,part) = SourceCaptions.speech(in:p,asset:asset,transcript:transcript(asset))
                sheet = SourceCaptions.make(words,partial:part,preserving:p.sourceCaptions?[id])
            }
            let speech = sheet.words
            partialSource = sheet.partial
            let shown = Set(p.videoTracks.filter { !$0.hidden }.map(\.id))
            let clips = p.clips.filter {
                $0.assetID == id && !$0.isReversed && $0.playsSource &&
                ($0.kind == .audio ? audible.contains($0.trackID) : shown.contains($0.trackID))
            }.map { ($0, $0.sourceStart + $0.sourceLength) }
            for w in speech where w.end > w.start && w.start.isFinite && w.end.isFinite {
                var uses: [Double] = []
                for (c, stop) in clips where w.end > c.sourceStart && w.start < stop {
                    let point = c.start + c.timelineSpan(from: c.sourceStart, to: max(w.start, c.sourceStart))
                    if !uses.contains(where: { abs($0 - point) < 0.5 / p.fps }) { uses.append(point) }
                }
                add(w.text, max(0, w.start), min(asset.duration, w.end), id.uuidString, w.start, uses.sorted(),identity:w.identityUs,voice:w.speaker)
            }
        } else {
            // Project the audible caption takes even when the caption track is hidden.
            // Without captions, use cached source speech without creating a subtitle track.
            var copy = p
            let mix = p.captionedClips.contains { audible.contains($0.trackID) && $0.captionTake != nil }
            copy.captions = copy.captions ?? CaptionTrack()
            for i in copy.clips.indices {
                let c = copy.clips[i]
                if !audible.contains(c.trackID) || c.isReversed { copy.clips[i].captioned = nil }
                else if c.kind == .audio && c.captioned != true {
                    // A draft without a caption track can still use the source
                    // manuscript. Never refresh an existing occurrence in place.
                    let legacy = c.audioStreamID == p.asset(c.assetID)?.audioStreamID ? c.assetID.flatMap { p.sourceCaptions?[$0] } : nil
                    if let sheet = streamSheet?(c) ?? legacy {
                        // The manuscript also includes deliberately hidden source speech.
                        copy.clips[i].captionSheet = sheet.cues.filter { $0.until > c.sourceStart && $0.from < c.sourceStart+c.sourceLength }
                    } else if mix, var asset = p.asset(c.assetID) {
                        asset.audioStreamID = c.audioStreamID
                        if transcript(asset) == nil { partialSource = true }
                    }
                    copy.clips[i].captioned = true
                }
            }
            let duration = p.duration
            let blocks = CaptionLayout.blocks(copy, manuscript:true, transcript: transcript)
            // Re-typed words can share one real timestamp. Preserve that anchor as
            // one selectable unit, even if caption layout wraps it visually.
            for b in blocks {
                let owner = b.clipID.uuidString + "/" + b.assetID.uuidString
                let oldOwner = b.clipID.uuidString + "/" + (b.correctionID ?? b.assetID).uuidString
                for w in b.words {
                    if b.estimated, let identity = w.identityUs, let last = words.indices.last,
                       words[last].owner == owner, words[last].id == "\(owner):us\(identity)",
                       abs(words[last].end-w.start) < 0.000001 {
                        words[last].text += w.text
                        words[last].end = min(w.end,duration)
                        words[last].spokenEnd = w.spokenEnd
                        count += w.text.count
                        continue
                    }
                    if let last = words.indices.last, words[last].owner == owner, w.source.isFinite,
                       abs(w.source) < 1e10, words[last].anchor == Int64((w.source * 1_000_000).rounded()) {
                        words[last].text = CaptionText.join([words[last].text,w.text])
                        words[last].end = min(w.end, duration)
                        continue
                    }
                    add(w.text, max(0, w.start), min(w.end, duration), owner, w.source, [w.start], w.spokenEnd, identity:w.identityUs,oldOwner:oldOwner,voice:w.speaker)
                }
            }
        }
        rebalanceLongParagraphs()
        applyBreaks(in:p)
    }

    static func needsSpace(_ previous:String,_ text:String) -> Bool {
        CaptionText.proseSpace(previous,text) ||
            (previous.last.map({ ".,!?;:".contains($0) }) == true && text.first.map(CaptionText.isASCIIWord) == true)
    }

    /// Look back to a strong stop rather than cutting a long paragraph
    /// mid-thought. Preserve the IDs, spoken anchors and all explicit styles.
    private mutating func rebalanceLongParagraphs() {
        var begin = 0, next = 0
        while begin < words.count {
            var end = begin, count = 0
            while end < words.count && words[end].paragraph == words[begin].paragraph {
                count += words[end].text.count
                end += 1
            }
            var split:Int?
            if count > 145 && !words[begin..<end].contains(where:{ $0.marks.contains(where:Self.blocks.contains) }) {
                var n = 0, cost = Int.max
                for i in begin..<(end-1) {
                    let t = words[i].text
                    n += t.count
                    guard n >= 36, count-n >= 36,CaptionText.endsSentence(t) || CaptionText.endsClause(t) else { continue }
                    let score = abs(count/2-n)+(CaptionText.endsSentence(t) ? 0 : 38)
                    if score < cost { split = i+1; cost = score }
                }
            }
            for i in begin..<end {
                if i == split { next += 1; words[i].space = false }
                words[i].paragraph = next
            }
            next += 1
            begin = end
        }
    }

    var whole: Range<Int> { words.indices }
    func text(_ range: Range<Int>) -> String {
        CaptionText.join(words[range].map(\.text),prose:true)
    }

    func resolve(_ first: String, _ last: String) throws -> Range<Int> {
        guard let a = words.firstIndex(where: { $0.id == first }),
              let b = words.firstIndex(where: { $0.id == last }), b >= a else {
            throw MCPToolError(ui("选区已变化，请重新读取文稿。","The selection changed. Reload the document."))
        }
        return a..<(b + 1)
    }

    func format(_ range: Range<Int>, _ style: String, enabled: Bool? = nil, in project: inout Project) throws {
        guard !range.isEmpty, whole.clamped(to: range) == range,
              Self.inline.contains(style) || Self.blocks.contains(style) || style == "clear" else {
            throw MCPToolError(ui("无效的文稿格式或选区。","Check the document style and selection."))
        }
        let on = enabled ?? !words[range].allSatisfy { $0.marks.contains(style) }
        var styles = project.contentStyles ?? [:]
        let isBlock = Self.blocks.contains(style)
        let paragraphs = words[range.lowerBound].paragraph...words[range.upperBound - 1].lastParagraph
        for (i, word) in words.enumerated() where range.contains(i) || (isBlock && paragraphs.contains(word.paragraph)) {
            var marks = styles[word.id] ?? styles[word.legacyKey] ?? []
            styles[word.legacyKey] = nil
            if isBlock {
                marks.removeAll(where: Self.blocks.contains)
                if style != "paragraph" { marks.append(style) }
            } else if style == "clear" { marks = [] }
            else {
                marks.removeAll { $0 == style }
                if on { marks.append(style) }
            }
            styles[word.id] = marks.isEmpty ? nil : marks.sorted()
        }
        project.contentStyles = styles.isEmpty ? nil : styles
    }
}

struct ContentSelection: Equatable, Codable {
    let assetID: UUID?
    let first: String
    let last: String
    let text: String
    let start: Double
    let end: Double
    var length: Double { end - start }

    init(assetID: UUID?, start: Double, end: Double) {
        self.assetID = assetID
        self.start = start
        self.end = end
        first = ""; last = ""; text = ""
    }

    init(_ doc: ContentDocument, _ range: Range<Int>) {
        let a = doc.words[range.lowerBound], b = doc.words[range.upperBound - 1]
        assetID = doc.assetID
        first = a.id
        last = b.id
        text = doc.text(range)
        start = a.start
        end = b.end
    }

    func checked(in doc: ContentDocument) throws -> Range<Int> {
        let r = try doc.resolve(first, last)
        guard ContentSelection(doc, r) == self else { throw MCPToolError(ui("原话或时间已变化，请重新选段。","The quote or timing changed. Select it again.")) }
        return r
    }
}

/// The exact same bounded operation is used by the drop preview, the inspector and MCP.
struct ContentEdit {
    let start: Double
    let duration: Double
    let clips: [Clip]
    let sourceClipIDs: Set<UUID>
    let partClipIDs: [[UUID]]
    let savedCues:[UUID:[SpeechCue]]
    let ripple: Bool
    let splits: [CaptionSplit]
    private let copiedTracks: [CaptionTrack]

    struct Part {
        let selection: ContentSelection
        // Only parked timelines have a different set of clips and track IDs.
        var source: Project? = nil
        // A compiled cut can move a boundary to a shared frame or retain a
        // breath. The ghost and the final write must both use that exact cut.
        var frames: Range<Int>? = nil
        var savedCues:[SpeechCue]? = nil
        // A past Agent card must keep the sound the user auditioned.
        enum CapturedSound { case stream(Int32?) }
        var capturedSound:CapturedSound?
        var preserveClipIDs = false

        func duration(in destination: Project) -> Double {
            let (a,b) = ContentEdit.bounds(source ?? destination,selection:selection,frames:frames)
            return b-a
        }
    }

    init(_ p: Project, selection s: ContentSelection, at position: Double,
         video: UUID? = nil, audio: UUID? = nil, frames: Range<Int>? = nil) throws {
        try self.init(p, parts: [Part(selection:s)], at:position, video:video, audio:audio, frames:frames)
    }

    /// Take every excerpt from its original, unmodified edit. Perform the
    /// destination split/ripple just once, even when the drop precedes the source.
    init(_ p: Project, parts: [Part], at position: Double, video: UUID? = nil,
         audio: UUID? = nil, frames: Range<Int>? = nil) throws {
        guard position.isFinite, position >= 0, position <= p.duration + 86400,
              !parts.isEmpty, (parts.count == 1 || frames == nil) else {
            throw MCPToolError(ui("选段或插入位置无效。","Check the selection and insertion point."))
        }
        let t = position >= p.duration ? position : p.snapFrame(position)
        start = t
        var sourceIDs = Set<UUID>()
        var cues:[UUID:[SpeechCue]] = [:]
        var copies: [Clip] = []
        var partIDs: [[UUID]] = []
        var cuts: [CaptionSplit] = []
        var tracks: [CaptionTrack] = []
        var length = 0.0
        for part in parts {
            var fragment = try Self.excerpt(part.source ?? p, selection:part.selection, at:t + length,
                                            video:video, audio:audio, frames:part.frames ?? frames, preserveClipIDs:part.preserveClipIDs)
            if case .stream(let stream) = part.capturedSound {
                for i in fragment.clips.indices where fragment.clips[i].kind == .audio {
                    fragment.clips[i].audioStreamID = stream
                }
            }
            partIDs.append(fragment.clips.map(\.id))
            if part.selection.assetID != nil {
                sourceIDs.formUnion(fragment.clips.map(\.id))
                if let saved = part.savedCues, !saved.isEmpty {
                    for clip in fragment.clips where clip.kind == .audio { cues[clip.id] = saved }
                }
            }
            if let original = part.source {
                // A copied timeline quote can outlive the last captioned
                // occurrence. Carry its tracks too, without changing an
                // existing destination style or unhiding a retired track.
                for lane in original.captionTracks where !tracks.contains(where:{ $0.id == lane.id }) {
                    if fragment.clips.contains(where: { lane.role == .original ? $0.captioned == true : $0.captionDubs?[lane.id] != nil }) {
                        tracks.append(lane)
                    }
                }
                // Keep a multitrack excerpt on equivalent lanes. Never silently
                // unmute a second camera or discard a track to make it fit.
                for var clip in fragment.clips {
                    guard let track = original.track(clip.trackID),
                          let i = original.tracks(track.kind).firstIndex(where:{ $0.id == track.id }),
                          p.tracks(track.kind).indices.contains(i) else {
                        throw MCPToolError(ui("请先给这条时间线添加对应的音视频轨道。","Add the matching tracks to this timeline first."))
                    }
                    let lane = p.tracks(track.kind)[i]
                    guard !lane.locked, track.kind == .audio ? original.isAudible(track) == p.isAudible(lane) : track.hidden == lane.hidden else {
                        throw MCPToolError(ui("请先解锁对应轨道，并让画面显示和声音开关与原时间线一致。","Unlock the matching tracks and match visibility and mute settings to the source timeline."))
                    }
                    clip.trackID = lane.id
                    copies.append(clip)
                }
            } else { copies += fragment.clips }
            cuts += fragment.splits
            length += fragment.duration
        }
        if parts.contains(where: \.preserveClipIDs) {
            let ids = Set(copies.map(\.id))
            guard ids.count == copies.count, ids.isDisjoint(with:p.clips.map(\.id)) else {
                throw MCPToolError(ui("移动的片段仍与现有片段重叠，请核对这组剪辑。","The move still refers to an existing clip. Review the placement."))
            }
        }
        duration = length
        sourceClipIDs = sourceIDs
        savedCues = cues
        clips = copies
        partClipIDs = partIDs
        splits = cuts
        copiedTracks = tracks
        ripple = p.clips.contains { $0.start < t + length - 1e-7 && $0.end > t + 1e-7 }
        if ripple { try Self.checkRipple(p, at:t) }
    }

    private static func bounds(_ p:Project, selection s:ContentSelection, frames:Range<Int>?) -> (Double,Double) {
        let a = frames.map { Double($0.lowerBound) / p.fps } ?? max(0, floor(s.start * p.fps) / p.fps)
        let b = frames.map { Double($0.upperBound) / p.fps } ?? min(s.assetID.flatMap { p.asset($0)?.duration } ?? p.duration, ceil(s.end * p.fps) / p.fps)
        return (a,b)
    }

    private static func excerpt(_ p: Project, selection s: ContentSelection, at t: Double, video: UUID?,
                                audio: UUID?, frames: Range<Int>?, preserveClipIDs: Bool) throws -> (duration:Double, clips:[Clip], splits:[CaptionSplit]) {
        guard s.start.isFinite, s.end.isFinite, s.length > 0 else {
            throw MCPToolError(ui("选段或插入位置无效。","Check the selection and insertion point."))
        }
        let (a,b) = bounds(p,selection:s,frames:frames)
        let len = b - a
        guard len >= 0.5 / p.fps else { throw MCPToolError(ui("这段原话不足一帧，请扩大选区。","The selection is shorter than a frame. Select more words.")) }
        var added: [Clip] = []
        var boundaries: [CaptionSplit] = []
        if let id = s.assetID {
            guard let asset = p.asset(id), asset.kind != .image else { throw MCPToolError(ui("找不到原始音视频。","Relink the original audio or video.")) }
            let pair = UUID()
            if asset.kind == .video {
                guard let v = video ?? p.videoTracks.first(where: { !$0.hidden && !$0.locked })?.id,
                      v == TrackToken.newVideo || p.videoTracks.contains(where: { $0.id == v && !$0.hidden && !$0.locked })
                else { throw MCPToolError(ui("请选择可见且未锁定的视频轨道。","Choose a visible, unlocked video track.")) }
                added.append(Clip(trackID: v, kind: .video, assetID: id, start: t, duration: len,
                                  sourceStart: a, linkID: asset.hasAudio ? pair : nil))
            }
            if asset.kind == .audio || asset.hasAudio {
                guard let au = audio ?? p.audioTracks.first(where: { p.isAudible($0) && !$0.locked })?.id,
                      (au == TrackToken.newAudio && !p.audioTracks.contains(where: \.solo)) ||
                      p.audioTracks.contains(where: { $0.id == au && p.isAudible($0) && !$0.locked })
                else { throw MCPToolError(ui("请选择可听且未锁定的音频轨道。","Choose an audible, unlocked audio track.")) }
                let sound = Clip(trackID: au, kind: .audio, assetID: id, audioStreamID:asset.audioStreamID, start: t, duration: len,
                                 sourceStart: a, linkID: asset.kind == .video ? pair : nil)
                added.append(sound)
            }
        } else {
            // Copy the complete edited span, keeping camera cuts, external audio and time remaps.
            var links: [UUID: UUID] = [:]
            for c in p.clips where c.start < b - 1e-7 && c.end > a + 1e-7 {
                guard !p.isLocked(c.trackID) else { throw MCPToolError(ui("选段含锁定轨道，请先解锁后再复制。","Unlock the selected tracks before copying.")) }
                var copy = c
                if !preserveClipIDs { copy.id = UUID() }
                if !preserveClipIDs, let link = c.linkID {
                    let new = links[link] ?? UUID()
                    links[link] = new
                    copy.linkID = new
                }
                if !preserveClipIDs && c.start <= a { copy.transitionIn = nil }
                let tolerance = preserveClipIDs ? 1e-7 : 0
                if c.start < a - tolerance { copy.fadeIn = 0; copy.trimHead(to: a) }
                if c.end > b + tolerance { copy.fadeOut = 0; copy.trimTail(to: b) }
                copy.start = t + (copy.start - a)
                added.append(copy)
                for split in p.captionSplits ?? [] where split.clipID == c.id &&
                    split.afterSource >= copy.sourceStart && split.afterSource < copy.sourceStart + copy.sourceLength {
                    boundaries.append(CaptionSplit(clipID: copy.id, afterSource: split.afterSource))
                }
            }
        }
        guard !added.isEmpty else { throw MCPToolError(ui("选区中没有可以加入的片段。","There are no clips to insert in this selection.")) }
        return (len,added,boundaries)
    }

    private static func checkRipple(_ p: Project, at t: Double) throws {
        for c in p.clips where c.end > t + 1e-7 {
            if p.isLocked(c.trackID) { throw MCPToolError(ui("插入会移动锁定轨道，请改用追加。","Inserting would move a locked track. Append the selection instead.")) }
            if c.start < t - 1e-7 && min(t - c.start, c.end - t) <= 0.5 / p.fps {
                throw MCPToolError(ui("落点过于靠近剪辑点，请吸附到边界。","This is too close to a cut. Snap to the edge."))
            }
            if let transition = c.transitionIn, abs(c.start - t) < transition.duration {
                throw MCPToolError(ui("落点在转场中，请避开转场。","Choose an insertion point outside the transition."))
            }
        }
    }

    func apply(to p: inout Project) {
        if ripple {
            let crossing = p.clips.filter { $0.start < start && $0.end > start }
            p.split(ids: Set(crossing.map(\.id)), at: start)
            for i in p.clips.indices where p.clips[i].start >= start - 1e-7 { p.clips[i].start += duration }
            p.markers = p.markers?.map { m in var x = m; if m.time >= start { x.time += duration }; return x }
            if let point = p.inPoint, point >= start { p.inPoint = point + duration }
            if let point = p.outPoint, point >= start { p.outPoint = point + duration }
        }
        p.clips.append(contentsOf: clips)
        for lane in copiedTracks {
            if lane.role == .original {
                if p.captions == nil { p.captions = lane }
            } else if p.captionTrack(lane.id) == nil {
                p.captionAlternates = (p.captionAlternates ?? []) + [lane]
                if p.captionOrder != nil { p.captionOrder?.append(lane.id) }
            }
        }
        if !splits.isEmpty { p.captionSplits = (p.captionSplits ?? []) + splits }
        p.materializeTokens()
    }
}
