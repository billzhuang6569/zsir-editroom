import Foundation

struct CutTime {
    let rate: ZsirFrameRate
    init(_ fps: Double) { rate = .forTimelineFPS(fps) }
    var fps: Double { Double(rate.numerator) / Double(rate.denominator) }

    func cap(_ ms: Int) throws -> Int {
        guard (1...86_400_000).contains(ms), rate.numerator < 10_000_000 else { throw MCPToolError(ui("时长必须在一天以内。","Choose a duration of at most one day.")) }
        return Int(Int64(ms) * rate.numerator / (1000 * rate.denominator))
    }
    func frame(_ seconds: Double, _ rounding: FloatingPointRoundingRule) -> Int {
        let x = seconds * fps
        let nearest = x.rounded()
        return Int(abs(x - nearest) < 0.0000001 ? nearest : x.rounded(rounding))
    }
    func seconds(_ frame: Int) -> Double { Double(frame) / fps }
    func samples(_ frame: Int) -> Int {
        Int((Int64(frame) * 48000 * rate.denominator + rate.numerator / 2) / rate.numerator)
    }
    func interval(_ word: ContentDocument.Word) -> Range<Int> {
        frame(word.start,.down)..<frame(word.end,.up)
    }
}

/// An address is captured at read time. An operation never looks up "whatever tab is open now".
struct CutStamp: Codable, Equatable {
    var projectID: String
    var slot: String
    var revision: Int
    var poolRevision: Int
    var generation: Int
    static let fixture = Self(projectID: "test", slot: "t", revision: 0, poolRevision: 0, generation: 0)
}

enum InterviewScope: Codable, Equatable {
    case timeline
    case asset(UUID)
    case range(Double, Double)
    case words(ContentSelection)
    case excerpts([ContentSelection])

    var sourceID: UUID? {
        switch self {
        case .asset(let id): return id
        case .words(let s): return s.assetID
        case .excerpts(let picked): return picked.first?.assetID
        default: return nil
        }
    }

    @MainActor static func current(_ m: EditorModel) throws -> Self {
        if let s = m.contentSession.selection, m.inspectorSection == .content,
           m.contentSession.document.assetID == m.mediaSelection.first || m.contentSession.pinned {
            return .words(s)
        }
        if m.mediaSelection.count > 1 { throw MCPToolError(ui("请选一个素材，或取消选择后从时间线剪辑。","Select a single source or clear the selection to edit the timeline.")) }
        if let a = m.mediaSelection.first { return .asset(a) }
        if let r = m.project.playRange { return .range(r.start, r.end) }
        let spans = m.selection.compactMap { m.project.clip($0) }.sorted { $0.start < $1.start }
        if let first = spans.first {
            var end = first.end
            for c in spans {
                guard c.start <= end + 0.00001 else { throw MCPToolError(ui("选区不连续，请先标记入点、出点。","Mark an in and out point to select one continuous range.")) }
                end = max(end, c.end)
            }
            return .range(first.start,end)
        }
        return .timeline
    }
}

struct SpeechCandidate: Identifiable, Equatable {
    let id: String
    let occurrence: String
    let words: Range<Int>
    let text: String
    let start: Double
    let end: Double
    let reason: String?
    var duration: Double { end - start }

    init(id: String, occurrence: String, words: Range<Int>, text: String, start: Double, end: Double, reason: String? = nil) {
        self.id = id
        self.occurrence = occurrence
        self.words = words
        self.text = text
        self.start = start
        self.end = end
        self.reason = reason
    }
}

struct InterviewEvidence {
    var project: Project
    let playhead: Double
    let doc: ContentDocument
    let speech: SourceCaptions?
    let scope: InterviewScope
    var stamp: CutStamp
    let time: CutTime
    let ids: [String]
    let positions: [String: Int]
    let candidates: [SpeechCandidate]
    let passages: [Range<Int>]
    let resultSet: String
    let transcriptRevision: String
    let files: [UUID: MediaStore.FileStamp]
    /// Only acoustic evidence at a verifiable punctuation gap can move a shared cut.
    /// This snapshot is frozen for the lifetime of a proposal.
    let acousticEdges: [Int:Int]
    var title: String {
        switch scope {
        case .asset(let id): return project.asset(id)?.name ?? "素材"
        case .words: return "文稿选区"
        case .excerpts(let picks): return "文稿手选 · \(picks.count) 处"
        case .range(let a, let b): return "选区 \(Self.clock(a)) – \(Self.clock(b))"
        case .timeline: return "当前时间线"
        }
    }
    static func clock(_ t: Double) -> String {
        String(format: "%02d:%02d:%02d", Int(t)/3600, Int(t)/60%60, Int(t)%60)
    }

    static func tokens(_ doc: ContentDocument) -> [String] {
        doc.words.map { "w" + CutHash.text($0.id + "|" + $0.text).prefix(16) }
    }

    init(project p: Project, doc: ContentDocument, scope: InterviewScope, stamp: CutStamp, playhead: Double = 0, waveforms: [UUID:Waveform] = [:],
         playbackStamps: [UUID:MediaStore.FileStamp] = [:], sourceSheet:SourceCaptions? = nil) throws {
        speech = doc.assetID.flatMap { sourceSheet ?? p.sourceCaptions?[$0] }
        guard p.fps.isFinite, (1...1000).contains(p.fps), doc.assetID == scope.sourceID,
              !doc.words.isEmpty, doc.words.allSatisfy({ $0.start >= 0 && $0.end < 1e8 && $0.end > $0.start })
        else { throw MCPToolError(ui("当前范围没有可用的原话。请检查主声是否静音，或先在字幕面板识别语音。","No transcript in this range. Check for muted audio or transcribe it in Captions first.")) }
        let indexes: [Range<Int>]
        switch scope {
        case .range(let start, let end):
            guard let a = doc.words.firstIndex(where: { $0.start >= start - 0.000001 }),
                  let b = doc.words.lastIndex(where: { $0.end <= end + 0.000001 }), a <= b,
                  doc.words[a...b].allSatisfy({ $0.start >= start - 0.000001 && $0.end <= end + 0.000001 })
            else { throw MCPToolError(ui("选区内没有完整原话。请扩大选区。","Select a wider range to include a complete quote.")) }
            indexes = [a..<(b+1)]
        case .words(let s): indexes = [try s.checked(in:doc)]
        case .excerpts(let picks):
            guard !picks.isEmpty, picks.count <= 100 else { throw MCPToolError(ui("请从同一篇文稿中选 1 到 100 处原话。","Select 1–100 quotes from the same transcript.")) }
            indexes = try picks.map { try $0.checked(in:doc) }
            var taken = Set<Int>()
            for range in indexes {
                guard taken.isDisjoint(with:range) else { throw MCPToolError(ui("手选原话有重叠，请只选要新增的部分。","Your quotes overlap. Select only the new words.")) }
                taken.formUnion(range)
            }
        default: indexes = [doc.whole]
        }
        self.passages = indexes
        let keys = Self.tokens(doc)
        let whereByID = Dictionary(keys.enumerated().map { ($1, $0) }, uniquingKeysWith: { _,_ in -1 })
        guard !whereByID.values.contains(-1) else { throw MCPToolError(ui("原话位置不唯一，请刷新文稿。","This quote has more than one match. Refresh the transcript.")) }
        self.project = p
        self.playhead = playhead
        self.doc = doc
        self.stamp = stamp
        self.time = CutTime(p.fps)
        self.scope = scope
        self.ids = keys
        self.positions = whereByID
        let revision = CutHash.text(doc.words.enumerated().map { i,w in
            "\(keys[i])_\(Int64((w.start * 1e6).rounded()))_\(Int64((w.end * 1e6).rounded()))"
        }.joined(separator:"|"))
        transcriptRevision = revision
        resultSet = "r" + CutHash.text("\(stamp.projectID):\(stamp.slot):\(stamp.revision):\(stamp.poolRevision):\(doc.key):\(indexes):\(revision)").prefix(14)
        let scopedAssets = scope.sourceID.map { Set([$0]) } ?? Set(p.clips.compactMap(\.assetID))
        files = playbackStamps.filter { scopedAssets.contains($0.key) }
        var rows: [SpeechCandidate] = []
        var from = 0
        func add(_ to: Int) {
            guard to > from else { return }
            let range = from..<to, first = doc.words[from], last = doc.words[to-1]
            let occurrence = doc.assetID.map { "src_" + $0.uuidString } ??
                ("occ_" + first.owner.prefix(while: { $0 != "/" }))
            let text = doc.text(range)
            if !CaptionText.isPunctuationOnly(text) {
                rows.append(.init(id: "c\(rows.count+1)", occurrence: occurrence, words: range, text: text,
                                  start: first.start, end: last.end))
            }
            from = to
        }
        // A candidate is a unit for retrieval. A long sentence can span several
        // candidates. Prefer a nearby complete sentence / breath over the first
        // comma in a list, without crossing a speaker, selection or hard pause.
        func strength(_ i: Int) -> Int {
            let prev = doc.words[i-1], next = doc.words[i]
            let gap = next.start - prev.end
            if prev.owner != next.owner || gap > 0.75 || CaptionText.endsSentence(prev.text) { return 4 }
            if gap >= 0.5 { return 3 }
            if CaptionText.endsClause(prev.text) { return 2 }
            return gap > 0.25 ? 1 : 0
        }
        for index in indexes {
            from = index.lowerBound
            for i in index.dropFirst() {
                let end = doc.words[i-1].end, start = doc.words[from].start
                let length = end - start, rank = strength(i)
                if rank == 4 || length >= 25 { add(i); continue }
                guard (length >= 12 && rank >= 2) || (length >= 18 && rank >= 1) else { continue }
                let until = min(end + 6, start + 25)
                var better = false
                for j in (i+1)...index.upperBound {
                    if doc.words[j-1].end > until { break }
                    guard j == index.upperBound || strength(j) > rank else { continue }
                    // An explicit clause followed by a substantial closing sentence
                    // can be a standalone answer to the preceding question. Keep it
                    // addressable without asking the model for a risky mid-word cut.
                    let standalone = rank == 2 && CaptionText.endsSentence(doc.words[j-1].text)
                        && doc.words[j-1].end - doc.words[i].start >= 3
                    better = !standalone
                    break
                }
                if !better { add(i) }
            }
            add(index.upperBound)
        }
        guard !rows.isEmpty else { throw MCPToolError(ui("当前范围只有标点，无法选段。","Select a passage with spoken words.")) }
        candidates = rows
        acousticEdges = Self.edges(doc,project:p,time:CutTime(p.fps),waveforms:waveforms)
    }

    /// A mechanically split clause has context on the other side of this boundary.
    /// A hint never grants access beyond the user's selection or changes the clip.
    func needsContext(at i: Int) -> Bool {
        guard i > 0, i < doc.words.count,
              passages.contains(where: { $0.contains(i-1) && $0.contains(i) }) else { return false }
        let a = doc.words[i-1], b = doc.words[i]
        return a.owner == b.owner && b.start-a.end < 0.5 && !CaptionText.endsSentence(a.text)
    }

    func hits(_ query: String) -> [SpeechCandidate] {
        let key = Self.normal(query)
        return key.isEmpty ? candidates : candidates.filter { Self.normal($0.text).contains(key) }
    }
    static func normal(_ text: String) -> String {
        text.folding(options: [.caseInsensitive,.widthInsensitive,.diacriticInsensitive], locale: Locale(identifier:"zh_CN"))
            .filter { $0.isLetter || $0.isNumber }
    }
    func candidate(_ id: String) throws -> SpeechCandidate { try candidate(id,reason:nil) }

    func candidate(_ id: String, reason: String?) throws -> SpeechCandidate {
        if id.hasPrefix("p.") {
            let parts = id.split(separator:".",omittingEmptySubsequences:false)
            guard parts.count == 3 else { throw AgentBoard.stale }
            return try exactQuote(first:String(parts[1]),last:String(parts[2]),reason:reason)
        }
        guard reason == nil, let c = candidates.first(where: { $0.id == id }) else { throw MCPToolError("unknown_candidate：请从本次候选中选择。") }
        return c
    }
    func exactQuote(first: String, last: String, reason: String? = nil) throws -> SpeechCandidate {
        guard let a = positions[first], let b = positions[last], a <= b,
              passages.contains(where:{ $0.contains(a) && $0.contains(b) }) else {
            throw MCPToolError("词范围无效。首尾必须来自同一转写范围，并按原话顺序排列。")
        }
        let range = a..<(b+1)
        let firstWord = doc.words[a], lastWord = doc.words[b]
        guard zip(doc.words[range],doc.words[range].dropFirst()).allSatisfy({
            $0.owner == $1.owner && $0.start <= $1.start && $0.end <= $1.end
        }) else { throw MCPToolError("一段原话必须来自同一个连续的素材片段。") }
        let text = doc.text(range)
        guard !CaptionText.isPunctuationOnly(text), time.frame(lastWord.end,.up) > time.frame(firstWord.start,.down) else {
            throw MCPToolError("词范围必须包含可用的原话。")
        }
        // A boundary inside another spoken token cannot be represented as a
        // clean quote. Shared fractional frames at adjacent edges are allowed.
        if (a > 0 && doc.words[a-1].owner == firstWord.owner && doc.words[a-1].end > firstWord.start + 0.000001)
            || (b+1 < doc.words.count && doc.words[b+1].owner == lastWord.owner && doc.words[b+1].start < lastWord.end - 0.000001) {
            throw MCPToolError("边界与相邻词的时间重叠。请选完整的词。")
        }
        let occurrence = doc.assetID.map { "src_" + $0.uuidString } ??
            ("occ_" + firstWord.owner.prefix(while:{ $0 != "/" }))
        return .init(id:"p.\(first).\(last)",occurrence:occurrence,words:range,text:text,
                     start:firstWord.start,end:lastWord.end,reason:reason)
    }

    func whole(_ choices: [String]) throws -> [CutBlock] {
        try choices.enumerated().map { i, id in
            let c = try candidate(id)
            return CutBlock(segmentID: "s\(i+1)", occurrenceID: c.occurrence, candidateID: c.id,
                            keep: .init(first: ids[c.words.lowerBound], last: ids[c.words.upperBound-1]),
                            protect: [], exclude: [], joinAfter: nil, reason: "保留原话")
        }
    }
    func checkFiles(_ clips: [Clip]) throws {
        for id in Set(clips.compactMap(\.assetID)) {
            guard let recorded = files[id], let a = project.asset(id),
                  let now = MediaStore.FileStamp(a.url.path), now == recorded else {
                throw MCPToolError("offline_media：原片离线或文件已被替换。请重新链接并核对。")
            }
        }
    }
}

extension InterviewEvidence {
    /// Move the shared edge towards a quiet frame *inside a punctuation token*.
    /// Never shrink speech, look outside an occurrence or use unverified silence.
    static func edges(_ doc: ContentDocument, project: Project, time: CutTime,
                      waveforms: [UUID:Waveform]) -> [Int:Int] {
        guard !waveforms.isEmpty else { return [:] }
        var result = [Int:Int]()
        let source = Dictionary(project.clips.map { ($0.id.uuidString,$0) },uniquingKeysWith:{ first,_ in first })
        for (i,w) in doc.words.enumerated() {
            guard let spoken = w.spokenEnd ?? (CaptionText.isPunctuationOnly(w.text) ? w.start : nil),
                  spoken >= w.start, w.end-spoken >= 0.24 else { continue }
            let asset: UUID, delta: Double
            if let id = doc.assetID { asset = id; delta = 0 }
            else {
                guard let c = source[String(w.owner.prefix(while:{ $0 != "/" }))], c.speed == 1,
                      !c.isReversed, c.ramp == nil, let id = c.assetID else { continue }
                asset = waveforms[c.id] == nil ? id : c.id; delta = c.sourceStart - c.start
            }
            guard let wf = waveforms[asset], wf.peaksPerSecond >= 50, wf.peaksPerSecond <= 10000 else { continue }
            let a = time.frame(max(spoken + 0.065,w.end-0.21),.up)
            let b = time.frame(w.end-0.07,.down)
            guard a <= b else { continue }
            var best: (frame:Int,score:Double)?
            for k in a...b {
                let at = time.seconds(k)
                let centre = Int(((at+delta)*wf.peaksPerSecond).rounded())
                let margin = max(1,Int(0.018*wf.peaksPerSecond))
                guard centre >= margin, centre+margin < wf.rms.count else { continue }
                let energy = Double(wf.rms[centre-margin...centre+margin].max() ?? 1)
                // -35 dBFS on every 5ms bucket in the window. Prefer a short
                // pre-roll so the next opening consonant stays with its own word.
                guard energy < 0.01778 else { continue }
                let score = energy + abs(w.end-at-0.13)*0.045
                if score < (best?.score ?? .infinity) { best = (k,score) }
            }
            result[i] = best?.frame
        }
        return result
    }
}
