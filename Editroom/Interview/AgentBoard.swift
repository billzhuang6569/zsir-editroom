import AppKit
import Combine

/// A quote is always tied to this occurrence and these source frames, never to
/// a text search, a display ordinal or the current contents of the media bin.
struct AgentPick: Identifiable {
    let item: ContentShelfItem
    var id: UUID { item.id }
    let candidate: SpeechCandidate
    let segmentID: String?
    let text: String
    var reason: String? { candidate.reason }
    let before: String
    let after: String
    let frames: [Range<Int>]
    var frameCount: Int { frames.reduce(0) { $0 + $1.count } }

    fileprivate init(_ c: SpeechCandidate, in e: InterviewEvidence, segment: CutSegment? = nil,
                     keep: Range<Int>? = nil, id: UUID = UUID(), intervals: [Range<Int>]? = nil) {
        let r = keep ?? c.words
        candidate = c
        item = ContentShelfItem(id:id,selection:ContentSelection(e.doc,r),slot:e.scope.sourceID == nil ? e.stamp.slot : nil)
        segmentID = segment?.id
        text = segment?.text ?? c.text
        frames = segment?.intervals ?? intervals ?? [e.time.frame(c.start,.down)..<e.time.frame(c.end,.up)]
        // Context is strictly decorative. Don't expose words outside a scoped search,
        // another speaker or another occurrence, even at the end of a paragraph.
        let allowed = e.passages.first { $0.contains(r.lowerBound) } ?? r
        let owner = e.doc.words[r.lowerBound].owner
        var a = r.lowerBound, b = r.upperBound
        while a > allowed.lowerBound && a > r.lowerBound - 16 && e.doc.words[a-1].owner == owner { a -= 1 }
        while b < allowed.upperBound && b < r.upperBound + 16 && e.doc.words[b].owner == owner { b += 1 }
        before = a < r.lowerBound ? Self.context(e.doc.text(a..<r.lowerBound),leading:true) : ""
        after = b > r.upperBound ? Self.context(e.doc.text(r.upperBound..<b),leading:false) : ""
    }

    // Prefer a short neighbouring clause to an arbitrary half of a word.
    private static func context(_ value:String, leading:Bool) -> String {
        let text = value.trimmingCharacters(in:.whitespacesAndNewlines)
        let marks = "，。？！；、,!?;\n"
        if text.count <= 14 { return text }
        if leading {
            let edge = text.suffix(16)
            if let boundary = edge.dropLast(3).lastIndex(where:{ marks.contains($0) || $0.isWhitespace }) {
                return String(edge[edge.index(after:boundary)...]).trimmingCharacters(in:.whitespacesAndNewlines)
            }
        } else {
            let edge = text.prefix(15)
            if let boundary = edge.dropFirst(3).firstIndex(where:{ marks.contains($0) || $0.isWhitespace }) {
                return String(edge[...boundary]).trimmingCharacters(in:.whitespacesAndNewlines)
            }
        }
        var boundary = leading ? text.index(text.endIndex,offsetBy:-8) : text.index(text.startIndex,offsetBy:8)
        text.enumerateSubstrings(in:text.startIndex..<text.endIndex,options:[.byWords,.substringNotRequired]) { _,word,_,stop in
            if word.lowerBound < boundary && boundary < word.upperBound {
                boundary = leading ? word.lowerBound : word.upperBound
                stop = true
            }
        }
        let piece = leading ? text[boundary...] : text[..<boundary]
        guard piece.count <= 24 else { return "" }
        return leading ? "…" + piece : piece + "…"
    }
}

/// A turn owns its quotes and source slices, never a reusable write permit.
/// A deliberate drag creates a new transaction against the current timeline.
/// Recalling a plan for the agent still requires the exact evidence revision.
struct AgentDelivery {
    let rows: [AgentPick]
    let time: CutTime
    let stamp: CutStamp
    let sources: [(scope: InterviewScope, result: String, files: [UUID:MediaStore.FileStamp])]
    let references: [AgentReference]
    let isDraft: Bool

    private let slices:[UUID:[ContentEdit.Part]]
    let listID:UUID

    init(_ list: AgentBoard,draft:CutDraft? = nil) {
        rows = list.rows
        time = list.evidence.time
        stamp = list.evidence.stamp
        sources = list.sources.all.map { ($0.scope, $0.resultSet, $0.files) }
        references = list.references
        isDraft = list.draftKey != nil
        listID = list.id
        var saved:[UUID:[ContentEdit.Part]] = [:]
        for row in list.rows {
            guard let parts = try? list.parts([row.id],draft:draft) else { continue }
            saved[row.id] = parts.map { part in
                guard let frames = part.frames else { return part }
                let evidence = list.sources.document(row.candidate)
                if part.selection.assetID != nil {
                    // Older files can derive source words solely from a mix
                    // occurrence. Keep the chosen cues if that occurrence goes away.
                    var picked = part
                    picked.capturedSound = .stream(evidence.project.asset(part.selection.assetID)?.audioStreamID)
                    let a = evidence.time.seconds(frames.lowerBound), b = evidence.time.seconds(frames.upperBound)
                    picked.savedCues = evidence.speech?.cues.filter { $0.until > a && $0.from < b }
                    return picked
                }
                let original = part.source ?? evidence.project
                // Just the intersecting clips and their lane geometry. Do not
                // retain other shots, media bookmarks, full transcripts or undo.
                let a = Double(frames.lowerBound)/original.fps, b = Double(frames.upperBound)/original.fps
                var slice = Project()
                slice.fps = original.fps
                slice.videoTracks = original.videoTracks; slice.audioTracks = original.audioTracks
                slice.clips = original.clips.filter { $0.end > a+1e-7 && $0.start < b-1e-7 }
                let ids = Set(slice.clips.map(\.id))
                slice.captionSplits = original.captionSplits?.filter { ids.contains($0.clipID) }
                slice.captions = original.captions
                slice.captionAlternates = original.captionAlternates
                slice.captionOrder = original.captionOrder
                return ContentEdit.Part(selection:part.selection,source:slice,frames:frames)
            }
        }
        slices = saved
    }

    /// Recheck only the files used by the requested rows. Never re-read an
    /// old record time from the *current* timeline after a move, trim or ripple.
    @MainActor func manualParts(_ ids:[UUID],on m:EditorModel) throws -> [ContentEdit.Part] {
        guard stamp.projectID == m.cutStamp.projectID, stamp.slot == m.cutStamp.slot,
              !ids.isEmpty, Set(ids).count == ids.count else { throw AgentBoard.stale }
        try m.validateCutStamp(m.cutStamp)
        var assets = Set<UUID>()
        let protected = m.edits.locks[stamp.slot] ?? []
        let parts = try ids.flatMap { id -> [ContentEdit.Part] in
            guard let picks = slices[id],!picks.isEmpty else { throw AgentBoard.stale }
            return try picks.map { part in
                guard let range = part.frames, !range.isEmpty, range.lowerBound >= 0 else { throw AgentBoard.stale }
                if let source = part.source {
                    for clip in source.clips {
                        guard !protected.contains(clip.id), !m.project.isLocked(clip.trackID) else {
                            throw MCPToolError(ui("原片段已锁定，请先解锁。","Unlock the source clip first."))
                        }
                        if let id = clip.assetID { assets.insert(id) }
                    }
                } else if let id = part.selection.assetID {
                    assets.insert(id)
                    guard let asset = m.project.asset(id),time.seconds(range.upperBound) <= asset.duration + 1/time.fps + 1e-6 else {
                        throw AgentBoard.stale
                    }
                    let clock = CutTime(m.project.fps)
                    if clock.fps != time.fps {
                        var converted = part
                        let a = clock.frame(time.seconds(range.lowerBound),.down)
                        let b = clock.frame(min(asset.duration,time.seconds(range.upperBound)),.up)
                        guard a < b else { throw AgentBoard.stale }
                        converted.frames = a..<b
                        return converted
                    }
                } else { throw AgentBoard.stale }
                return part
            }
        }
        try m.requireInterviewMedia(assets)
        for id in assets {
            guard let asset = m.project.asset(id), let stamp = m.media.playbackStamps[id],
                  sources.contains(where:{ $0.files[id] == stamp }), MediaStore.FileStamp(asset.url.path) == stamp else {
                throw MCPToolError(ui("找不到当时的原片，请重新链接并核对。","The original file is missing or changed. Relink and verify it."))
            }
        }
        return parts
    }

    @MainActor func restored(on m: EditorModel) throws -> AgentBoard {
        var expected = stamp
        expected.generation = m.cutStamp.generation
        guard !isDraft, expected == m.cutStamp else { throw AgentBoard.stale }
        for ref in references { try ref.checked(in:m.project) }
        let docs = try sources.map { source -> InterviewEvidence in
            let fresh = try m.interviewEvidence(scope:source.scope)
            guard fresh.resultSet == source.result, fresh.files == source.files else { throw AgentBoard.stale }
            return fresh
        }
        guard let first = docs.first else { throw AgentBoard.stale }
        var list = try AgentBoard(evidence:first, selected:rows.map(\.candidate),
                                  others:Array(docs.dropFirst()), references:references)
        // The same words can have different cuts after a breath edit.
        // Preserve exact intervals, but give the recalled list fresh interaction IDs.
        for i in rows.indices {
            let row = rows[i]
            let fresh = list.rows[i]
            guard fresh.item.selection == row.item.selection else { throw AgentBoard.stale }
            list.rows[i] = AgentPick(row.candidate,in:list.sources.document(row.candidate),intervals:row.frames)
        }
        return list
    }
}

/// Only the current, verified result is actionable. A read-only list need not
/// allocate a CutDraft or start a player. Detailed drafts retain exact edit gaps.
struct AgentBoard {
    var evidence: InterviewEvidence
    let sources:AgentSources
    let references:[AgentReference]
    var rows: [AgentPick]
    var id = UUID()
    private(set) var sourcePinned = false
    let draftKey: String?
    var count: Int { rows.count }
    var source: UUID? { evidence.scope.sourceID }
    var seconds: Double { evidence.time.seconds(rows.reduce(0) { $0 + $1.frameCount }) }
    var order: [UUID] { rows.map(\.id) }

    init(evidence e: InterviewEvidence, selected: [SpeechCandidate], others:[InterviewEvidence] = [],references:[AgentReference] = []) throws {
        guard !selected.isEmpty, selected.count <= 100, Set(selected.map(\.id)).count == selected.count else { throw Self.stale }
        let documents = AgentSources(e,others:others)
        self.sources = documents
        self.references = references
        evidence = e
        draftKey = nil
        rows = try selected.map { c in
            guard try documents.candidate(c.id,reason:c.reason) == c else { throw Self.stale }
            return AgentPick(c,in:documents.document(c))
        }
        // At adjacent ASR boundaries a fractional frame can belong to two sentences.
        // Give the shared frame to the earlier quote, independently of display order.
        let starts = Dictionary(grouping:selected,by:\.occurrence).mapValues { Set($0.map { $0.words.upperBound }) }
        for i in rows.indices {
            let c = rows[i].candidate, k = c.words.lowerBound
            guard starts[c.occurrence]?.contains(k) == true, k > 0, let f = rows[i].frames.first else { continue }
            let e = documents.document(c)
            let previous = e.doc.words[k-1]
            let a = e.time.frame(previous.end,.up)
            if previous.owner == e.doc.words[k].owner && a == f.lowerBound+1 && a < f.upperBound {
                rows[i] = AgentPick(c,in:e,id:rows[i].id,intervals:[a..<f.upperBound])
            }
        }
    }

    init(draft d: CutDraft, retaining original: Self? = nil) throws {
        let e = d.evidence
        evidence = e
        sources = AgentSources(e)
        references = []
        draftKey = d.key
        if let original { id = original.id }
        rows = try zip(d.plan.segments,d.recipe.blocks).map { segment, block in
            guard segment.id == block.segmentID, let a = e.positions[block.keep.first], let b = e.positions[block.keep.last],
                  a <= b, !segment.intervals.isEmpty else { throw Self.stale }
            let old = original?.rows.first { $0.segmentID == segment.id }
            return try AgentPick(e.candidate(segment.candidateID),in:e,segment:segment,keep:a..<(b+1),id:old?.id ?? UUID())
        }
        guard !rows.isEmpty, rows.count == d.plan.segments.count else { throw Self.stale }
    }

    static var stale: MCPToolError {
        MCPToolError(ui("原片段已变化，请重新查找。","The source changed. Find the clips again."))
    }

    func selection(_ ids: [UUID]) throws -> [AgentPick] {
        guard !ids.isEmpty, ids.count == Set(ids).count else { throw Self.stale }
        return try ids.map { id in
            guard let row = rows.first(where:{ $0.id == id }) else { throw Self.stale }
            return row
        }
    }

    func parts(_ ids: [UUID],draft:CutDraft? = nil) throws -> [ContentEdit.Part] {
        if let d = draft, d.key == draftKey, d.translatedLanguage != nil {
            // Translated cues live on the compiled clips, not the source file.
            return try selection(ids).map { row in
                guard let s = d.plan.segments.first(where: { $0.id == row.segmentID }) else { throw Self.stale }
                let frames = s.recordIn..<(s.recordIn+s.frames)
                let quote = ContentSelection(assetID:nil,start:d.evidence.time.seconds(frames.lowerBound),
                                           end:d.evidence.time.seconds(frames.upperBound))
                return ContentEdit.Part(selection:quote,source:d.plan.project,frames:frames)
            }
        }
        return try selection(ids).flatMap { row in
            let selection = row.item.selection
            let doc = sources.document(row.candidate)
            var source:Project? = sourcePinned && selection.assetID == nil ? doc.project : nil
            if !references.isEmpty, selection.assetID == nil {
                // A transcript range alone would copy every camera and title
                // at that time. Keep only named occurrences and the speaker.
                let clips = references.filter { $0.contains(row.candidate,in:doc) }.compactMap(\.clip)
                guard !clips.isEmpty else { throw Self.stale }
                let ids = Set(clips.map(\.id))
                let speaker = row.candidate.occurrence
                var scoped = doc.project
                scoped.clips = scoped.clips.filter { clip in
                    ids.contains(clip.id) || (clip.kind == .audio && "occ_"+clip.id.uuidString == speaker)
                }
                source = scoped
            }
            return row.frames.map { ContentEdit.Part(selection:selection,source:source,frames:$0) }
        }
    }

    /// A placement has a new timeline revision, but its quotes keep their
    /// original occurrences and exact source frames.
    func attached(to project:Project, stamp:CutStamp) throws -> Self {
        guard evidence.stamp.projectID == stamp.projectID, evidence.stamp.slot == stamp.slot,
              evidence.time.fps == project.fps else { throw Self.stale }
        var next = self
        next.sourcePinned = true
        next.evidence.project = project
        next.evidence.stamp = stamp
        return next
    }

    @MainActor func validate(on m:EditorModel) throws {
        if sourcePinned {
            try m.validateCutStamp(evidence.stamp)
            guard m.project == evidence.project else { throw Self.stale }
        } else {
            try sources.validate(on:m)
        }
    }

    func retainingFrames(_ saved:[StoredAgentPlacement.Row]) throws -> Self {
        guard rows.count == saved.count else { throw Self.stale }
        var next = self
        next.rows = try zip(rows,saved).map { row, stored in
            let c = row.candidate
            let doc = sources.document(c)
            guard stored.anchor == doc.ids[c.words.lowerBound], stored.lastAnchor == doc.ids[c.words.upperBound-1],
                  !stored.frames.isEmpty, stored.frames.allSatisfy({ $0.lowerBound >= 0 && !$0.isEmpty }) else { throw Self.stale }
            return AgentPick(c,in:doc,id:stored.id,intervals:stored.frames)
        }
        return next
    }

    /// An insert at the end changes the edit revision, even when every source
    /// frame of a prepared cut is intact. Keep exact trims and captions, and
    /// require a fresh audition before creating a separate timeline.
    func refreshedDraft(_ d:CutDraft, in e:InterviewEvidence) throws -> CutDraft {
        guard draftKey == d.key, e.stamp.slot == evidence.stamp.slot, e.stamp.projectID == evidence.stamp.projectID,
              e.scope == evidence.scope, e.time.fps == evidence.time.fps, e.files == evidence.files else { throw Self.stale }
        for row in rows {
            let c = try e.candidate(row.candidate.id)
            guard c == row.candidate, e.ids[c.words] == evidence.ids[row.candidate.words] else { throw Self.stale }
        }
        var recipe = d.recipe
        for s in d.plan.segments { recipe.fixed[s.id] = s.intervals }
        let plan = try CutCompiler.compile(recipe,in:e,previous:d.plan)
        guard plan.segments.map(\.intervals) == d.plan.segments.map(\.intervals) else { throw Self.stale }
        return try CutDraft(id:d.id,version:d.version+1,recipe:recipe,plan:plan,evidence:e).carryingTranslation(from:d)
    }

    /// Rebind only after our own transaction or its inverse. If a ripple split
    /// the actual quote, keep it visibly stale rather than falling back to text.
    func rebound(to e: InterviewEvidence, others:[InterviewEvidence] = [], shift: (Double) -> Double) throws -> Self {
        guard draftKey == nil, e.stamp.slot == evidence.stamp.slot, e.stamp.projectID == evidence.stamp.projectID,
              e.scope.sourceID == source, e.time.fps == evidence.time.fps, others.count == sources.additional.count else { throw Self.stale }
        let documents = AgentSources(e,others:others)
        let candidates = try rows.map { row -> SpeechCandidate in
            let old = row.candidate
            let original = sources.document(old), e = documents.document(old)
            let target = original.scope.sourceID == nil ? shift(old.start) : old.start
            let oldWord = original.doc.words[old.words.lowerBound]
            guard let index = documents.all.firstIndex(where:{ $0.resultSet == e.resultSet }), original.scope.sourceID == e.scope.sourceID else { throw Self.stale }
            func matches(_ c:SpeechCandidate) -> Bool {
                let word = e.doc.words[c.words.lowerBound]
                return abs(c.start-target) < 0.00001 && abs(c.duration-old.duration) < 0.00001 &&
                    word.anchor == oldWord.anchor && word.owner.split(separator:"/").last == oldWord.owner.split(separator:"/").last &&
                    c.text == old.text
            }
            if let c = try? documents.candidate(old.id,reason:old.reason), matches(c),
               e.ids[c.words].elementsEqual(original.ids[old.words]) {
                return c
            }
            // Legacy candidate numbers can change when earlier material is inserted.
            // Exact picks are validated by their stable word IDs above.
            guard original.candidates.contains(where:{ sources.alias($0,index).id == old.id }),
                  let hit = e.candidates.first(where:matches) else { throw Self.stale }
            return try documents.candidate(documents.alias(hit,index).id,reason:old.reason)
        }
        var next = try Self(evidence:e,selected:candidates,others:others,references:references)
        for i in rows.indices {
            let c = candidates[i]
            let delta = e.time.frame(c.start,.down) - e.time.frame(rows[i].candidate.start,.down)
            let intervals = rows[i].frames.map { ($0.lowerBound+delta)..<($0.upperBound+delta) }
            next.rows[i] = AgentPick(c,in:documents.document(c),id:rows[i].id,intervals:intervals)
        }
        next.id = id
        return next
    }
}

// Direct commands are matched against the entire user's message, never the
// transcript, CLI output or a substring of a question / negated instruction.
enum AgentPlacement {
    static func matches(_ prompt: String, count: Int) -> Bool {
        guard count > 0 else { return false }
        let raw = prompt.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
            .trimmingCharacters(in:CharacterSet(charactersIn:"。.!！"))
        if raw.range(of:#"^(?:please )?(?:append|add|put|place) (?:all(?: of them)?|them|these|these clips|all (?:these )?(?:clips|segments)|the selected clips)(?: (?:to|at|on) (?:the )?(?:(?:current )?timeline(?: end)?|end(?: of (?:the )?(?:current )?timeline)?))?(?: please)?$"#,options:.regularExpression) != nil { return true }
        let text = raw.replacingOccurrences(of:#"[\s，,]"#,with:"",options:.regularExpression)
        let pattern = #"^(?:请|麻烦|帮我|请帮我)?(?:就|直接)?(?:把|将)?(?:这些|这(?:几|([一二两三四五六七八九十0-9]+))(?:个|段|条|句)|它们|所选|选中(?:的)?|选好(?:的)?|列表里(?:的)?|上面(?:的)?)?(?:片段|视频|素材|原话|内容)?(?:都|全部|全都|一起|按顺序|依次|直接)*(?:放到|放在|放进|放入|加到|加入|添加到|追加到|插到|插入|接到|拖到|剪到)(?:(?:当前|这个|这条|本条)?(?:剪辑线|时间线)(?:的)?(?:最后面?|末尾|尾部|结尾|尾巴|后面)?|最后面?|末尾|结尾|后面)(?:吧|去)?$"#
        if let exp = try? NSRegularExpression(pattern:pattern),
           let match = exp.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) {
            if let r = Range(match.range(at:1),in:text) {
                return InterviewIntent.index(String(text[r]).replacingOccurrences(of:"两",with:"二")) == count-1
            }
            return true
        }
        return ["全部追加","都追加","追加全部","全部加进去","按这个顺序追加","全部放进去","一键追加"].contains(text)
    }
}

@MainActor final class AgentPointer: ObservableObject {
    @Published var hover: UUID?
    @Published var insertion: Int?
    @Published var table = false
    @Published var expanded = false
    @Published var openRows = Set<UUID>()
    weak var list: NSView?
    let rowViews = NSMapTable<NSUUID,NSView>.strongToWeakObjects()

    func toggle(_ id:UUID) {
        if !table && !expanded { expanded = true; return }
        if !openRows.insert(id).inserted { openRows.remove(id) }
    }

    func boundary(_ order:[UUID], point:NSPoint, in window:NSWindow?) -> Int? {
        guard (table || expanded), let list, list.window === window,
              list.visibleRect.insetBy(dx:-3,dy:-6).contains(list.convert(point,from:nil)) else { return nil }
        // Unlike the transcript shelf, cards have variable heights. Compare
        // actual midpoints in window coordinates (positive Y points up).
        for (i,id) in order.enumerated() {
            guard let view = rowViews.object(forKey:id as NSUUID), view.window === window else { return nil }
            if point.y > view.convert(view.bounds,to:nil).midY { return i }
        }
        return order.count
    }
}


extension AgentBoard {
    /// Preserve each displayed occurrence even when it was rebound to a new
    /// c-number after the user appended the original list.
    func arranged(_ order:[UUID], breaths:Bool) throws -> (Self,String) {
        guard draftKey == nil, Set(order) == Set(self.order) else { throw Self.stale }
        var next = self
        next.rows = try selection(order)
        guard breaths, count > 1 else { return (next,"") }
        guard !sources.isMixed else {
            throw MCPToolError(ui("跨素材选段可一起排序。调整气口时，请先按来源分别处理。","Order clips together, then adjust breaths one source at a time."))
        }
        let evidence = sources.primary
        var blocks = try evidence.whole(next.rows.map(\.candidate.id))
        for i in blocks.indices.dropLast() {
            blocks[i].joinAfter = CutJoin(kind:"between",targetMs:220,reason:"仅在相邻原话之间保留自然气口")
        }
        let plan = try CutCompiler.compile(CutRecipe(blocks:blocks,maximumMs:86_400_000),in:evidence)
        guard plan.canApply, plan.segments.count == count else { throw Self.stale }
        let changed = next.rows.map(\.frames) != plan.segments.map(\.intervals)
        for (i,s) in plan.segments.enumerated() {
            let row = next.rows[i]
            guard s.candidateID == row.candidate.id else { throw Self.stale }
            next.rows[i] = AgentPick(row.candidate,in:evidence,id:row.id,intervals:s.intervals)
        }
        let note = changed ? ui("已按原声间隙调整段间气口，请试听衔接。","Adjusted breaths using available gaps. Listen to the joins.")
                           : ui("没有可安全调整的间隙，保留原气口。","No safe gap changes. Original breaths kept.")
        return (next,note)
    }

    func displaying(_ prepared:Self) throws -> Self {
        var result = self
        result.rows = try prepared.rows.map { edited in
            guard let row = rows.first(where:{ $0.id == edited.id }), row.text == edited.text else { throw Self.stale }
            let time = evidence.time
            let offset = time.frame(row.candidate.start,.down) - time.frame(edited.candidate.start,.down)
            let frames = edited.frames.map { ($0.lowerBound+offset)..<($0.upperBound+offset) }
            return AgentPick(row.candidate,in:sources.document(row.candidate),id:row.id,intervals:frames)
        }
        return result
    }
}
